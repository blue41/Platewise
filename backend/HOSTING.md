# Hosting Platewise as a private Grok Build app

How Web Platewise *would* be hosted away from home, the same way as the Sim. Nothing here is deployed, published or
installed yet: this page says how to run each part when that happens.

```
browser --HTTPS--> hosted app (Grok Build, private)  <--HTTPS, outbound only--  relay on the Mac mini --> Platewise server
                    serverless function: web/built + /api    long poll /relay/next                     127.0.0.1:8787,
                    Claude key in its Secrets                                                           model on the Apple GPU
                        |
                    Postgres: relay jobs, relay presence, rate counters (shared by every copy)
```

- **The hosted app** (`platewise_api/hosted/`) runs the way the live Sim does: a serverless Python function
  (`api/index.py`, `vercel.json`) with a Postgres database (`cursor-app.json`, `{"database": "postgres"}`). It serves the
  built web app (`web/built`, committed) and `/api` from one origin, behind the sign-in. It makes the Claude calls itself, with the key
  in its own Secrets. It never loads the depth model.
- **The relay** (`platewise_api/relay/`) runs on the Mac mini. It listens on nothing: it opens a connection out to the
  hosted app and forwards depth requests to the Platewise server on the Mac, which runs the model on the Apple GPU.
- **Local development is unchanged.** `uvicorn --factory platewise_api.app:app` and `npm run dev` work as before, with no
  sign-in. The identity check is only in the hosted app's entry point.

## Who may do what

Grok Build signs every request it lets through to a private app with the header `x-cursor-identity-v2`, a short-lived
RS256 JWT. `hosted/auth.py` is the one place that reads it. It makes the same checks as the Sim's `hosted/auth.py`:

- the signature, against the keys at `<issuer>/keys`;
- the issuer, the audience (this app's id) and the expiry (60 s of tolerance);
- `ver` 2 and `kind`.

Anything else counts as nobody. No plain header can name anyone, and the older `x-cursor-identity` is not read. The code is adapted almost line for line from the Sim's `hosted/auth.py`. The only changes are that it takes the
header values as a list (Starlette) and adds `Identity.is_account()`. The check
runs on **every** request: pages, files, `/api/health`, `POST /api/depth` and `POST /api/analyze/*`.

| Caller | Gets |
| --- | --- |
| no identity, a bad or expired token, or one for another app | 401 (a sign-in note on pages, `{"error": {"code": "not_signed_in"}}` on `/api`) |
| another person, or an unverified address | 403 (`not_allowed`) |
| `ALLOWED_ACCOUNT` (Ian) | the pages and `/api/*`. A POST must come from this origin (`Origin` and `Sec-Fetch-Site` are checked) |
| the relay's key (`kind: key`, `sub` = `RELAY_KEY_ID`) | `POST /relay/next` and `POST /relay/result` only; no page and no API |
| any other key | 403 |

`ALLOWED_ACCOUNT` is compared with the signed `email` (any case of letters) when it holds an `@`, and otherwise with the
signed `sub`, exactly. That is the same rule as the Sim.

## Depth through the relay

The relay keeps one **long poll** open: `POST /relay/next` waits up to 20 s and is answered **the moment** a depth job is
stored. So pickup is immediate, not on the Sim's 2 s poll, and depth still fits in the browser's 5 s. When a poll ends
empty, the relay opens the next one at once. When a job arrives, it hands the job to a worker thread and opens the next
poll before the job is done.

### Separate copies share it through Postgres

A serverless host starts copies of the function as it likes, and may run several at once. So the relay's long poll and
a browser's depth request can land in **different copies**. Everything they share is in Postgres (`hosted/pgstore.py`):

| Table | What it holds | How long |
| --- | --- | --- |
| `pw_relay_jobs` | one depth job: the request, then the Mac's answer | as long as its request; each request deletes its own row, and leftovers older than 2 minutes are swept |
| `pw_relay_presence` | when the relay last polled, and until when its current poll is open | one row per relay |
| `pw_rate` | the rate-limit buckets, per account and kind of call | one row per account and kind |

What wakes whom is Postgres `LISTEN`/`NOTIFY`, so nothing waits on a timer:

1. The browser sends `POST /api/depth`, landing in any copy. The copy checks the identity and the rate limit, listens on
   `pw_done`, stores the job and sends `NOTIFY pw_jobs`.
2. The relay's waiting `/relay/next`, in any copy, is listening on `pw_jobs`. It wakes and claims the oldest unclaimed job
   (`FOR UPDATE SKIP LOCKED`, so two polls never take the same one). It returns the job: the image, the focal length, the
   scale reference and the time left.
3. The relay posts it to `http://127.0.0.1:8787/api/depth` on the Mac, an address fixed in the code. On the Apple GPU this
   takes about 0.2 s p50.
4. The relay posts the answer to `POST /relay/result`, in any copy. That copy stores the answer and sends
   `NOTIFY pw_done`.
5. The browser's copy wakes, checks that the answer looks like a depth frame, returns it and deletes the row.

Each waiting side also looks at the table again every 0.25 s, so a missed notification costs at most that long. Every time is taken from the database's clock, so copies whose clocks differ still agree. The photo is kept
only while its request lasts.

`tests/test_hosted_serverless.py` runs this on a real, throwaway Postgres (a folder in `/tmp`, a unix socket, no
network):

- two copies of the app as two servers, with the relay polling one and the photos sent to the other, both ways round;
- two relays polling two copies, where every job is taken once;
- a copy that dies mid-poll, a Mac that is too slow, and the rate limit shared by both copies;
- every request answered by a copy that has just started, end to end.

Pickup there takes well under 0.5 s.

**Time budget.** The hosted app waits at most 4.5 s for one job, and the relay gives the Mac at most 4.2 s (less if the job
waited). Both are under the browser's 5 s limit.

**Measured so far: loopback only.** All on one Mac, with the real model on the Apple GPU:

| Path | Requests | Whole depth request | Pickup |
| --- | --- | --- | --- |
| through Postgres: the relay polling copy A, the photos sent to copy B (a throwaway local Postgres) | 30 of 30 | p50 214 ms, p95 265 ms | p50 31 ms, max 44 ms |
| through the in-memory hub (one process) | 30 of 30 | p50 198 ms, p95 246 ms | |

Those runs had no internet and no TLS, and the database was on the same Mac. The real path adds the browser's upload to the host, the host-to-Mac hop both ways,
a TLS handshake for each relay request, and a few database round trips (each request opens its own connection, since a
serverless copy can't keep one). It has **not** been measured: after deploying, time a few photos before relying on
"inside 5 s".

**Fallback.** Depth never blocks logging:

| Situation | What the browser gets | How fast |
| --- | --- | --- |
| No relay seen in the last 5 s (Mac off, relay stopped) | `depth_unavailable` | at once, no waiting |
| The relay just died, or it is between two polls | `depth_unavailable` | about 1 s (the pickup grace) |
| Relay up but the Mac's server is down | `depth_unavailable` | quickly |
| The Mac is too slow | `depth_timeout` | within 4.5 s |
| The model's one slot is busy | `depth_busy` | |
| The database can't be reached | `server_problem` | the web app logs without depth; analysis is refused too, since the rate limit can't be counted |

The relay counts as seen while a poll is open, or for 5 s after one ended. When no poll is open at that moment, a job
waits only 1 s for the relay's next one; a live relay opens it within milliseconds. A poll whose relay hangs up is ended
within 0.5 s where the host passes the hang-up on; otherwise at its 20 s end. Until then, a job that poll took gets no
answer and times out (`depth_timeout`, within 4.5 s). In every case the web app sizes the portion from the photo alone
("Visual estimate", "Estimated without depth"). Claude's analysis is made by the hosted app, so it still works.

**The depth model never runs on Grok Build.** On a CPU one estimate took about 8 s, past the browser's 5 s. The hosted app
passes the relay-backed depth service to the API, so the model code is never imported there. The root
`requirements.txt` has no model runtime, and `.vercelignore` leaves the weights and venvs out of the upload.

### Request sizes

A serverless function on Vercel takes a request body of at most **4.5 MB** by default; a larger one gets `413` from the
host itself. Grok Build's own limit is assumed to be the same and is not verified.
The web app's uploads fit well under that:

| Upload | Real photo | Worst case (noise, square, the web app's JPEG quality) |
| --- | --- | --- |
| depth photo, 768 px, JPEG 0.85 | about 85 KB | 0.57 MB |
| analysis photo, 1568 px, JPEG 0.8 | about 170 KB | 2.1 MB |

The web app always re-encodes a photo as a JPEG at these sizes before upload, even a small one. The figures are from the
same encoding done in Python; a browser's JPEG encoder gives sizes of the same order.

So the hosted app takes at most **4 MB** per request and **1.5 MB** per depth request, both under the host's limit.
Anything bigger is refused with `413 too_large`: a depth request then falls back to the visual estimate, and an analysis
says the photo is too large. Locally the limit stays 8 MB. The relay's `/relay/next` answer carries the depth request
(at most 1.5 MB) and `/relay/result` the depth frame (about 130 KB): both fit too.

### The container, if ever needed

`backend/Dockerfile.hosted` still runs the same app as one long-lived process. Without `DATABASE_URL` it keeps the
relay's state in that process's memory; with it, in Postgres as above. The serverless route is the one that matches the
live Sim, and the one to use.

## Rate limit

The hosted app always has it on. The limits are token buckets per signed-in account, counted in Postgres (`pw_rate`), so
every copy shares them. Without a database, they are counted in the one process's memory (`hosted/ratelimit.py`). The
bucket math is the same in both:

| Calls | Limit |
| --- | --- |
| `POST /api/analyze/*` (Claude, which costs money) | a burst of 10, then 20 a minute, and 300 a day |
| `POST /api/depth` | a burst of 20, then 60 a minute |
| other `/api` | a burst of 120, then 240 a minute |

Over a limit, the answer is `429 {"error": {"code": "rate_limited"}}`. The web app already shows "Too many photos at once.
Wait a moment and try again.", and a depth call simply falls back. Locally the limit is off unless you set
`PLATEWISE_RATE_LIMIT=1`, so the depth benchmark still runs.

## Running the hosted app (later, not now)

The same way as the live Sim: a serverless Python function and a Postgres database. These files are in the repository's
root:

| File | What it does |
| --- | --- |
| `api/index.py` | the function's entry: `app`, an ASGI callable (`backend/platewise_api/hosted/serverless.py`) |
| `vercel.json` | sends **every** address to that function, so pages and files are behind the sign-in too. The same as the Sim's: its function serves the Sim's pages from the uploaded files in the same way |
| `cursor-app.json` | `{"database": "postgres"}`: the platform provides the database and its `DATABASE_URL` |
| `requirements.txt` | the function's packages: the backend's runtime packages and the Postgres driver. Never the model runtime (a test keeps it equal to `backend/requirements.txt`) |
| `.vercelignore` | what an upload from a folder leaves out: every `.env`, the venvs, the model weights, the eval photos, the iOS app and the tests. It does **not** leave out `web/built` |
| `web/built/` | the built web app, **committed to git**, which the function serves (see "The built web app" below) |

Steps:

1. Make sure `web/built` is current and committed: after any change to the web app, run `cd web && npm run build:hosted`
   and commit `web/built`. A backend test fails when it doesn't match a fresh build.
2. Set the Secrets in the platform. These are names only; the values go in the platform's Secrets, never in a file or in
   git:

   | Name | What it is |
   | --- | --- |
   | `ANTHROPIC_API_KEY` | the Claude key. Only the hosted app reads it; it is never sent to the browser |
   | `ALLOWED_ACCOUNT` | Ian's account: his address, or his `sub` |
   | `RELAY_KEY_ID` | the `sub` of the relay's Grok Build API key (its id, not the key) |
   | `APP_ORIGIN` | the app's own address, `https://...`, with no path |
   | `DATABASE_URL` | the Postgres address the platform gives (`cursor-app.json` asks for the database). The tables are made at the first request |

   The platform sets `CURSOR_APP_ID` and `CURSOR_APP_IDENTITY_ISSUER` itself when it publishes the app. Without an app id
   nobody gets in. Until every required name is set, every request gets `503 {"error": {"code": "not_ready"}}` and nobody
   gets in. The log names only what is missing, never a value.
3. Publish it as a **private** app with only Ian invited.

### The built web app

The function serves the built web app from **`web/built/`, which is committed to git**, the same way the live Sim's
function serves its committed pages. It's committed rather than built at deploy time because committing works whether or not the host runs a build. It
is also what the live Sim does. A deploy-time build would rely on the host running `npm ci && npm run build` before the
Python builder:

- **What the Python builder runs:** from its source, it installs `requirements.txt` and bundles the files, and it runs no
  npm build. It does have a path for a project's own build command, but whether Grok Build sets one is not known.
- **Why not `web/dist`:** `web/dist` (Vite's output) stays ignored by git, and `web/src` isn't needed by the host.
- **Making the copy:** `npm run build:hosted` runs the normal build and then copies `dist/` to `built/`.
- **Keeping it current:** the build is reproducible, so a backend test (`test_hosted_bundle.py`) compares `web/built`
  with the last build in `web/dist`, byte for byte, and fails when they differ. Run `npm run build` first for a sure
  check; the clean passes do.

**How the function bundle gets it.**

- The Python builder (`@vercel/python`, `packFunctionBundle` in `packages/python/src/index.ts`) bundles `glob('**')` of the
  deployment, minus a fixed list: `.git`, `node_modules`, `.venv`/`venv`, `__pycache__`, lock files, `.next`/`.nuxt`, and
  **every `public/` folder**.
- So `web/built` is in the bundle, and nothing may be served from a `public/` folder (`web/public` only feeds the build).
- `tests/test_hosted_bundle.py` applies exactly those rules to the committed files (`git ls-files`, what a publish from
  the repository has). It checks that every file of `web/built`, `api/index.py`, the backend package and its
  `contract.json` are in the bundle. It also checks that nothing comes from `public/`, and that the whole bundle is far
  under the documented 500 MB.
- The live Sim's function serves its committed `simbots/web/static/` the same way, with the same `vercel.json`.
- Not run here: the builder itself (that needs the host's tools and an account).

**Still behind the sign-in.** The files are read by the function, so every one of them passes the identity check.
`vercel.json` sends every address to the function, and there is no `public/` folder for the host to publish beside it.
`tests/test_hosted_bundle.py` requests every file of `web/built`:

- signed out: 401;
- signed in as another account: 403;
- with the relay's key: 403;
- signed in as Ian: 200 and the exact bytes.

**Size.** `web/built` is about 15 MB, almost all of it Menu Lens's on-device text recognition (`tesseract/`). Before, the
copy into it took every engine file, about 23 MB. Tesseract.js, given a folder, loads only one of three
`tesseract-core-*-lstm.wasm.js` builds, chosen by the browser's features (relaxed SIMD, SIMD, or neither). Each of those
carries its WebAssembly inline. So the separate `.wasm` files and their small `.js` loaders (about 8.8 MB) were never
fetched, and `web/scripts/copy-ocr.mjs` now leaves them out. All three builds and the English model stay, so every
browser keeps Menu Lens.

- **Checked:**
  - Menu Lens read all 5 lines of a test menu photo in headless Chrome, served by the hosted app behind the identity
    check, with every file a 200. Chrome used the relaxed-SIMD build.
  - The SIMD and plain builds, which other browsers such as Safari pick, were each started on their own in Node, the
    same V8 engine. Each started its inline WebAssembly, offered Tesseract's API and asked for no other file. They were
    not run on a real page.
- **Git history:** the tracked repository grows from about 9 MB to about 24 MB. The OCR files only change when
  Tesseract.js is upgraded, so a rebuild adds only the app's own changed scripts (about 0.4 MB) to the public
  repository's history. `.gitattributes` marks `web/built` as generated, so it stays out of diffs.
- **Considered and not used:**
  - Git LFS: whether the host fetches LFS files when it publishes is unknown, and a missing file would break Menu Lens
    silently.
  - Loading the engine from a CDN: the app deliberately serves it itself, so Menu Lens works without third parties.
  - A smaller, less accurate English model: it would change what Menu Lens reads.
- **Response size:** function responses are limited to 4.5 MB, except streamed ones. The largest file,
  `tesseract-core-relaxedsimd-lstm.wasm.js`, is 3.9 MB, so every file fits even unstreamed, by about 13%. A test keeps
  every built file under the limit.

**Not verified on the platform yet:**

- that its publish bundles the committed `web/built` with the function, as the Sim's bundles its pages. This was
  checked here only against the builder's source rules and the Sim's precedent; the builder itself was not run;
- whether its publish applies `.vercelignore` (a test keeps it from dropping anything needed);
- that a 20 s request is allowed (the host's default is far longer);
- that notifications get through. **Use the database's direct connection string** for `DATABASE_URL`, not a pooled one
  in transaction mode: such a pooler doesn't pass `LISTEN`/`NOTIFY` on. Without notifications, pickup still works through
  the 0.25 s re-checks, a little slower (tested: still under 0.5 s on a local database).

Check all four after the first publish (see below).

**Running cost.** The relay's long poll keeps one function invocation and one database connection busy around the clock
(a new one every 20 s), whether or not anyone is logging food. The Sim idles at one poll a minute. If that cost matters,
stop the relay when away from the app; depth then falls back to the visual estimate.

### Check after deploying

Signed out, or with a made-up identity, every page and API call must say 401 or 403, never 200:

```bash
for p in / /today /assets/x.js /api/health; do curl -s -o /dev/null -w "%{http_code} GET $p\n" -H "x-cursor-identity-v2: you@example.com" https://<the app>$p; done
```

```bash
for p in /api/depth /api/analyze/meal /relay/next /relay/result; do curl -s -o /dev/null -w "%{http_code} POST $p\n" -X POST -H "x-cursor-identity-v2: you@example.com" https://<the app>$p; done
```

`tests/test_hosted_identity.py` checks the same here, for every page and call, with missing, unsigned, badly signed,
expired, wrong-app and other-account tokens.

Then, signed in:

- the pages load (so `web/built` was bundled), and Menu Lens reads a menu photo;
- with the relay running, `/api/health` says `"depth": "ready"`;
- a photo logged with depth shows "Depth: Server" within a few seconds;
- with the relay stopped, a photo logs with "Visual estimate" within about a second.

## The relay on the Mac mini (later, by hand, not as a service)

1. Make a Grok Build API key for the relay, and set `RELAY_KEY_ID` in the hosted app to its id (`sub`).
2. Save the key in the Mac's Keychain. The command asks for the key and does not show it:

   ```bash
   security add-generic-password -U -a "$USER" -s platewise-relay -w
   ```

3. Start the Platewise server on the Mac with depth on (`README.md`, "Server-side depth"). It must be at `127.0.0.1:8787`.
4. Start the relay in the foreground, from `backend/`. Ctrl-C stops it:

   ```bash
   .venv/bin/python -m platewise_api.relay --url https://<the app>
   ```

   It sends the key in `x-cursor-app-token`, which Grok Build turns into the signed identity of a key, as for the Sim's
   relay. When the hosted app can't be reached, it tries again after 1, 2, 5 and 10 s, then every 30 s. Its log has job
   ids, status and time only: never an image, a key or an identity.

The relay only ever forwards a depth request: an image, a focal length and a scale reference. It carries no Claude calls
and no key, and it talks to `127.0.0.1:8787` and the hosted app's `https://` address only. It refuses `http://`, local
names and bare IP addresses. Running it as a login service (launchd) is a later step and is not set up here.
