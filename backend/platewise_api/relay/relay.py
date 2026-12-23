"""The depth relay, on the Mac mini: the hosted app's way to the depth model on the Mac's Apple GPU.

It listens on nothing. It keeps one long poll open to the hosted app (POST /relay/next), which answers the moment a
depth job arrives, so a job is picked up at once (not on the Sim's 2 s poll). Each job goes to the Platewise server on
this Mac, at 127.0.0.1:8787 and nowhere else, and the answer goes back (POST /relay/result). The next long poll is
opened at once, before the job is done, so a second photo is never kept waiting by the first.

It forwards one thing only: a depth request (an image, an optional focal length and an optional scale reference). It
carries no Claude calls and no key. The hosted app's API key is read from the Mac's Keychain, sent only to the hosted
app, and never logged.

    python -m platewise_api.relay --url https://<the hosted app>
"""

from __future__ import annotations

import getpass
import http.client
import ipaddress
import json
import logging
import re
import ssl
import subprocess
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlsplit

log = logging.getLogger("platewise_api.relay")

LOCAL_HOST, LOCAL_PORT = "127.0.0.1", 8787     # the Platewise server on this Mac (the tests put a scratch server's port here)
PLAIN_HTTP_HOSTS: tuple = ()                  # (the tests allow a hosted app on this Mac; nothing else sets this)
KEY_SERVICE = "platewise-relay"               # the Keychain item with the hosted app's API key, account: the login name
KEY_HEADER = "x-cursor-app-token"             # Grok Build turns this key into the signed identity of a "key"
POLL_TIMEOUT_S = 40.0                         # the hosted app answers a long poll within 25 s
RETRY_S = (1.0, 2.0, 5.0, 10.0, 30.0)         # after the hosted app could not be reached: soon, then less often
MIN_LEFT_MS = 300                             # a job with less time left than this is not worth starting
MAX_LOCAL_S = 4.2                             # the most one job may take here: inside the hosted app's 4.5 s
JOB_KEYS = {"image", "focal_35mm", "reference"}
MAX_ANSWER = 16 * 1024 * 1024                 # above the largest depth request the hosted app accepts (8 MB)
ID = re.compile(r"[0-9a-f]{32}")


class HostDown(Exception):
    pass


