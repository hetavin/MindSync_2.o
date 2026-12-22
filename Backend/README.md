# MindSync Backend

Python service that runs MindSync plans for each signed-in account. It implements the
execution engine described in `MindSync-Execution-Engine-design.pdf`: plans are data,
the engine validates them, a deterministic policy gate decides every step, approvals are
bound to the exact arguments, and every run is recorded as events.

No language model is used in the control path. The natural-language part is limited to
the teach-once overlay (exact phrase match after normalisation).

## Setup

Requires Python 3.10 or newer.

```
cd Backend
python -m venv .venv
.venv\Scripts\activate          (Windows)   |   source .venv/bin/activate   (macOS / Linux)
pip install -r requirements.txt
```

## Run

```
uvicorn app.main:create_app --factory --host 127.0.0.1 --port 8000
```

Data is stored under `Backend/data/` (SQLite database `mindsync.db` and per-account
workspaces in `data/workspaces/<account_id>/`). Both are created on first start and are
git-ignored. Set `DATABASE_URL` to use PostgreSQL instead; the same tables and SQL are used
on both (`?` placeholders are rewritten to `%s` for PostgreSQL).

### Environment variables (optional)

| Variable | Purpose |
| --- | --- |
| `MINDSYNC_SERPAPI_KEY` | SerpAPI key. Needed for the `web.search` tool, which searches Google through SerpAPI. Without it, `web.search` fails with "not configured". |
| `BREVO_API_KEY`, `EMAIL_FROM` | Brevo API key and the sender address verified in Brevo. Used to email sign-in codes. Brevo is preferred when both are set. |
| `MINDSYNC_SMTP_HOST`, `MINDSYNC_SMTP_PORT`, `MINDSYNC_SMTP_USER`, `MINDSYNC_SMTP_PASSWORD`, `MINDSYNC_SMTP_FROM` | SMTP server for sign-in codes, used when Brevo is not set. Port 587 uses STARTTLS; port 465 uses SSL. `MINDSYNC_SMTP_STARTTLS=false` only for a local test server. |
| `DATABASE_URL` | PostgreSQL connection URL. When unset, SQLite under `data/` is used. |
| `MINDSYNC_DATA_DIR` | Folder for the SQLite database and account workspaces. Defaults to `Backend/data`. |
| `GOOGLE_CLIENT_ID` | Google OAuth client ID. Enables "Continue with Google" (sign-in). Without it those routes answer 503. |
| `GOOGLE_CLIENT_SECRET` | Google OAuth client secret. Needed, with `MINDSYNC_ENCRYPTION_KEY`, for Google Workspace (Calendar, Gmail, Contacts); without them those routes answer 503. |
| `GOOGLE_REDIRECT_URI` | Where Google sends the browser after sign-in. Default `http://localhost:8000/v1/auth/google/callback`. A localhost value is ignored on a deployed server, where the callback is built from the request host. |
| `GOOGLE_INTEGRATIONS_REDIRECT_URI` | Optional callback for the Google Workspace connection (`/v1/integrations/google/callback`). When unset it is derived from `GOOGLE_REDIRECT_URI` or the request host. |
| `MINDSYNC_ENCRYPTION_KEY` | Secret used to encrypt stored Google Workspace tokens (Fernet key derived from it). Required for Workspace; keep it stable, because tokens cannot be read after it changes. |
| `FCM_PROJECT_ID` with `FCM_SERVICE_ACCOUNT_JSON` or `FCM_SERVICE_ACCOUNT_FILE` | Firebase Cloud Messaging (HTTP v1) for push notifications to phones. Without them, pushes are skipped and the app gets its alerts when it connects. The service account is read from the variable or the file and is never logged. |
| `MINDSYNC_APP_LATEST_<PLATFORM>`, `MINDSYNC_APP_URL_<PLATFORM>` | Latest app version and download URL per platform (`android`, `ios`, `windows`, `macos`, `linux`, `web`) for `GET /v1/app/update`. |

Without a mail setting, sign-up still creates the account, but sign-in codes cannot be sent and the API says so.

## Deploy on Render

The repository root has `render.yaml`, a Render Blueprint for this folder.

1. In Render, choose New > Blueprint and connect the GitHub repository.
2. Set the secret values `MINDSYNC_SERPAPI_KEY` (web search) and `BREVO_API_KEY` plus `EMAIL_FROM` (sign-in codes).
3. Apply. The service starts with `uvicorn app.main:create_app --factory --host 0.0.0.0 --port $PORT`, checks `/v1/health`, and keeps the SQLite database on a persistent disk mounted at `/var/data`.

