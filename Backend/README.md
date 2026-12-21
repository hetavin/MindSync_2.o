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
git-ignored.

### Environment variables (optional)

| Variable | Purpose |
| --- | --- |
| `MINDSYNC_GOOGLE_CSE_KEY` | Google Custom Search API key. Needed for the `web.search` tool. Without it, `web.search` fails with "not configured". |
| `MINDSYNC_GOOGLE_CSE_CX` | Google Programmable Search engine id, used with the key above. |

## Deploy on Render

The repository root has `render.yaml`, a Render Blueprint for this folder.

1. In Render, choose New > Blueprint and connect the GitHub repository.
2. Set the two secret values `MINDSYNC_GOOGLE_CSE_KEY` and `MINDSYNC_GOOGLE_CSE_CX` if you use web search.
3. Apply. The service starts with `uvicorn app.main:create_app --factory --host 0.0.0.0 --port $PORT`, checks `/v1/health`, and keeps the SQLite database on a persistent disk mounted at `/var/data`.

The disk needs a paid instance type. Without one, the database is lost on every restart.

## Tests

```
cd Backend
python -m unittest discover -s tests -t .
```

Covers plan validation, the policy gate, the runner (retries, timeouts, approvals,
cancel, resume, budgets) and the HTTP API (sign-in and TOTP, recovery codes, throttling,
path confinement, `http.get` allowlist, cross-account isolation, teach-once, devices).

## API (all under `/v1`)

Routes that need a session send `Authorization: Bearer <token>`.

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/health` | Liveness. |
| POST | `/auth/signup` | Create an account. Returns the TOTP secret, `otpauth://` URI and 8 recovery codes once. |
| POST | `/auth/signin` | Email, password and a 6-digit authenticator code, or a single-use recovery code. Returns a session token. Throttled after repeated failures. |
| POST | `/auth/signout` | End the current session. |
| GET | `/me` | Current account. |
| PUT | `/me/allowed-domains` | Set the hosts `http.get` may call. |
| GET | `/tools` | Tool catalogue with effect classes. |
| POST | `/plans/validate` | Validate a plan without running it. Returns every error. |
| POST | `/runs` | Validate and run a plan. Steps that need approval leave the run in `waiting_approval`. Daily run limit applies. |
| GET | `/runs` | List runs. |
| GET | `/runs/{id}` | Run with steps. |
| GET | `/runs/{id}/events?after=` | Run event log. |
| POST | `/runs/{id}/cancel` | Cancel a run. |
| GET | `/approvals` | Pending approvals. |
| POST | `/approvals/{id}/decision` | `approve` (must send the `args_hash` shown to the user) or `deny`. |
| POST | `/teach` | Teach a phrase a plan. |
| GET | `/overlay` | Taught phrases. |
| DELETE | `/overlay/{id}` | Forget a taught phrase. |
| POST | `/understand` | Match text against taught phrases. Returns a plan with `source: "overlay"`, or `no_match`. |
| POST / GET | `/devices` | Register or list devices. The first device is active; later ones wait for approval. |
| DELETE | `/devices/{id}` | Remove a device. |
| POST | `/devices/{id}/approve` | Approve a pending device from an active device of the same account. |

Errors: 401 no or bad session, 403 not allowed, 404 not found in this account, 409 conflict
(for example a wrong approval hash or an approval that already ran), 422 invalid input
(plan errors are listed in `detail.errors`), 429 throttled or daily limit reached.

## Built-in tools

| Tool | Effect | Notes |
| --- | --- | --- |
| `fs.read` | read | Inside the account workspace, 64 KiB cap. |
| `fs.write` | write | Inside the workspace, 1 MiB cap, written atomically. |
| `fs.delete` | destructive | Always needs approval. |
| `http.get` | read | http/https only. Host must be on the account allowlist. Private, loopback and link-local addresses are refused. Redirects are not followed. |
| `web.search` | read | Google Custom Search only. Daily search budget per account. |
| `respond` | read | Returns text to the user, 4000 chars max. |

Policy rules live in `app/policy_rules.json`. Decisions follow: deny beats
require_approval beats allow, and anything not allowed is denied.

## Limitations (differences from the design document)

- The design describes an on-device Dart engine with the backend as proposer. This backend
  runs the engine server-side in Python. The Python engine at
  `MindSync-design-and-logic/logic/execution_engine.py` is the reference it follows.
- No natural-language model is included. The NLU package (`.whl`) is not in the project.
  Only taught phrases are understood.
- Not implemented yet: remote devices and relay, remote files, learning loop, the
  `kb.search`, `db.query`, `api.lookup` and `answer.extract` tools, Google Web Search
  Service and Vertex adapters, two-person approval rule, PostgreSQL (SQLite is used; the
  store layer in `app/store.py` is where to swap it).
- `http.get` checks the address once before the request. The HTTP client resolves the host
  again, so DNS rebinding is not fully blocked.
- Device approval checks that the approver is an active device of the same session account.
  It does not verify a device key signature.
- Built with the standard library `sqlite3` and `unittest`, plus FastAPI, Pydantic and httpx.
