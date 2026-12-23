"""The relay's jobs, its presence and the rate-limit counters in Postgres, so separate copies of the hosted app share
them. This is the serverless route, as with the Sim, whose host starts copies as it likes: the relay's long poll may be
answered by one copy and a browser's depth request by another.

Pickup is still immediate. Postgres LISTEN/NOTIFY wakes the waiting side the moment the other side has written:

  browser's POST /api/depth (any copy)            relay's POST /relay/next (any copy)
    LISTEN pw_done                                  LISTEN pw_jobs; presence: polling until now + wait
    INSERT the job; NOTIFY pw_jobs  ------------->  wakes; claims the oldest unclaimed job (FOR UPDATE SKIP LOCKED)
                                                    ... the Mac answers; POST /relay/result (any copy):
    wakes on its id; reads the answer  <----------  UPDATE the job's answer; NOTIFY pw_done, id

Each side also looks again every RECHECK_S, so a notification that was missed costs at most that long, and pickup stays
within about RECHECK_S even where no notification arrives at all (a pooler in transaction mode doesn't pass them on). Every time
comes from the database's clock, so copies with different clocks still agree. Rows last only as long as a request:
each depth request deletes its own job, and leftovers (a copy stopped mid-request) are swept at every relay poll.

The same rules as relay_hub.RelayHub: a job waits at most DEADLINE_S; with no relay seen in SEEN_FOR_S it fails at once
(depth_unavailable); with no poll open right now it waits PICKUP_GRACE_S for one. The rate limit counts with the same
bucket math as ratelimit.Limiter.
"""

from __future__ import annotations

import asyncio
import json
import logging
import uuid
from typing import Any

from ..depth.service import DepthFailed
from .ratelimit import DEFAULT_RULES, Rule, take
from .relay_hub import DEADLINE_S, PICKUP_GRACE_S, SEEN_FOR_S

log = logging.getLogger("platewise_api.hosted")

POLL_WAIT_S = 20.0          # one /relay/next: well inside the host's function time limit
RECHECK_S = 0.25            # looking again in case a notification was missed (both sides)
KEEP_S = 120.0              # leftovers older than this are swept
LOCK = 7_264_802            # pg_advisory_xact_lock for the schema (the Sim's number + 1)
NOW = "extract(epoch from clock_timestamp())::double precision"

SCHEMA = f"""
CREATE TABLE IF NOT EXISTS pw_relay_jobs (id TEXT PRIMARY KEY, created DOUBLE PRECISION NOT NULL, body TEXT NOT NULL,
  picked DOUBLE PRECISION, status INTEGER, answer TEXT, done DOUBLE PRECISION);
CREATE INDEX IF NOT EXISTS pw_relay_jobs_unpicked ON pw_relay_jobs (created) WHERE picked IS NULL;
CREATE TABLE IF NOT EXISTS pw_relay_presence (relay TEXT PRIMARY KEY, seen DOUBLE PRECISION NOT NULL, polling_until DOUBLE PRECISION NOT NULL);
CREATE TABLE IF NOT EXISTS pw_rate (caller TEXT NOT NULL, kind TEXT NOT NULL, buckets TEXT NOT NULL, PRIMARY KEY (caller, kind));
"""


class PgStore:
    """A connection per use: a serverless copy may get a new event loop per request, and a connection can't follow."""

    def __init__(self, url: str):
        if not url.startswith(("postgres://", "postgresql://")):
            raise ValueError("DATABASE_URL must be a postgresql:// address")
        self.url = url
        self._ready = False

    async def connect(self):
        import psycopg            # (only the hosted app needs the driver)
        conn = await psycopg.AsyncConnection.connect(self.url, autocommit=True, prepare_threshold=None, connect_timeout=10)
        if not self._ready:
            async with conn.transaction():
                await conn.execute("SELECT pg_advisory_xact_lock(%s)", (LOCK,))
                for statement in filter(str.strip, SCHEMA.split(";")):
                    await conn.execute(statement)
            self._ready = True
        return conn

    @staticmethod
    async def one(conn, sql: str, *args) -> tuple | None:
        cur = await conn.execute(sql, args)
        return await cur.fetchone()