The disk needs a paid instance type. Without one, the database is lost on every restart.

The Blueprint also creates a cron job, `mindsync-backend-keep-alive`, that runs
`python scripts/keep_alive.py` every 10 minutes. It calls `/v1/health` on the web service so
the free instance does not sleep. It exits with status 1 when the service does not answer,
which marks the run as failed in Render. The cron job uses the `starter` plan, because Render
bills cron jobs separately from web services. To run it locally, set `MINDSYNC_BACKEND_HOST`
to the host or URL and run the script.

## Tests

```
cd Backend
python -m unittest discover -s tests -t .
```

Covers plan validation, the policy gate, the runner (retries, timeouts, approvals,
cancel, resume, budgets), the HTTP API (emailed sign-in codes, recovery codes, throttling,
path confinement, `http.get` allowlist, cross-account isolation, teach-once, devices),
mail sending (Brevo with a mocked transport, SMTP configuration), Google sign-in and
Workspace (with a mocked Google transport), security notifications and push, personal
memory, sessions and the activity log, cleanup, and remote file requests over the relay.
Schema tests check the PostgreSQL statement split and the upgrade of a SQLite database from the first release.

## API (all under `/v1`)

Routes that need a session send `Authorization: Bearer <token>`.

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/v1/health` | Liveness. |
| GET | `/v1/app/update?platform=` | Latest app version and download URL for a platform. |
| POST | `/v1/auth/signup` | Email and password (at least 8 characters). Emails a 6-digit code. Same answer whether or not the address has an account. Nothing is created until the code is entered. |
| POST | `/v1/auth/signup/verify` | Email, password and the code. Creates the account and returns the session token and 8 recovery codes, shown once. |
| POST | `/v1/auth/signup/resend` | Emails the sign-up code again (needs the password; refused within the cooldown). |
| POST | `/v1/auth/code/send` | Emails a sign-in code to an account whose email is not verified yet. |
| POST | `/v1/auth/signin` | Email and password. A verified account gets its session at once. An unverified one gets a code by email and a 403, then signs in with the code. Recovery codes are not accepted here. Throttled after repeated failures. |
| POST | `/v1/auth/password/forgot` | Emails a reset code if the address has an account. Always answers the same. |
| POST | `/v1/auth/password/reset` | Email, new password, and the emailed or a recovery code. Ends every session and verifies the address. |
| POST | `/v1/auth/password/change` | Signed in. Current password (not needed for an account with no password yet), new password, optional `revoke_other_sessions`. Alerts the account's other devices. |
| POST | `/v1/auth/signout` | Ends the current session. |
| POST | `/v1/auth/signout-all` | Ends every session of the account. |
| POST | `/v1/auth/recovery-codes` | Replaces the recovery codes. Needs the password. |
| GET | `/v1/auth/config` | Which sign-in methods the server offers. |
| POST | `/v1/auth/google` | Signs in with a Google ID token (from Google's sign-in SDK). |
| POST | `/v1/auth/google/start` | Starts a browser Google sign-in and returns the Google URL. |
| GET | `/v1/auth/google/callback` | Google sends the browser here (HTML page). |
| POST | `/v1/auth/google/poll` | 202 while waiting, 200 with the session when done, 400 if it failed, 410 if expired. |
| GET | `/v1/me` | Current account. |
| PUT | `/v1/me/allowed-domains` | Set the hosts `http.get` may call. |
| GET | `/v1/tools` | Tool catalogue with effect classes. |
| POST | `/v1/plans/validate` | Validate a plan without running it. Returns every error. |
| POST | `/v1/runs` | Validate and run a plan. Steps that need approval leave the run in `waiting_approval`. Daily run limit applies. |
| GET | `/v1/runs` | List runs. |
| GET | `/v1/runs/{id}` | Run with steps. |
| GET | `/v1/runs/{id}/events?after=` | Run event log. |
| POST | `/v1/runs/{id}/cancel` | Cancel a run. |
| GET | `/v1/approvals` | Pending approvals. |
| POST | `/v1/approvals/{id}/decision` | `approve` (must send the `args_hash` shown to the user) or `deny`. |
| POST | `/v1/teach` | Teach a phrase a plan. |
| GET | `/v1/overlay` | Taught phrases. |
| DELETE | `/v1/overlay/{id}` | Forget a taught phrase. |
| POST | `/v1/understand` | Match text against taught phrases. Returns a plan with `source: "overlay"`, or `no_match`. |
| POST | `/v1/chat` | One chat message. The thin NLU model names the intent, then a fixed reply is returned: SerpAPI `results`, one desktop `action` (`app.open` or `system.lock`) for the app to run, or a fixed sentence (`text`, `ask`, `refused`, `help`, `local_time`). No text is generated. |
| POST / GET | `/v1/devices` | Register or list devices. The first device is active; later ones wait for approval. |
| DELETE | `/v1/devices/{id}` | Remove a device. Ends the sign-ins registered with it and closes its connection. |
| POST | `/v1/devices/{id}/approve` | Approve a pending device from an active device of the same account. |
| POST | `/v1/devices/{id}/files` | List drives or a folder on a computer, answered at once (`drives` and `list`). |
| WS | `/v1/relay?device_id=` | A device's live connection (Authorization header). Carries file requests down to computers and device-list updates to all devices. |
| GET | `/v1/relay/info` | Where the live connection is and how to authenticate. |
| POST | `/v1/devices/{id}/file-requests` | Asks a computer for a file operation (or to open an app). 201 with `request_id`. 409 if the computer is offline. |
| GET | `/v1/file-requests/pending` | A computer's own queue of requests, for one that polls. Each request is handed out once. |
| GET | `/v1/file-requests/{request_id}` | `pending`, `processing`, `completed` or `failed`, with the result or error. Times out after 2 minutes (10 for `build_apk`). |
| POST | `/v1/file-requests/{request_id}/respond` | The target computer's answer, for one that polls rather than answering on its connection. |
| POST | `/v1/file-activity` | A computer reports a file operation it did on its own, for the activity log. 204. |
| GET | `/v1/sessions` | Where the account is signed in now: one entry per sign-in, newest first. `current` marks the caller's own. |
| POST | `/v1/sessions/heartbeat` | The app's presence check: `online`, `offline`, `reconnect` or `last_seen`, with optional device details. |
| POST | `/v1/sessions/{session_id}/revoke` | Signs another sign-in out. Its device loses access and the other devices are told. |
| GET | `/v1/activity` | The last 20 sign-ins, newest first (method, device, IP). |
| GET | `/v1/devices/activity` | Device activity log, newest first. Filters: `type`, `from`, `to`, `device_id` (session ids), `q` (plain text), `limit`, `offset`, `before_id`. |
| GET | `/v1/security-notifications` | Security history: `event_type`, `unread_only`, `limit`, `offset`. Includes `unread_count`. |
| GET | `/v1/security-notifications/pending` | Alerts not yet delivered to this device (`mark_delivered=true` marks them). |
| GET | `/v1/security-notifications/{id}` | One alert. |
| POST | `/v1/security-notifications/{id}/deliver` | Marks an alert delivered to this device. |
| POST | `/v1/security-notifications/{id}/read` | Marks an alert read. |
| POST | `/v1/security-notifications/read-all` | Marks every alert read. |
| POST | `/v1/security-notifications/{id}/acknowledge` | "That was me": confirms an alert and logs it. |
| POST / DELETE | `/v1/push-tokens` | Registers or removes this phone's FCM token. Needs a device session. |
| GET / PATCH | `/v1/security-settings` | Sign-in alerts and security-event alerts on or off. A change is announced to the other devices. |
| POST | `/v1/notify/task` | Sends a task result to the account's phones by push. Limited to 60 per hour. Returns `queued`. |
| POST | `/v1/memory/apps` | A computer reports its installed apps (active computer only). |
| POST | `/v1/memory/launches` | A device reports how a launch finished. Only the app or site name is kept. |
| POST | `/v1/memory/task-runs` | A finished multi-step task and how each step went. Working runs become routines. |
| GET | `/v1/memory` | What is learned: usage, routines, habits, failures, stated preferences. |
| GET | `/v1/memory/suggestions` | Up to three suggestions from the learned habits. |
| PUT / DELETE | `/v1/memory/preferences/{key}` | Set or clear a stated preference (`browser`, `editor`, `default_device`). |
| DELETE | `/v1/memory/history`, `/v1/memory/usage`, `/v1/memory/routines`, `/v1/memory/failures` | Forget history, one usage target (`kind`, `target`), a routine (`goal`), or the failures. |
| GET | `/v1/integrations/google/status` | Whether Google Workspace is configured and connected, and which services. |
| POST | `/v1/integrations/google/connect/start` | Starts the browser connection for Calendar, Gmail and/or Contacts. |
| GET | `/v1/integrations/google/callback` | Google sends the browser here after the connection (HTML page). |
| POST | `/v1/integrations/google/connect/poll` | Finishes the connection when the browser step is done. |
| POST | `/v1/integrations/google/disconnect` | Revokes and removes the Google connection. |
| GET / POST | `/v1/integrations/google/calendar/events` | List or create events. |
| GET | `/v1/integrations/google/gmail/messages` | List messages (`q`, `max_results`). |
| GET | `/v1/integrations/google/gmail/messages/{id}` | One message. |
| POST | `/v1/integrations/google/gmail/send` | Send a message. |
| GET / POST | `/v1/integrations/google/contacts` | Search or create contacts. |

Errors: 401 no or bad session, 403 not allowed, 404 not found in this account, 409 conflict
(for example a wrong approval hash or an approval that already ran), 422 invalid input
(plan errors are listed in `detail.errors`), 429 throttled or daily limit reached.

## Chat and the thin NLU model

`POST /v1/chat` runs each message through `mindsync-thin-nlu`, a small trained classifier (a MiniLM encoder with heads). It runs offline on CPU and makes no network calls. It is not a language model and it does not write replies.

The package is optional and is not in `requirements.txt`, so the Render deploy does not change. Install it locally with:

```
pip install "path/to/mindsync_thin_nlu-2.1.0-py3-none-any.whl[minilm]"
```

Without it, `/v1/chat` still answers `search ...` through SerpAPI and returns `nlu.available: false` for everything else. The first model call takes about 25 seconds while the weights load; later calls take well under a second. Only the intents in `app/chat.py` are acted on. Anything else is refused with a fixed sentence.

## Built-in tools

| Tool | Effect | Notes |
| --- | --- | --- |
| `fs.read` | read | Inside the account workspace, 64 KiB cap. |
| `fs.write` | write | Inside the workspace, 1 MiB cap, written atomically. |
| `fs.delete` | destructive | Always needs approval. |
| `http.get` | read | http/https only. Host must be on the account allowlist. Private, loopback and link-local addresses are refused. Redirects are not followed. |
| `web.search` | read | Web search through SerpAPI (Google engine). Daily search budget per account. |
| `respond` | read | Returns text to the user, 4000 chars max. |

Policy rules live in `app/policy_rules.json`. Decisions follow: deny beats
require_approval beats allow, and anything not allowed is denied.

## Limitations (differences from the design document)

- The design describes an on-device Dart engine with the backend as proposer. This backend
  runs the engine server-side in Python. The Python engine at
  `MindSync-design-and-logic/logic/execution_engine.py` is the reference it follows.
- No language model runs on the server, and no route calls one. Only taught phrases are
  understood.
- Not ported, on purpose, because they need a language model:
  - the LLM chat and assistant (`routers/chat.py`, `assistant/chat.py`, `intent.py`,
    `personalize.py`) and the LLM settings (`llm_provider`, Groq, Ollama);
  - the natural-language file search (`POST /remote-files/ai-parse`);
  - on-screen tasks (`routers/agent.py`, `assistant/computer.py`). Each step is chosen by a
    model, so the `computer_task` file operation and the agent skills are excluded too;
  - the memory parts that depend on model output: screenshot learning, notes, profile
    context and learned skills.
- Not ported: the verify-email routes of the old project (sign-up and sign-in codes cover
  verification); the grouped `/auth/devices` list (`/v1/devices` and `/v1/sessions` cover
  it); the daily cleanup timer (run `python -m scripts.cleanup` on a schedule).
- Remote files: the server holds no list of shared folders and no pause switch. The computer
  enforces both in its own app and refuses what is not shared or while paused. The
  desktop app currently answers `drives`, `list` and `read`; other operations get an error
  from the computer until it implements them.
- Presence is what the app reports by heartbeat. The live connection only shows whether a
  computer is reachable for file requests.
- Sessions created before the activity log existed get a sign-in entry the first time they
  are read; its method shows as "Earlier sign-in".
- Not implemented yet: the `kb.search`, `db.query`, `api.lookup` and `answer.extract` tools,
  the Google Web Search Service and Vertex adapters, and the two-person approval rule.
- `http.get` checks the address once before the request. The HTTP client resolves the host
  again, so DNS rebinding is not fully blocked.
- Device approval checks that the approver is an active device of the same session account.
  It does not verify a device key signature.
- Built with the standard library `sqlite3` and `unittest`, plus FastAPI, Pydantic, httpx,
  google-auth, cryptography and the PostgreSQL driver when `DATABASE_URL` is used.