def read_keychain(service: str = KEY_SERVICE, account: str | None = None) -> str | None:
    """The API key from the macOS Keychain, or None. From the `security` tool's pipe into memory, and nowhere else."""
    try:
        p = subprocess.run(["/usr/bin/security", "find-generic-password", "-a", account or getpass.getuser(), "-s", service, "-w"],
                           capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return None
    return p.stdout.strip() or None if p.returncode == 0 else None


class HostClient:
    """The hosted app, over HTTPS. Its address is the one thing that is configurable."""

    def __init__(self, url: str, key: str):
        u = urlsplit(url)
        host = u.hostname or ""
        if u.username or u.password or u.query or u.fragment or u.path not in ("", "/"):
            raise ValueError("give the hosted app's address alone, such as https://platewise.example.com")
        if u.scheme == "http" and host in PLAIN_HTTP_HOSTS:
            self.tls = False
        elif u.scheme != "https":
            raise ValueError("the hosted app's address must start with https://")
        else:
            self.tls = True
            try:
                ipaddress.ip_address(host)
                local = True
            except ValueError:
                local = host == "localhost" or host.endswith((".localhost", ".local", ".internal")) or "." not in host
            if local:
                raise ValueError("the hosted app's address must be a public name, not an address on this network")
        if not key:
            raise ValueError("no API key")
        self.host, self.port, self._key = host, u.port, key

    def __repr__(self) -> str:      # never the key
        return f"HostClient({self.host})"

    def post(self, path: str, body: dict, timeout: float) -> dict:
        c = (http.client.HTTPSConnection(self.host, self.port, timeout=timeout, context=ssl.create_default_context()) if self.tls
             else http.client.HTTPConnection(self.host, self.port, timeout=timeout))
        try:
            c.request("POST", path, body=json.dumps(body).encode(),
                      headers={"Content-Type": "application/json", "User-Agent": "platewise-relay", KEY_HEADER: self._key})
            a = c.getresponse()
            got = a.read(MAX_ANSWER)
            if a.status != 200:     # (a redirect or 401/403 is the platform's sign-in: the key was not accepted)
                raise HostDown(f"HTTP {a.status}" + (" (the API key is not accepted)" if a.status in (301, 302, 303, 307, 308, 401, 403) else ""))
            return json.loads(got)
        except (OSError, http.client.HTTPException, ValueError) as e:
            raise HostDown(type(e).__name__) from None
        finally:
            c.close()


def local_depth(job: dict, timeout: float) -> tuple[int, dict]:
    """One depth request to the Platewise server on this Mac. (status, body); a server that's down is depth_unavailable."""
    c = http.client.HTTPConnection(LOCAL_HOST, LOCAL_PORT, timeout=timeout)
    try:
        c.request("POST", "/api/depth", body=json.dumps(job).encode(), headers={"Content-Type": "application/json"})
        a = c.getresponse()
        body = json.loads(a.read(4 * 1024 * 1024))
        return a.status, body if isinstance(body, dict) else {"error": {"code": "depth_failed"}}
    except TimeoutError:
        return 504, {"error": {"code": "depth_timeout"}}
    except (OSError, http.client.HTTPException, ValueError):
        return 503, {"error": {"code": "depth_unavailable"}}
    finally:
        c.close()


class Relay:
    def __init__(self, host: HostClient, depth=local_depth, workers: int = 2):
        self.host, self.depth = host, depth
        self.id = uuid.uuid4().hex[:12]
        self._stop = threading.Event()
        self._pool = ThreadPoolExecutor(workers, "depth")
        self.picked: list[tuple[str, float]] = []     # (job id, monotonic time it arrived): for the tests and the log

    def run(self) -> None:
        failures = 0
        log.info("relay %s started: waiting for depth jobs", self.id)
        while not self._stop.is_set():
            try:
                job = self.host.post("/relay/next", {"relay": self.id}, POLL_TIMEOUT_S).get("job")
                failures = 0
            except HostDown as e:
                wait = RETRY_S[min(failures, len(RETRY_S) - 1)]
                failures += 1
                log.warning("cannot reach the hosted app (%s); trying again in %.0f s", e, wait)
                self._stop.wait(wait)
                continue
            if isinstance(job, dict):
                self.picked.append((str(job.get("id")), time.monotonic()))
                self._pool.submit(self.handle, job)     # the next long poll opens at once

    def stop(self) -> None:
        self._stop.set()
        self._pool.shutdown(wait=False, cancel_futures=True)

    def handle(self, job: dict) -> None:
        jid, started = job.get("id"), time.monotonic()
        if not isinstance(jid, str) or not ID.fullmatch(jid):
            return log.warning("job refused: no valid id")
        left_ms = job.get("left_ms")
        if type(left_ms) not in (int, float) or left_ms < MIN_LEFT_MS:
            return log.info("job %s skipped: too late", jid[:8])
        request = {k: job[k] for k in JOB_KEYS if k in job}
        if "image" not in request or set(job) - JOB_KEYS - {"id", "left_ms"}:
            status, body = 400, {"error": {"code": "invalid_request"}}     # only a depth request is ever forwarded
        else:
            status, body = self.depth(request, min(MAX_LOCAL_S, left_ms / 1000 - 0.15))
        try:
            self.host.post("/relay/result", {"relay": self.id, "id": jid, "status": status, "body": body}, 10)
        except HostDown as e:
            log.warning("job %s: result not sent (%s)", jid[:8], e)
        log.info("job %s status=%d ms=%d", jid[:8], status, (time.monotonic() - started) * 1000)