class PgHub:
    """relay_hub.RelayHub's interface (is_connected, run, next, deliver), over Postgres."""

    def __init__(self, store: PgStore, deadline_s: float = DEADLINE_S, poll_wait_s: float = POLL_WAIT_S,
                 seen_for_s: float = SEEN_FOR_S, pickup_grace_s: float = PICKUP_GRACE_S):
        self.store, self.deadline_s, self.poll_wait_s, self.seen_for_s, self.pickup_grace_s = store, deadline_s, poll_wait_s, seen_for_s, pickup_grace_s

    async def _presence(self, conn) -> tuple[bool, bool]:
        """(seen recently, a poll is open now)."""
        row = await self.store.one(conn, f"SELECT coalesce(bool_or(seen > {NOW} - %s OR polling_until > {NOW}), false),"
                                         f" coalesce(bool_or(polling_until > {NOW}), false) FROM pw_relay_presence", self.seen_for_s)
        return bool(row[0]), bool(row[1])

    async def is_connected(self) -> bool:
        conn = await self.store.connect()
        try:
            return (await self._presence(conn))[0]
        finally:
            await conn.close()

    async def run(self, job: dict) -> dict:
        conn = await self.store.connect()
        jid = uuid.uuid4().hex
        try:
            seen, poll_open = await self._presence(conn)
            if not seen:
                raise DepthFailed("depth_unavailable")
            await conn.execute("LISTEN pw_done")
            await conn.execute(f"INSERT INTO pw_relay_jobs (id, created, body) VALUES (%s, {NOW}, %s)", (jid, json.dumps(job)))
            await conn.execute("SELECT pg_notify('pw_jobs', %s)", (jid,))
            loop = asyncio.get_running_loop()
            began = loop.time()
            while True:
                row = await self.store.one(conn, "SELECT picked, status, answer FROM pw_relay_jobs WHERE id = %s", jid)
                if row and row[1] is not None:
                    return {"status": row[1], "body": json.loads(row[2]) if row[2] else None}
                waited = loop.time() - began
                if row and row[0] is None and not poll_open and waited >= self.pickup_grace_s:
                    # Nobody took it in the grace: take it back (unless a poll took it this very moment).
                    gone = await self.store.one(conn, "DELETE FROM pw_relay_jobs WHERE id = %s AND picked IS NULL RETURNING id", jid)
                    if gone:
                        raise DepthFailed("depth_unavailable")
                    poll_open = True
                left = self.deadline_s - waited
                if left <= 0:
                    raise DepthFailed("depth_timeout")
                async for note in conn.notifies(timeout=min(RECHECK_S, left), stop_after=1):
                    pass                                     # (any wake: the row says whether it was ours)
        finally:
            try:
                await conn.execute("DELETE FROM pw_relay_jobs WHERE id = %s", (jid,))
                await conn.execute(f"DELETE FROM pw_relay_jobs WHERE created < {NOW} - %s", (KEEP_S,))
            finally:
                await conn.close()

    async def next(self, wait_s: float | None = None, relay: str = "relay") -> dict | None:
        wait = self.poll_wait_s if wait_s is None else wait_s
        conn = await self.store.connect()
        try:
            await conn.execute("LISTEN pw_jobs")
            await conn.execute(f"DELETE FROM pw_relay_jobs WHERE created < {NOW} - %s", (KEEP_S,))     # no photo lingers
            await conn.execute(f"INSERT INTO pw_relay_presence (relay, seen, polling_until) VALUES (%s, {NOW}, {NOW} + %s)"
                               f" ON CONFLICT (relay) DO UPDATE SET seen = {NOW}, polling_until = {NOW} + %s", (relay, wait, wait))
            loop = asyncio.get_running_loop()
            end = loop.time() + wait
            while True:
                row = await self.store.one(conn, f"""
                    UPDATE pw_relay_jobs SET picked = {NOW}
                    WHERE id = (SELECT id FROM pw_relay_jobs WHERE picked IS NULL AND created > {NOW} - %s
                                ORDER BY created LIMIT 1 FOR UPDATE SKIP LOCKED)
                    RETURNING id, body, {NOW} - created""", self.deadline_s)
                if row:
                    return {"id": row[0], "left_ms": round((self.deadline_s - row[2]) * 1000), **json.loads(row[1])}
                left = end - loop.time()
                if left <= 0:
                    return None
                async for note in conn.notifies(timeout=min(RECHECK_S, left), stop_after=1):
                    pass
        finally:
            try:
                await conn.execute(f"UPDATE pw_relay_presence SET seen = {NOW}, polling_until = {NOW} WHERE relay = %s", (relay,))
            finally:
                await conn.close()

    async def deliver(self, jid: Any, status: Any, body: Any) -> bool:
        if not isinstance(jid, str) or len(jid) > 64:
            return False
        conn = await self.store.connect()
        try:
            row = await self.store.one(conn, f"UPDATE pw_relay_jobs SET status = %s, answer = %s, done = {NOW}"
                                             " WHERE id = %s AND picked IS NOT NULL AND status IS NULL RETURNING id",
                                       status, json.dumps(body), jid)
            if row:
                await conn.execute("SELECT pg_notify('pw_done', %s)", (jid,))
            return row is not None
        finally:
            await conn.close()


class PgLimiter:
    """ratelimit.Limiter's allow(), counted in Postgres so every copy shares the buckets."""

    def __init__(self, store: PgStore, rules: dict[str, tuple[Rule, ...]] | None = None):
        self.store, self.rules = store, rules or DEFAULT_RULES

    async def allow(self, caller: str, kind: str) -> bool:
        rules = self.rules.get(kind)
        if not rules:
            return True
        conn = await self.store.connect()
        try:
            async with conn.transaction():
                await conn.execute("INSERT INTO pw_rate (caller, kind, buckets) VALUES (%s, %s, '[]') ON CONFLICT DO NOTHING", (caller, kind))
                row = await self.store.one(conn, f"SELECT buckets, {NOW} FROM pw_rate WHERE caller = %s AND kind = %s FOR UPDATE", caller, kind)
                allowed, after = take(rules, json.loads(row[0]), row[1])
                await conn.execute("UPDATE pw_rate SET buckets = %s WHERE caller = %s AND kind = %s", (json.dumps(after), caller, kind))
            return allowed
        finally:
            await conn.close()
