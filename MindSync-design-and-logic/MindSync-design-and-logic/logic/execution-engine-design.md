# Execution Engine: design

Status: draft v1 (2026-12-18). Reference code: `execution_engine.py` in this project (stdlib-only Python, runnable demo).

## Goal
Name: the app is called MindSync (decided 2026-12-18). The planner model inside it is the MindSync thin NLU.

After the planner turns a user command into a plan, the engine executes that plan reliably, safely and observably. The planner is the MindSync thin NLU model (no LLM, see "Planner: MindSync thin NLU"). The planner only proposes; the engine is a deterministic interpreter.

## Principles
1. Planner proposes, engine disposes. The LLM never executes anything. The engine runs only registered tools, after validation.
2. Plans are data, not code. No eval, no scripts in the plan. Data moves between steps only through templates like `{{steps.fetch.output.items.0}}`.
3. Every step is validated, permission-checked, bounded (timeout, retries, budget) and recorded.
4. Persist before and after acting, so any run can be resumed after a crash.
5. Tool output is untrusted data. It is never re-interpreted as instructions, and it can't change the plan without going back through validation.
6. No LLM in the control path. Only planning uses a model. Validation, policy, approvals and execution are deterministic code and human decisions.

## Mechanism (graphs)
The graphs are Mermaid. They render on GitHub, GitLab, in the VS Code Markdown preview and in most other Markdown viewers. Colours: purple is the trained model, teal is deterministic engine code and rules, amber is a person deciding, grey is data or storage.

### At a glance
```mermaid
flowchart TD
    U["<b>User command</b><br/>natural language"]
    P["<b>Planner</b><br/>MindSync thin NLU, no LLM"]
    PL["<b>Plan</b><br/>steps, args, dependencies"]
    subgraph E["Execution engine"]
        V["<b>Validate</b><br/>schema, tools, DAG"]
        G["<b>Policy gate</b><br/>rules, approvals"]
        S["<b>Scheduler</b><br/>parallel DAG"]
        R["<b>Step runner</b><br/>retry, timeout"]
        V --> G --> S --> R
    end
    T["<b>Tool adapters</b><br/>APIs, DB, shell, browser"]
    ST["<b>State store</b><br/>outputs, resume"]
    EV["<b>Event stream</b><br/>live status, audit"]
    U --> P
    P -.->|"unclear: ask the user"| U
    P --> PL
    PL --> E
    E <--> T
    E <--> ST
    E --> EV
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef engine fill:#E1F5EE,stroke:#0F6E56,color:#085041
    class U,PL,T,ST,EV data
    class P model
    class V,G,S,R engine
    style E fill:#F4FBF8,stroke:#0F6E56,color:#085041,stroke-dasharray:4 3
```

Nothing the model produces runs until it has passed validation and the policy gate. If the planner is unsure, it asks the user instead of guessing. Every transition is written to the state store, so a run can resume with the same `run_id`.

### From NLU result to engine plan
```mermaid
flowchart TD
    R["<b>NLU result</b><br/>intent, plan items, flags"] --> Q1{"Clear and in scope?"}
    Q1 -->|"ambiguous, unknown, out of scope, needs context"| ASK["<b>Ask the user</b><br/>nothing runs"]
    Q1 -->|yes| Q2{"Each plan item<br/>can be compiled?"}
    Q2 -->|"unrecognized, no tool, low confidence"| ASK
    Q2 -->|"prohibited by a negation"| DROP["<b>Drop the step</b><br/>record a policy deny"]
    Q2 -->|yes| MAP["<b>Map to engine step</b><br/>action to tool, entities to args"]
    MAP --> Q3{"ask_user or<br/>approval_required?"}
    Q3 -->|yes| APP["<b>Person approves the plan</b><br/>before anything runs"]
    Q3 -->|no| VAL["<b>Engine plan JSON</b><br/>validate, policy gate, run"]
    APP --> VAL
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class R model
    class Q1,Q2,Q3,MAP,DROP,VAL rule
    class ASK,APP human
```

A step the model marks as prohibited is dropped and recorded as a policy deny. An unrecognized part, a missing tool or low confidence sends the command back to the user, and nothing runs.

### Policy gate and approvals at a glance
```mermaid
flowchart TD
    A["<b>Step ready</b><br/>arguments resolved"] --> G["<b>Policy gate</b><br/>rules only, no LLM"]
    G --> AL["<b>Allow</b><br/>a rule permits it"]
    G --> RA["<b>Require approval</b><br/>destructive, risky"]
    G --> DN["<b>Deny</b><br/>no rule allows it"]
    AL --> RUN["<b>Run step</b><br/>tool adapter call"]
    RA --> H["<b>Human decides</b><br/>approve, deny, expire"]
    H -->|approved| RUN
    H -->|"denied or expired"| SK["<b>Skip and log</b><br/>dependents skipped"]
    DN --> SK
    classDef neutral fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class A,RUN,SK neutral
    class G,AL,RA,DN rule
    class H human
```

Rules decide, with no LLM. Only a person can approve a risky step, and a request nobody answers expires as a denial.

### Run loop (per step)
```mermaid
flowchart TD
    S["<b>Scheduler</b><br/>steps whose dependencies succeeded"] --> G["<b>Policy gate</b><br/>allow, approve or deny"]
    G -->|"allowed or approved"| RUN["<b>Run step</b><br/>resolve args, timeout, tool call"]
    G -->|"denied or expired"| SK["<b>Skip step</b><br/>and its dependents"]
    RUN --> OK{"Tool call<br/>succeeded?"}
    OK -->|"transient error"| RT["<b>Retry with backoff</b><br/>reads or idempotent steps only"]
    RT --> RUN
    OK -->|yes| REC["<b>Record result</b><br/>state store and event stream"]
    OK -->|"permanent error or retries used up"| FL["<b>Mark failed</b><br/>on_failure decides what happens next"]
    SK --> REC
    FL --> REC
    REC --> NX{"Steps left?"}
    NX -->|yes| S
    NX -->|"no, or run aborted"| DN["<b>Run report</b><br/>per-step status and outputs"]
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef neutral fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    class S,G,RUN,OK,RT,NX rule
    class SK,REC,FL,DN neutral
```

Retries apply only to reads and to steps marked idempotent. A failure follows the step's `on_failure`: abort the run, or continue with independent branches. Fallback steps are planned for engine v2.

### Step lifecycle
```mermaid
stateDiagram-v2
    [*] --> pending
    pending --> skipped: dependency failed or skipped
    pending --> waiting_approval: gate requires approval
    pending --> running: dependencies succeeded and gate allows
    pending --> cancelled: run aborted
    waiting_approval --> running: approved
    waiting_approval --> skipped: denied or expired
    running --> running: transient error, retry with backoff
    running --> succeeded: tool returned
    running --> failed: permanent error or retries exhausted
    succeeded --> [*]
    failed --> [*]
    skipped --> [*]
    cancelled --> [*]
```

`pending` is implicit and `waiting_approval` is planned. The reference code currently has running, succeeded, failed, skipped and cancelled. Resuming a run keeps the succeeded steps and re-runs everything else.

### Approval sequence
```mermaid
sequenceDiagram
    participant S as Scheduler
    participant G as Policy gate
    participant DB as State store
    participant A as Approver
    S->>G: decide(step, resolved args)
    G-->>S: require_approval, rule id
    S->>DB: save approval request with args hash and expiry
    S->>A: notify with template preview
    Note over S,A: other branches keep running
    A->>DB: approve or deny (authenticated)
    DB-->>S: decision event
    alt approved and args hash matches
        Note over S,A: run the step
    else denied or expired
        Note over S,A: skip the step and its dependents
    end
```

## Plan JSON (v1)
```json
{
  "plan_version": "1",
  "goal": "Fetch data, summarise, write report, publish, clean up",
  "steps": [
    {"id": "fetch", "tool": "http.get", "args": {"url": "https://example.com/data"}},
    {"id": "sum", "tool": "llm.summarize", "args": {"text": "first item: {{steps.fetch.output.items.0}}"}},
    {"id": "report", "tool": "fs.write", "args": {"path": "report.md", "content": "{{steps.sum.output.summary}}"}},
    {"id": "publish", "tool": "net.publish", "args": {"path": "{{steps.report.output.path}}"}, "on_failure": "continue"},
    {"id": "cleanup", "tool": "fs.delete", "args": {"path": "tmp/"}, "depends_on": ["report"]}
  ]
}
```

| Field | Meaning |
|---|---|
| `id` | Unique step id |
| `tool` | Name in the tool registry (anything else is rejected) |
| `args` | Tool arguments; may contain `{{steps.<id>.output.<path>}}` references |
| `depends_on` | Extra ordering. References add dependencies automatically |
| `retry` | `max_attempts`, `backoff_s`, `idempotent` (writes retry only if true) |
| `timeout_s` | Per-attempt limit (tool default if omitted) |
| `on_failure` | `abort` (default) or `continue` (independent branches keep running) |

Planned later: `when` (condition, safe expression language such as CEL or JMESPath), `requires_approval`, `idempotency_key`, `compensate` (undo step).

## How a run works
1. Validate (static, before anything runs): JSON schema, unique ids, known tools, required and unexpected args, dependencies exist, no cycles. If it fails, send the error list back to the planner for repair (cap at 2-3 attempts).
2. Policy gate: is this user allowed to call this tool? Effect class per tool is `read`, `write` or `destructive`. Destructive steps need approval. Check budgets (max steps, wall time, cost, parallelism).
3. Schedule: run steps whose dependencies succeeded, in parallel up to a limit. Dependents of a failed or skipped step are skipped.
4. Run step: resolve references, apply timeout, retry transient errors with backoff, record the result.
5. Persist: append-only event log plus a state snapshot after every transition. Resuming a run with the same `run_id` skips succeeded steps.
6. Report: per-step status, outputs and errors; stream events to the UI.

Step statuses: running, succeeded, failed, skipped, cancelled. Add `waiting_approval` when approvals become asynchronous.

## Planner: MindSync thin NLU (no LLM)
Package `mindsync-thin-nlu` 2.0.0: MiniLM encoder plus heads, 26.0M parameters, runs offline on CPU. 64 intents, 93 actions. README accuracy on 694 hand-written commands: intent 93.5%, action 89.5%, entity F1 85.3%; on the harder hand-written set: action 75.4%, entity F1 77.9%. The model is still in training, so treat its output as probable, not certain.

`ThinNLU().predict(text)` already returns a `plan`: a list of items with `order`, `action`, `text`, `entities`, `depends_on`, `if` / `unless`, `checks_condition`, `recovery_for`, `on_failure` (item number or `ask_user`), `prohibited`, `confidence`, and `action: "unrecognized"` for parts no known action fits. A thin compiler turns it into engine plan JSON:

| NLU `plan` item | Engine plan |
|---|---|
| `order` | step id `s<order>` |
| `action` | `tool`, through an action-to-tool table. An action with no tool is rejected |
| `entities` | `args`, after deterministic resolvers per entity type (contact lookup, time parsing, app names). A failed resolver means ask the user |
| `depends_on` | `depends_on` |
| `if` / `unless`, `checks_condition` | run condition on the tested step's result (engine v2 feature, `when`) |
| `recovery_for`, `on_failure` = item number | fallback step that runs only if that step fails (engine v2 feature) |
| `on_failure` = `ask_user` | park the step and ask the user |
| `prohibited: true` | never compile the step, and record a policy deny |
| `confidence` | below a threshold: ask the user. Write and destructive steps always need approval, whatever the confidence |
| `action: "unrecognized"` | cannot compile, so ask the user |
| `intent` is `ambiguous` or `unknown`, `needs_clarification`, `out_of_scope`, external references (`requires_context`) | do not execute; clarify |
| `constraints.ask_user` or `approval_required` | plan-level approval before anything runs |

Notes:
- Entity values are rebuilt from preprocessed tokens (for example "doesn't" becomes "does not"). For message bodies, use the user's original text where possible.
- Record the NLU version (`thin_nlu.__version__`) with every run so results are reproducible while the model changes.
- Feedback loop: log the text, the plan, approver edits and denials, and the outcome. Corrections are labelled training data. Keep the hand-written sets as a release gate for each new model.
- `ThinNLU(model_dir=...)` loads any `nlu_model.pt` with `torch.load`; only point it at checkpoints you trust.

## Policy gate and approvals
No LLM anywhere in this path. Decisions come from deterministic rules, so they are reproducible, testable and can't be talked around by prompt injection. Approvals come from authenticated humans.

### Decision
`decide(ctx, step, resolved_args)` returns `allow`, `deny` or `require_approval`, plus the matching rule id and a reason.
- Inputs: who (user, role, tenant), what (tool and its effect class, taken from the registry and never from the plan), where (resolved args such as path prefix, domain, amount, row count), how much (per-run and daily counters), context (interactive or scheduled).
- Evaluate twice: once on the whole plan after validation (tool allowlist, step count, any destructive steps, preview for the user), and again per step after references resolve, because the real arguments only exist then.
- Rules are data. Deny beats allow, and the default is deny. Conditions use plain equality, prefix, allowlist and threshold checks, or a small safe language such as CEL. No eval.
- A plan may ask for more control (`requires_approval: true`) but can never lower it.

```yaml
- id: delete-needs-approval
  match: {effect: destructive}
  action: require_approval
- id: web-allowlist
  match: {tool: http.get}
  when: host(args.url) in tenant.allowed_domains
  action: allow
- id: editor-writes
  match: {effect: write, role: editor}
  when: startswith(args.path, "/workspace/")
  action: allow
- id: default
  action: deny
```

### Approval lifecycle
1. The gate returns `require_approval`. The step becomes `waiting_approval` and the engine saves an approval request: approval_id, run_id, step_id, tool, resolved args, args_hash, requested_by, expires_at. No thread blocks; independent branches keep running and dependents wait.
2. Notify the approver (UI, Slack or email) with a preview built from a fixed template over the resolved args: tool, exact paths, counts, effect. Never an LLM-written summary, since a model could mislead the approver.
3. An authenticated approver who is allowed to approve this tool chooses approve, deny or edit. For high-risk tools, require a second person or someone other than the requester.
4. An approval binds to (run_id, step_id, args_hash), is single-use and expires. If the arguments change, or an edit is made, re-validate and run the gate again.
5. Approved: the step becomes ready and the engine resumes from saved state. Denied or expired: the step is skipped, its dependents are skipped, and `on_failure` applies.
6. Audit every decision: rule id, hash of the inputs, approver, time, reason.

Unattended runs (scheduled): destructive steps park as `waiting_approval` and notify, or are denied by policy. Never auto-approve.

### Risk tiers
| Tier | Example | Default |
|---|---|---|
| Low | read-only calls | allow, log |
| Medium | reversible writes inside the user's workspace | allow within rule limits, log |
| High | delete, send, spend money, external side effects | require approval |

### Build order
1. `decide()` with default deny and an audit log.
2. `waiting_approval` persisted with `args_hash`, plus approve and deny API calls.
3. Approval UI and notifications.
4. Rule files, budgets, two-person rule, expiry sweep.

The reference code currently uses an in-process `approve` callback, and a denial just skips the step. Steps 1 and 2 replace that.

## Learning loop (NLU planner and engine)
Goal: both units improve from real use without weakening safety. The planner learns from corrections. The engine learns how to run things better. Neither learns what it is allowed to do.

### Principles
1. Log every interaction as an episode: text, NLU version, NLU output, compiled plan, policy decisions, approvals, user edits and the outcome.
2. Decide whose mistake it was before learning from it: NLU error, tool error, policy decision, or the user changing their mind. Never train the NLU on tool outages.
3. The NLU learns at two speeds: a personal overlay that applies from the next command, and gated retraining that ships as a new model version. No online weight updates, because one bad correction could damage the model and old skills can be forgotten.
4. The engine learns operating parameters and proposes rules. It never changes effect classes, deny rules or approval requirements by itself. It may tighten on its own; loosening always needs a person.
5. Nothing ships without a release gate: frozen hand-written sets, replay of logged episodes, shadow run, canary, rollback.
6. Learn only from trusted signals. Habit approvals, unattended runs, tool output and message contents are not labels.
7. Privacy first: opt-in, de-identified data, and the per-user overlay stays separate from the global model.

### At a glance
```mermaid
flowchart TD
    USER["<b>User</b><br/>commands, corrections, approvals"]
    subgraph RT["Runtime"]
        NLU["<b>NLU planner</b><br/>current model + personal overlay"]
        ENG["<b>Execution engine</b><br/>validate, policy gate, run"]
        NLU --> ENG
    end
    USER --> NLU
    ENG -->|"result or question"| USER
    ENG --> LOG["<b>Episode log</b><br/>text, plan, decisions, outcome"]
    USER -.->|"edits, answers, undo"| LOG
    LOG --> LAB["<b>Attribution and labelling</b><br/>whose mistake was it?"]
    LAB --> L1["<b>NLU learner</b><br/>overlay now, retrain later"]
    LAB --> L2["<b>Engine tuner</b><br/>timeouts, retries, defaults"]
    L1 --> GATE{"Release gate<br/>frozen sets, replay, canary"}
    GATE -->|pass| NLU
    GATE -->|fail| KEEP["<b>Keep current model</b>"]
    L2 --> ENG
    L2 -.->|"rule suggestions"| HUM["<b>Person reviews</b><br/>accept or reject"]
    HUM -->|accepted| ENG
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class USER,LOG,KEEP data
    class NLU,L1 model
    class ENG,LAB,L2,GATE rule
    class HUM human
    style RT fill:#F7F7F7,stroke:#5E5E5E,color:#2C2C2C,stroke-dasharray:4 3
```

Runtime commands become episodes. Labelling decides whose mistake each one was, and the result feeds two learners: the NLU learner (overlay now, retrain later) and the engine tuner. A retrained model only replaces the current one if it passes the release gate. Rule suggestions from the tuner go to a person.

### Signals and labels
| Signal | What it means | Label |
|---|---|---|
| User edits the plan (changes an action or entity) | The model was wrong | Gold: the corrected plan |
| User picks one of the `candidate_intents` when asked | Clarification answer | Gold: the intent |
| User rephrases the same command soon after | The first reading was probably wrong | Negative for the first plan (weak), positive for the second if it succeeds |
| User undoes or cancels right after the run | The plan was wrong or unwanted | Negative |
| Approved unchanged, ran, no undo | Probably right | Silver, low weight (people approve out of habit) |
| Approval denied or expired | The plan or step was unwanted | Negative; the reason decides whether it is an NLU or a policy matter |
| Tool failure, timeout, network error | Engine or tool problem | Not an NLU label; goes to engine statistics |
| No feedback, unattended run | Unknown | Ignored |

### NLU planner: fast path and slow path
```mermaid
flowchart TD
    C["<b>Correction or confirmation</b><br/>from a user"] --> Q{"Trusted label?"}
    Q -->|"no: habit approval, tool failure, no feedback"| SK["<b>Do not learn</b>"]
    Q -->|yes| FAST["<b>Fast path: personal overlay</b><br/>aliases, entity fixes, correction cache<br/>applies from the next command"]
    Q -->|yes| DS["<b>Dataset</b><br/>gold, silver, negative<br/>versioned, opt-in, de-identified"]
    DS --> TR["<b>Retrain on a schedule</b><br/>new data plus replay of old data"]
    TR --> G{"Release gate"}
    G -->|"frozen sets, replay and shadow pass"| CAN["<b>Canary, then promote</b><br/>keep the old model for rollback"]
    G -->|"any regression"| KEEP["<b>Keep current model</b>"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    class C,SK,KEEP data
    class TR,CAN model
    class Q,FAST,DS,G rule
```

Fast path (per user, deterministic, applies from the next command):
- Personal lexicon: aliases and names (contacts, apps, "mom") used to fix entity spans.
- Correction cache: a normalised command, or a very similar one by embedding distance, maps to the corrected actions and entities.
- Per-action confidence thresholds recalibrated from logged outcomes. `decode_config.json` already holds per-intent thresholds, `step_fill_min` and `complex_fill_min`, so these can be tuned from logs without retraining.

Slow path (new model version):
- Dataset: new gold, negative and silver episodes plus the original training data (replay, so old skills are not forgotten). Oversample corrected and low-confidence cases.
- Retrain on a schedule or after N new gold labels, using your `train` and `tune` flow.
- Release gate: no drop beyond a set tolerance on the frozen hand-written sets (README today: intent 93.5%, action 89.5%, entity F1 85.3%, harder set action 75.4%), improvement on the new failures, replay of logged episodes, then shadow run and canary. Run the old and new model side by side with `ThinNLU(model_dir=...)`, and keep the old version for rollback.
- New actions: repeated `out_of_scope` or `unrecognized` commands are clustered into a backlog. A person decides to add an action. It needs a tool, training rows and a retrain, since it changes the label set.
- Active learning: when the model is unsure (low margin, `candidate_intents`), ask one short question. The answer is a gold label. Cap how often you ask.

### Engine: what it learns and what stays human
| Learned automatically | Proposed, a person decides | Never learned |
|---|---|---|
| Timeouts from observed latency (for example p95 times a margin) | Auto-allow rule after many identical approvals ("you approved this 12 times, allow it?") | Effect classes (read, write, destructive) |
| Retry counts and backoff per tool; circuit breaker after repeated failures | Fallback step after repeated failure of a tool | Deny rules and default deny |
| Choice between equivalent tools by success rate | New action-to-tool mapping | Approval requirement for destructive steps |
| Per-user defaults (default music app, preferred messaging app) after N consistent choices; shown to the user and reversible | New resolver rules (for example a contact alias that is not yet confirmed) | The policy gate itself |

Tightening can be automatic, for example requiring approval for a tool that keeps failing. Loosening always needs a person.

### Safety rails
- Poisoning and drift: weight and rate-limit each user's feedback. The per-user overlay never leaks into the global model. Global training uses only opted-in, de-identified data, confirmed by a reviewer or by agreement across users.
- Tool output and message bodies are never labels or rules.
- Every run records the NLU version, overlay version and rule version, so results can be reproduced.
- Overlay entries are visible and deletable by the user ("forget this").
- Keep a rollback for models, overlay and tuned parameters.

### Metrics
- NLU: frozen-set accuracy per release (intent, action, entity F1), and live correction rate, clarification rate, rephrase rate, undo rate, out-of-scope rate and calibration error.
- Engine: success rate and p95 latency per tool, retry rate, approval wait time, and the share of approvals approved unchanged (a high share means approval fatigue and is a candidate for a policy suggestion).
- Overall: tasks completed without a user correction.

### Build order
1. Episode logger with versions and attribution (no learning yet).
2. Labelling rules and a frozen evaluation harness (frozen sets plus replay).
3. Personal overlay (lexicon, correction cache) and per-action threshold calibration.
4. Engine statistics and tuner (timeouts, retries), plus policy suggestions for a person.
5. Retraining pipeline with the release gate, shadow run and canary.
6. Active-learning questions and the new-action backlog.

### Open questions
- Learn per user on the device, across users on a server, or both? (Assumed here: per-user overlay plus opt-in global retraining.)
- How often can you ask for a correction before it becomes annoying?
- Who reviews proposed policy rules and new actions?
- Where does training run, and how long may a release cycle take?
- Apps: see "Decisions needed for the apps".

## Teach once: no repeated unknowns
Requirement: when a user teaches the system something new, the second time it must work. No "unknown", no "out of scope", no "ambiguous", and no repeat of the same question. This needs no retraining: the teaching is saved at once in the personal overlay and applied before the model runs. Build it early, because it gives the visible behaviour first.

Understanding is not permission. Teaching changes what the NLU understands. It never changes what the engine is allowed to do. A taught command that maps to a destructive action still goes through the policy gate and approval.

### Flow
```mermaid
flowchart TD
    CMD["<b>Command</b><br/>from the user"] --> OV{"Taught before?<br/>overlay lookup"}
    OV -->|"yes: exact or pattern match"| TAUGHT["<b>Use the taught plan</b><br/>no unknown, no repeat question"]
    OV -->|no| M["<b>NLU model</b><br/>predict"]
    M --> Q{"Understood?"}
    Q -->|yes| PLAN["<b>Plan</b>"]
    Q -->|"unknown, ambiguous, out of scope"| ASK["<b>Ask once</b><br/>pick an action, explain it, or teach a routine"]
    ASK --> SAVE["<b>Save immediately</b><br/>overlay entry plus a regression test"]
    SAVE --> TAUGHT
    TAUGHT --> PLAN
    PLAN --> GATE["<b>Policy gate</b><br/>understanding is not permission"]
    GATE --> RUN["<b>Run, ask approval or deny</b><br/>by the rules"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class CMD,PLAN data
    class M model
    class OV,Q,TAUGHT,SAVE,GATE,RUN rule
    class ASK human
```

The overlay is checked first. A hit skips the model's doubt (its unknown, ambiguous or out-of-scope result) and its clarification question. A miss goes to the model, and if the model is unsure, the user is asked once. The answer is saved before anything else happens.

### Four kinds of "new"
| New thing | Example | How it is learned | Retraining needed? |
|---|---|---|---|
| New phrasing for a known action | "ping rahul" means call rahul | Overlay entry: the exact phrase plus a pattern with slots ("ping {contact}") | No |
| New name or word | "mom" is a saved contact | Lexicon entry (alias to canonical value), checked by the entity resolver | No |
| New routine | "good night" means wifi off, brightness low, alarm for 7 | Macro: an ordered list of known actions with entities, stored under that phrase and run as a normal plan | No |
| New action with no tool | "order my usual coffee" | The system says it understood and has no tool yet (never "unknown"), and adds it to a backlog. When a tool exists, the action is added and trained | Yes, plus a tool |

### Rules
- Precedence at inference: taught exact match, then taught pattern, then domain pack, then the model.
- One example is enough. The phrase is stored as a pattern with slots, so close variants work ("ping mohit"). Slot values still go through the deterministic resolvers. If a slot cannot be resolved (no such contact), ask about that slot only.
- A fuzzy match below the confidence bar asks one yes/no question ("did you mean call rahul?"). A yes stores the variant, so it is never asked again.
- Clarification answers are remembered too. If the user picked one of the `candidate_intents` for a phrase, that choice is stored for that phrase.
- If a taught rule misfires (the user undoes or edits the result), demote it and ask again. The latest correction wins and the history is kept.
- Every taught example is also saved as a regression test, so a model upgrade cannot silently forget it.
- The user can list and delete what was taught ("forget this").

### Remember my choice (permission)
Approvals are separate from teaching. To stop the user being asked again and again, the approval prompt can offer: this time only, this run, or always for a narrow scope (this tool and this folder or contact, with an expiry). Choosing "always" creates a scoped policy rule. That is a person's decision, and it can be reviewed and revoked. Destructive and irreversible actions default to "this time only", and an admin can forbid "always" for them.

### Acceptance tests
| Test | Passes when |
|---|---|
| Teach once | An unknown command is taught once. The same command next time returns the taught plan with no clarification and no unknown |
| Variants | A slot variant ("ping mohit") works without asking. A paraphrase asks at most once, then never again |
| Persistence | Still works after a restart and after a base model upgrade (replay suite) |
| Isolation | What project A taught does not change project B |
| Forget | After the user deletes an entry, behaviour goes back to the model's |
| No permission bypass | A taught phrase that maps to a destructive action still goes through approval |
| Misfire | A taught rule that the user undoes is demoted and asked about again |
| Never-worse | A new base model passes the full regression suite before release |

## Using the NLU in other projects (portable and stronger)
Requirement: when thin NLU is used in another project, it should be at least as capable as before, and better as it learns.

### Layers and flow
```mermaid
flowchart TD
    BASE["<b>Base NLU model</b><br/>shared, versioned"]
    DOM["<b>Domain packs</b><br/>optional vocabularies, routines"]
    subgraph PA["Project A"]
        OA["<b>Overlay A</b><br/>taught phrases, aliases, routines"]
    end
    subgraph PB["Project B"]
        OB["<b>Overlay B</b><br/>taught phrases, aliases, routines"]
    end
    BASE --> PA
    BASE --> PB
    DOM -.-> PA
    DOM -.-> PB
    PA -.->|"opt-in, de-identified"| DATA["<b>Shared dataset</b>"]
    PB -.->|"opt-in, de-identified"| DATA
    DATA --> TRAIN["<b>Retrain</b><br/>new data plus replay"]
    TRAIN --> GATE{"Never-worse gate<br/>frozen sets and all taught tests"}
    GATE -->|pass| NEW["<b>New base version</b><br/>replaces the base in every project"]
    GATE -->|fail| KEEP["<b>Keep current version</b>"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    class DATA,KEEP data
    class BASE,TRAIN,NEW model
    class DOM,OA,OB,GATE rule
    style PA fill:#F7F7F7,stroke:#5E5E5E,color:#2C2C2C,stroke-dasharray:4 3
    style PB fill:#F7F7F7,stroke:#5E5E5E,color:#2C2C2C,stroke-dasharray:4 3
```

Inference order: project overlay, then domain pack, then base model. A project overlay stays in its project, so one project's slang does not change another. Only opted-in, de-identified examples flow into the shared dataset, and from there through retraining and the gate.

### What travels
| Piece | Scope | How it moves |
|---|---|---|
| Base model weights and `decode_config.json` | All projects | New package version (wheel) |
| Domain pack (lexicon, routines, thresholds) | Projects in one domain | Importable, versioned JSON file |
| Project overlay (taught phrases, aliases, routines) | One project or one user | Export and import file. It can be merged into a pack on purpose |
| Cumulative regression suite (frozen sets plus taught tests from opted-in packs) | Release process | Lives in the training repository |

### Never-worse rule
A new base version ships only if it passes the cumulative regression suite: no drop beyond tolerance on the frozen hand-written sets, and every opted-in taught test still passes. That makes "stronger than before" a tested claim on everything the system has been taught. It cannot guarantee better results on inputs it has never seen, and a new domain may need its own pack.

Compatibility: versions follow semver. The output keys (`CORE_KEYS`) and existing action names stay stable, and changes are additive. A new action goes into a minor version. Removing one needs a deprecation period.

### Proposed API
```python
nlu = ThinNLU(overlay_dir="~/.myproject/nlu")     # base model plus the project's own overlay
r = nlu.predict("ping rahul")                      # overlay first, then the model
nlu.teach("ping rahul", actions=["call_contact"], entities={"contact": "rahul"})
nlu.teach_alias("mom", entity="contact", value="<saved contact name>")
nlu.teach_routine("good night", steps=[...])       # known actions, in order
nlu.feedback(episode_id, outcome="undo")           # demotes a rule that misfired
nlu.export_pack("my_pack.json"); nlu.import_pack("my_pack.json")
```
These methods do not exist in the 2.0.0 package; they are the proposed additions. The overlay is a file or SQLite database in the project's data folder. `predict()` stays thread-safe (it already uses a lock). Results should include a `source` field ("overlay", "pack" or "model") and the NLU, pack and overlay versions.

## Information lookup: web and databases (no generative LLM)
Requirement: when the user asks for information the system has no action for, it should look it up in a database or on the web instead of saying "unknown".

Is it possible? Yes, with limits:
- It can find and show information, with sources. It can give a direct answer when the data is structured (a database value, a weather or currency API) or when a short answer span can be extracted from a retrieved passage.
- Without a generative model it will not write a new summary or reason across several sources. When it cannot extract an answer, it shows the best results and says so.
- "Any database" works through a catalog of registered, read-only, parameterised queries. It does not mean free-form SQL generated from the user's words, because that needs a semantic parser or an LLM.
- "Google" is the hard part today (see the provider table).

### Flow
```mermaid
flowchart TD
    CMD["<b>Command</b><br/>from the user"] --> NLU["<b>NLU planner</b>"]
    NLU --> Q{"Known action?"}
    Q -->|yes| ACT["<b>Normal plan</b><br/>engine runs it"]
    Q -->|"no: question or out of scope"| INFO{"Information request?<br/>intent or question rule"}
    INFO -->|no| ASK["<b>Ask once or teach</b>"]
    INFO -->|yes| ROUTE{"Source router<br/>explicit source, catalog match"}
    ROUTE -->|"internal data"| DB["<b>Database or document search</b><br/>named read-only queries"]
    ROUTE -->|"structured facts"| API["<b>Knowledge APIs</b><br/>weather, currency, encyclopedia"]
    ROUTE -->|"anything else"| WEB["<b>Web search provider</b><br/>swappable adapter"]
    DB --> EX["<b>Extract and rank</b><br/>no generative LLM"]
    API --> EX
    WEB --> EX
    EX --> ANS["<b>Answer with sources</b><br/>direct answer, or top results"]
    ANS --> LOG["<b>Log feedback</b><br/>clicks, corrections, gaps"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class CMD,ACT,ANS,LOG data
    class NLU,EX model
    class Q,INFO,ROUTE,DB,API,WEB rule
    class ASK human
```

Every lookup tool is read-only and passes the same policy gate as any other step.

### NLU changes
- Add an `information_request` intent with entities `query`, `topic`, `source`, `time` and `place`. Train it on question forms ("what is", "who is", "how many", "when did", "tell me about", "search google for"), in every language you support. This needs a retrain.
- Until then, use a deterministic question rule (question words, a trailing "?", "tell me about", "search for") when the model returns `out_of_scope` or `unknown`. An `ambiguous` result is still clarified as before.
- Explicit sources win: "on google" goes to web search, "in the database" to the database route, "from wikipedia" to the knowledge APIs.
- Keep the existing actions that already cover lookups (`search_in_app`, `get_news`, `get_time_date`, `translate`, `compare_items`). Information lookup is for everything else.

### New tools (all read-only)
| Tool | Purpose |
|---|---|
| `web.search` | Query a search provider; returns normalised results (title, url, snippet, date) |
| `web.fetch` | Fetch one page as text, with network-safety and size limits |
| `kb.search` | Full-text search over internal documents (BM25 or a search index) |
| `db.query` | Run one named, parameterised, read-only query from the data source catalog |
| `api.lookup` | Structured facts: weather, currency, time zones, encyclopedia entries |
| `answer.extract` | Pick an answer span from passages with a confidence score. No text generation |
| `respond` | Show the answer and its sources to the user |

Example plan the compiler could produce for "what is the tallest mountain in the solar system":
```json
{
  "plan_version": "1",
  "goal": "Answer an information request",
  "steps": [
    {"id": "s1", "tool": "web.search", "args": {"query": "tallest mountain in the solar system", "max_results": 5}},
    {"id": "s2", "tool": "answer.extract", "args": {"question": "tallest mountain in the solar system", "passages": "{{steps.s1.output.snippets}}"}},
    {"id": "s3", "tool": "respond", "args": {"answer": "{{steps.s2.output.answer}}", "sources": "{{steps.s1.output.results}}"}}
  ]
}
```

### Source router (deterministic)
1. An explicit source in the command wins.
2. Otherwise score the data source catalog (topics, entity types, keywords) against the NLU entities. A score above the threshold routes to that database or document index.
3. Structured-fact types (weather, currency, time) go to the knowledge APIs.
4. Everything else goes to web search.

### Data source catalog (databases)
```yaml
- id: orders_db
  type: postgres
  secret: ref/orders_readonly       # a reference to a secret, never the password itself
  sensitivity: internal             # public, internal or restricted (restricted needs approval)
  max_rows: 50
  timeout_s: 5
  queries:
    - id: orders_by_customer
      match: {entities: [customer], keywords: [order, orders]}
      sql: "SELECT id, status, total FROM orders WHERE customer_id = :customer_id ORDER BY created_at DESC LIMIT :limit"
      params:
        customer_id: {type: int, resolve: customer.lookup}
        limit: {type: int, max: 50}
```
Rules: read-only database accounts, named parameterised queries only (never build SQL by joining text), row-level security as the requesting user, row and time limits, every query audited. Text columns can be searched with the database's full-text index (for example Postgres full-text search or SQLite FTS5).

### Web search providers (checked 2026-12-18)
Keep the provider behind one adapter (`search(query, n, region, language)` returning normalised results) so it can be swapped. The market changed twice recently. Current decision: Google only (see Google-only mode below).

| Option | Status | Notes |
|---|---|---|
| Google Custom Search JSON API | Closed to new customers since 2026-01-20; ends 2027-01-01 | New engines can search at most 50 domains, not the whole web |
| Google full-web search API ("Web Search Service API") | Documented as partner-only, with sign-up by form. Features and pricing not published | Worth applying for if you need Google results |
| Vertex AI Search | Google's route for your own content or up to 50 domains | Not whole-web |
| Bing Search API | Retired 2025-08-11 | |
| Brave Search API | Independent index. Pricing page lists $5 per 1,000 requests, with $5 of credit each month | Check current terms before committing |
| SERP-scraping services (for example SerpApi) | Return live Google results by scraping Google | Google's terms do not allow scraping, so this is a legal and continuity risk |
| Other agent-oriented search APIs (Exa, Tavily, Firecrawl, You.com) | Available | Compare coverage, price and whether you may store results |
| Your own index (Meilisearch, Typesense, Elasticsearch) | Self-hosted | For your own content only |

Sources: https://developers.google.com/custom-search/v1/overview , https://programmablesearchengine.googleblog.com/ , https://www.searchenginejournal.com/google-documents-partner-only-api-for-full-web-search-results/ , https://learn.microsoft.com/en-us/lifecycle/announcements/bing-search-api-retirement , https://api-dashboard.search.brave.com/app/plans , https://developers.google.com/web-search-service/using_rest , https://developers.google.com/web-search-service/reference/rest/v1/TopLevel/search , https://developers.google.com/custom-search/v1/cse/list

### Google-only mode (current decision)
Decision (2026-12-18): Google is the only web search provider for now. The other rows above stay as reference. Because the provider sits behind one adapter, this is a setting and not a rewrite.

What this means today: Google has no self-serve full-web search API for new users.

| Route | Who can use it | What it covers | Cost and limits | Status |
|---|---|---|---|---|
| Custom Search JSON API | Existing customers only (API key and engine ID) | Whole web only on existing engines that still have "Search the entire web" on | 100 free queries a day, then $5 per 1,000, up to 10,000 a day | Stops 2027-01-01 |
| Web Search Service API | Partners with an agreement (Cloud project, API key, client ID) | Full web, JSON over REST or gRPC | Not published | Apply through Google's interest form. Google's docs do not say how to become a partner, what it costs or what the limits are |
| Vertex AI Search | Anyone with a Google Cloud account | Up to 50 domains that you choose | Not checked | Google's named alternative for site search |
| Gemini API "Grounding with Google Search" | Anyone | Gemini writes an answer from Google Search and adds links | $14 per 1,000 searches (reported by a third party) | Uses an LLM to write the answer, so it breaks the no-LLM answer rule. Not recommended |

What to do:
- If you already have a Custom Search key and engine ID, use them for development now. They stop on 2027-01-01, so they cannot be the production plan.
- If you do not, you cannot create one. Start with Vertex AI Search over a list of sites you trust (for example Wikipedia, government sites and news sites), and apply for the Web Search Service API in parallel.
- Full-web Google search in production depends on Google approving you as a partner. Until then, "search Google" means "search the chosen sites". The answer should say which sources were searched.

### Google adapter (one contract, three backends)
```mermaid
flowchart TD
    S["<b>web.search step</b><br/>query built from topic words only"] --> P{"Policy gate<br/>egress, budget, privacy"}
    P -->|denied| X["<b>Tell the user why</b><br/>search is off or budget used up"]
    P -->|allowed| K{"Cache hit?"}
    K -->|yes| R["<b>Results</b><br/>title, url, snippet, source"]
    K -->|no| B{"Google adapter<br/>which backend is enabled?"}
    B -->|"existing key, until 2027-01-01"| C["<b>Custom Search JSON API</b>"]
    B -->|"partner agreement approved"| W["<b>Web Search Service API</b><br/>full web"]
    B -->|"chosen sites only"| V["<b>Vertex AI Search</b><br/>up to 50 domains"]
    B -->|"none enabled"| F["<b>Search unavailable</b><br/>show internal results, log a gap"]
    C --> E{"Call worked?"}
    W --> E
    V --> E
    E -->|"no: quota, ended, error"| F
    E -->|yes| N["<b>Normalise</b><br/>one result shape, then cache"]
    N --> R
    R --> OUT["<b>Extract and answer</b><br/>with sources"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class S,R,N,OUT,C,W,V data
    class P,K,B,E rule
    class X,F human
```

```text
search(query, n=10, region=None, language=None, freshness=None, safe=True, page=None, user_ip=None) -> SearchResponse

SearchResponse = {
  provider: "google", backend: "cse" | "wss" | "vertex",
  results: [{title, url, snippet, display_url}],
  total_estimate, next_page, corrected_query,
  retrieved_at, cached
}
Errors: NotConfigured, QuotaExceeded, BackendEnded (permanent, no retry), Transient (timeouts and 5xx, retry with backoff)
```

Request mapping (taken from Google's reference pages):

| Contract field | Custom Search (`customsearch.googleapis.com/customsearch/v1`) | Web Search Service (`websearchservice.googleapis.com/v1:search`) |
|---|---|---|
| Credentials | `key` and `cx` query parameters | `X-Goog-Api-Key` header and `clientContext.clientId` |
| query | `q` | `searchQuery.query` |
| n | `num` (1 to 10) | `pageSize` (1 to 20, default 10) |
| page | `start` (start + num must not exceed 100) | `pageToken`, returned as `nextPageToken` |
| language | `lr` (for example `lang_hi`) | `searchQuery.languageCode`, `restrictLanguageCode` |
| region | `gl` (boosts results), `cr` | `userContext.regionCode`, `searchQuery.restrictRegionCode` |
| freshness | `dateRestrict` (for example `d7`) | `searchQuery.days`, `weeks`, `months` or `years` (set only one) |
| safe | `safe` | `searchQuery.safeSearch` (`ON` or `OFF`) |
| user_ip | not sent | `userContext.ipAddress` (required) |

Response mapping:

| Contract field | Custom Search | Web Search Service |
|---|---|---|
| results | `items[]` with `title`, `link`, `snippet` | `searchResults[]` with `title`, `snippet`, `displayUrl` |
| total_estimate | `searchInformation.totalResults` | `searchInfo.totalResults` |
| corrected_query | `spelling.correctedQuery` | `searchInfo.correctedQuery` |

The Web Search Service reference I read lists `displayUrl` but no separate link field. Check the partner documentation before relying on it for clickable links.

Vertex AI Search is not mapped yet. Its request and response shape has not been checked.

### Keys, budget and failure (Google)
- Keep the API key in the secret store. Custom Search sends the key in the URL, so redact `key=` from logs and the event stream. Restrict the key in Google Cloud to this API and to your server addresses.
- Budget: count queries per user per day and for the whole system per day in the state store. Default to the free allowance (100 a day on Custom Search) and turn on billing only on purpose.
- A quota error is not retried. The step fails with `QuotaExceeded` and the user is told the daily search limit was reached.
- Circuit breaker: after 3 hard failures in a row, switch that backend off for 10 minutes and alert the operator. Switch the `cse` backend off in the config on 2027-01-01. The breaker covers it if that is forgotten.
- When no backend works, the answer is "search is unavailable right now" with any internal results, never "unknown". The question is logged as a gap.
- Caching: off by default for Google results. The Web Search Service pages I read state no display, caching or storage rules, and I did not read the Custom Search terms. Read both, then decide. Until then, keep only title, link and snippet in the run log.
- Privacy: the Web Search Service requires the end user's IP address with every request. Decide whether sending it is acceptable before you apply.
- Tests: contract tests with recorded responses for each backend (no network), and tests of the two mappings above.

### Decisions needed for Google-only mode
1. Do you already have a Custom Search API key and engine ID, created before January 2026?
2. If not, which sites (50 at most) should Vertex AI Search cover?
3. Will you apply for the Web Search Service API? It needs a Google Cloud project and Google's approval.
4. Is it acceptable to send the end user's IP address to Google?
5. What daily query budget?

### Answering without a generative model
| Result type | Shown as |
|---|---|
| Exact value from a database or structured API | The value, its source and when it was retrieved |
| Answer span extracted from passages with high confidence | The span, the passage it came from, and the link |
| Low confidence, or no span found | "I found these", then the top results (title, snippet, link) |
| Nothing found | Say so, offer to refine the question, log it as a gap |

`answer.extract` can be a small extractive question-answering model. It selects text that already exists in the passages and never writes new text. It is optional: the first version can show results only.

### Safety and privacy
- Outgoing queries leave your system. Build them only from the question's topic words. Never send private entities (contacts, message text, phone numbers, emails, addresses). Give the user a switch to turn web lookups off, and log what was sent.
- `web.fetch`: block private, loopback and link-local addresses and cloud metadata endpoints, re-check every redirect, allow only listed content types, set size and time limits, run no scripts, and respect robots.txt.
- Results are untrusted data: plain text, escaped on display, never executed and never treated as instructions.
- Policy gate: egress allowlist (only the provider hosts), per-user daily query budget and cost cap, and approval for restricted data sources.
- Show short snippets and links only. Cache with a TTL by type (minutes for weather, days for encyclopedia entries) and only where the provider's terms allow storing results.

### Learning from lookups
- Log which result the user opened or accepted. Use it for a deterministic, per-user re-ranker.
- Teach once also covers sources: "for cricket scores use this site" is stored in the overlay as a routing preference.
- Questions that keep ending as gaps are clustered into a backlog: new named queries, new knowledge sources, or new NLU labels.

### Build order
1. Question rule and routing from `out_of_scope` to lookup.
2. Google search adapter (`GoogleSearchProvider`) and `web.search`, with results shown with sources. See Google-only mode.
3. `web.fetch` and text extraction with the safety limits.
4. Data source catalog, `db.query` and `kb.search`.
5. `api.lookup` for structured facts.
6. `answer.extract` with confidence thresholds.
7. NLU retrain with the `information_request` intent, plus feedback and the gap backlog.

### Open questions
- Search provider: Google only for now. See "Decisions needed for Google-only mode".
- Which databases and tables, who owns them, and which are restricted?
- Which languages must be supported (for example Hindi and English)?
- Is a "best results with sources" answer style acceptable, or do you later want generated summaries? Generation would be a separate, optional component and a separate decision.

## Apps and backend: Flutter and Python
Requirement: one product for Windows, macOS, Linux and phones.

Decision (2026-12-18): Flutter for the apps on Windows, macOS, Linux, Android and iOS. Python for the backend. One adjustment to "Python for the backend": the engine and the policy gate run on the device, in the app. The backend proposes plans. The device checks and runs them. This is the same rule as before: the planner proposes, the engine disposes.

### Why this fits
- Flutter builds native apps for Windows, macOS and Linux as well as phones, so there is one UI codebase.
- The NLU, the learning loop, training and the lookup tools are Python already. The model needs no port and no export for the first release. PyTorch stays on the server.
- API keys (Google, databases) stay on the server. A key shipped inside an app can be extracted.
- The user's overlay (what they taught) lives on the server, so the desktop and the phone share it.
- The reference engine is about 330 lines of standard-library Python, so a Dart version is a small port.

### Architecture
```mermaid
flowchart TD
    USER["<b>User</b><br/>types or speaks a command"] --> APP["<b>Flutter app</b><br/>Windows, macOS, Linux, Android, iOS"]
    APP -->|"command text"| NLU["<b>Python backend: understand</b><br/>thin NLU, user overlay, plan compiler"]
    NLU -->|"plan JSON"| ENG{"<b>Engine on the device</b><br/>validate, policy gate, approvals"}
    ENG -->|"device steps"| DEV["<b>Platform tools</b><br/>apps, files, alarms, calls"]
    ENG -->|"lookup steps"| LOOK["<b>Python backend: lookup tools</b><br/>Google adapter, databases, budgets"]
    DEV --> OUT["<b>Result to the user</b><br/>with approval prompts and sources"]
    LOOK --> OUT
    OUT --> LOG["<b>Feedback and episodes</b><br/>sent to the backend"]
    LOG --> TRAIN["<b>Python backend: learn</b><br/>labels, retraining, release gate"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class APP,DEV,LOOK,OUT,LOG data
    class NLU,TRAIN model
    class ENG rule
    class USER human
```

This graph shows a device that takes a command and runs it itself. For a command that runs on another device, see "Remote devices".

### What runs where
| Piece | Runs on | Why |
|---|---|---|
| UI, voice or text input, approval prompts | Flutter app | What the user sees and decides |
| Engine, policy gate, approvals, run state | The device that runs the action, called the target (Dart) | The gate must sit where the action happens, and it must still protect the user if the backend is wrong or hacked |
| Platform tools (open an app, alarm, call, files) | Device, through platform plugins | A server cannot reach into the phone or the PC |
| NLU, user overlay, plan compiler | Python backend | The model and the per-user learning are in one place and can be updated without a new app release |
| Lookup tools and their keys (Google adapter, databases, answer extraction) | Python backend | Keys never ship in the app. Budgets, caching and allowlists are central |
| Episode log, labelling, retraining, release gate | Python backend | See "Learning loop" |

### Trust rules between the app and the backend
- The backend never approves anything. Approvals happen in the app and are bound to the run, the step and the hash of the arguments.
- The app validates every plan it receives: schema, tools that exist on this device, effect classes from the device registry (never from the plan or the backend), and the policy gate on the resolved arguments.
- Rule updates from the backend can only tighten the device rules. Loosening needs the user, on the device.
- The backend does not trust the app either: per-user authentication, TLS, rate limits per user, and its own budgets and allowlists for lookups.

### Backend API (proposed, not built)
| Call | Purpose |
|---|---|
| `POST /v1/understand` | Send `{text, locale, controller, target_hint}`. Get `{intent, target, plan, ask_user, candidates, confidence}`. The backend knows each device's tool list from the device registry, so the compiler only plans with tools that exist on the target. A missing tool gives "understood, no tool on that device" |
| `POST /v1/tools/{name}` | Run a server-side tool (`web.search`, `db.query`, `kb.search`, `answer.extract`). Returns `{output}` |
| `POST /v1/feedback` | Outcome of a run, corrections, "this was wrong" |
| `POST /v1/teach` | Teach a phrase, a name or a routine (see "Teach once") |
| `GET /v1/overlay?since=` | The user's overlay, so the app can cache taught phrases |

Plans carry a `plan_version`. In the device registry, a server-side tool is a tool whose implementation is a call to `/v1/tools/{name}`. The device policy gate still decides whether that call may be made.

### Costs of this choice and how to handle them
| Cost | Why it matters | Mitigation |
|---|---|---|
| Understanding needs a network | No NLU on a phone without a connection | Cache taught phrases and routines on the device for exact matches. Later, run the NLU on the device (Step 6) |
| Command text goes to your server | Privacy | Your own server only, TLS, upload for learning is opt-in, do not log message contents, delete on request |
| A server to run and secure | Cost and uptime | Start with one small server. Per-user authentication and rate limits from day one. Backups |
| The engine exists twice (Python reference and Dart) | The policy gate must behave the same in both | One set of shared JSON test cases (plans, expected outcomes, expected denials) that both implementations must pass. The Python engine stays as the reference |
| Round trip for every command | Latency | Keep the plan response small, show progress, cache |
| A hacked backend could send harmful plans | Safety | The device checks and gates every plan. See the trust rules above |

### Platform notes
| Platform | How tools reach the OS | Rules to plan for |
|---|---|---|
| Windows | Flutter Windows plugin, PowerShell, COM, UI Automation | Sign the installer* |
| macOS | Swift plugin, Apple Events, Shortcuts | The user grants Automation and Accessibility permissions. Notarize for distribution*. Building needs a Mac |
| Linux | D-Bus, `xdg-open` | Several package formats (AppImage, deb, Flatpak). Wayland limits some global automation* |
| Android | Kotlin plugin: intents, notifications, contacts | Google Play says assistants and automation tools are not accessibility tools. An app that uses the Accessibility API anyway needs a prominent disclosure and consent. Prefer intents |
| iOS | Swift plugin: App Intents, Shortcuts | An app cannot drive other apps' screens*. App Intents run in the app's process, and an Apple engineer on the developer forums gives about 30 seconds as the usual limit on most Apple platforms. Long plans must be resumable, which the run-state design already allows. Building needs a Mac |

Rows marked * are general knowledge that I did not check in this session. Check them before you rely on them.

Tool availability is per platform. The device registry lists which tools exist on that platform, and the plan compiler only uses those.

### Alternatives considered
| Option | Why not first choice |
|---|---|
| Tauri 2 (web UI, Rust) | Covers all five platforms from one codebase. At the 2.0 release candidate the Tauri team said not all desktop features and plugins were available on mobile yet, and a 2026 comparison still calls its mobile story young. Best when desktop is the main target. You would also learn Rust and TypeScript |
| Kotlin Multiplatform with Compose | Android, iOS and desktop (JVM) are stable, and Compose for iOS has been stable since May 2025. A good choice for a Kotlin team. You would write the engine in Kotlin and get a JVM on the desktop |
| Python everywhere (BeeWare Briefcase) | Briefcase packages Python apps for all five platforms, and Python 3.13 lists iOS and Android as Tier 3 platforms. Tier 3 is the lowest support level in CPython's scheme. Check the widget coverage of BeeWare's UI toolkit against your screens, and the model would still need an on-device runtime |
| Electron plus a phone app | Electron is desktop only, so the phone needs a second UI codebase |
| A Rust core shared by all platforms | The strongest long-term core, with one engine for every platform. It adds a language. It stays possible later: the plan JSON, the policy rules and the shared tests do not change |

### Build path
```mermaid
flowchart TD
    P0["<b>Step 0: contract and shared tests</b><br/>NLU output, plan JSON, policy rules, test cases"] --> P1["<b>Step 1: Python backend</b><br/>NLU service, plan compiler, lookup tools, accounts and sign-in"]
    P1 --> P2["<b>Step 2: devices</b><br/>registry, join by sign-in, relay, signed jobs, headless Dart target agent on Windows"]
    P2 --> P3["<b>Step 3: Flutter on desktop</b><br/>controller screen, tray agent, file browse and transfer, Windows, macOS, Linux"]
    P3 --> P4["<b>Step 4: Android</b><br/>controller first, Kotlin plugin for phone tools"]
    P4 --> P5["<b>Step 5: iOS</b><br/>controller, needs a Mac, App Intents and Shortcuts"]
    P5 --> P6["<b>Step 6: offline and sync</b><br/>optional on-device NLU, shared overlay"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class P0,P2 rule
    class P1 model
    class P3,P4,P5 data
    class P6 human
```

Step 6 detail: ONNX Runtime has Android and iOS packages, and a model must be in ONNX format to run there. The NLU would be exported from PyTorch, quantized, and checked against the frozen evaluation sets before release. As a rough estimate, 26 million weights are about 26 MB at 8 bits. The decode and plan-building logic is Python today and would need a port, checked by the shared tests.

Sources: https://docs.flutter.dev/platform-integration/desktop , https://kotlinlang.org/docs/multiplatform/supported-platforms.html , https://blog.jetbrains.com/kotlin/2025/05/compose-multiplatform-1-8-0-released-compose-multiplatform-for-ios-is-stable-and-production-ready/ , https://v2.tauri.app/blog/tauri-2-0-0-release-candidate/ , https://dingjiu1989-hue.github.io/en/compare/mobile-frameworks-comparison , https://anaconda.com/blog/bringing-python-to-ios-and-android , https://pyfound.blogspot.com/2025/06/python-language-summit-2025-python-on-mobile.html , https://onnxruntime.ai/docs/tutorials/mobile , https://support.google.com/googleplay/android-developer/answer/10964491 , https://developer.apple.com/forums/thread/832257

### Decisions needed for the apps
1. Which matters more at launch, desktop or phone? This sets the order of Steps 3 to 5.
2. Who builds it, and which languages do they know (Python, Dart, Kotlin, Swift)? Dart is new for a Python team.
3. Is there a Mac for the macOS and iOS builds?
4. Where will the backend run, and who runs it?
5. Must the phone work without a connection at launch? If yes, Step 6 moves earlier.

## Remote devices: command from one device, run on another
Requirement: give a command on one device (for example a phone) and have it run on another (Windows, macOS). It must work from any device to any other device, with the same system on every device.

Decision (2026-12-18):
- Every device runs the same Flutter app. Each device has a role: controller (takes commands), target (runs commands) or both. Windows, macOS and Linux computers are usually both. A phone is a controller, and a target for phone-only actions.
- The plan runs on the target. The engine and the policy gate that protect a machine sit on that machine.
- The backend routes messages and keeps the device list. It cannot authorize anything. The controller signs the exact plan with a key held in secure hardware, and the user's biometric signs each step approval.
- A device joins by installing the app and signing in to the same account. The device list, jobs, runs, history and what the user taught all belong to one account and are never mixed with another account's (see "Accounts and data isolation").
- A local command is the same path with controller and target on one device, so there is one code path. This is still "the planner proposes, the engine disposes".

### From command to result
```mermaid
flowchart TD
    CMD["<b>Command</b><br/>typed or spoken on any device"] --> CTRL["<b>Controller app</b><br/>phone, Windows, macOS or Linux"]
    CTRL -->|"text, device hint"| BE["<b>Python backend: understand</b><br/>NLU, overlay, device registry, plan compiler"]
    BE -->|"plan using the target's tools"| TIER{"Controller checks the plan<br/>risk tier"}
    TIER -->|"low risk"| SIGN["<b>Controller signs the plan</b><br/>key in secure hardware"]
    TIER -->|"needs a look"| ASK["<b>Preview and biometric</b><br/>user confirms on the controller"]
    ASK --> SIGN
    SIGN -->|"signed job"| RELAY["<b>Backend relay</b><br/>queue and route, no authority"]
    RELAY -->|"target's outbound connection"| TGT{"<b>Target agent checks</b><br/>signature, expiry, allowed controller"}
    TGT -->|rejected| REJ["<b>Refused and logged</b>"]
    TGT -->|accepted| ENG{"<b>Engine and policy gate</b><br/>on the target, step approvals if needed"}
    ENG --> TOOLS["<b>Target tools</b><br/>run as the signed-in user"]
    TOOLS --> RES["<b>Progress and result</b><br/>back through the relay"]
    RES --> SHOW["<b>Controller shows the result</b>"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class CTRL,RELAY,TOOLS,RES,SHOW data
    class BE model
    class TIER,SIGN,TGT,ENG rule
    class CMD,ASK,REJ human
```

### One command from a phone to a Windows PC
```mermaid
sequenceDiagram
    participant P as Phone (controller)
    participant B as Backend
    participant W as Windows PC (target)
    P->>B: command text, "on my office PC"
    B-->>P: plan using the PC's tools
    Note over P: Preview if the plan is risky.<br/>User confirms with fingerprint or face.
    P->>B: signed job (plan hash, expiry, counter)
    B->>W: job over the PC's outbound connection
    Note over W: Checks signature, expiry, counter<br/>and allowed controller. Then the policy gate.
    W-->>B: step 1 done
    B-->>P: progress
    W->>B: step 2 needs approval (resolved arguments)
    B->>P: notification: approve?
    Note over P: Preview from a fixed template.<br/>Biometric signs the approval.
    P->>B: signed approval (run, step, args hash, nonce)
    B->>W: approval
    Note over W: Verifies signature and nonce.<br/>Runs step 2.
    W-->>B: result
    B-->>P: result
```

### Device registry (on the backend)
Each device has: an ID, a name and aliases ("office PC"), its platform, its roles, its public key, its tool list with effect classes (reported by the device), whether it accepts remote commands (set on the device itself), a push token (phones), and when it was last seen. The private key is created on the device and never leaves it.

### Joining the account and trust
A new device joins by installing the app and signing in to the same account. Joining and permission are two separate decisions:

- Membership (is this device part of my account?) is decided by the account sign-in and by approval from an existing device.
- Permission (may this device command that computer?) is decided on the computer that would run the command.

1. Install the app on the new device and sign in to the same account, with the password and a second factor.
2. The device creates its key pair in hardware-backed storage. Only the public key goes to the backend, which lists the device as pending.
3. Every other device of the account shows a visible notification with the new device's name, platform and time. The user approves with a biometric, which signs the new device's public key. That signature is the device certificate. "Not me" refuses the device and signs it out everywhere.
4. If no other device can be reached (the first device of an account, or every device lost), a second factor or a recovery code approves it instead. After a recovery, every computer must be allowed again, on the computer itself.
5. "Allow remote commands" is switched on at the target, per controller. It is off by default for every new device, and it cannot be switched on remotely.
6. A target accepts a controller only when the controller's certificate was signed by a device of the same account that the target already trusts, and the switch in step 5 is on. The backend holds no device key, so it cannot add a controller.
7. Removing a device from any trusted device is pushed to every target. A target also checks the revocation list every time it connects.

See "Accounts and data isolation" for the join graph and the screens.

Keys: on phones, use the iOS Keychain with Secure Enclave and biometric access control, and the Android Keystore with user authentication required. Both keep the private key inside the system, and keys are not exported. Hardware backing depends on the phone supporting it (Secure Enclave on iPhones, TEE or StrongBox on Android). On computers, use the OS key store (Windows TPM-backed keys, macOS Keychain, Linux secret service)*.

### Choosing the target
```mermaid
flowchart TD
    START["<b>Command</b>"] --> NEED{"Does the action need a device?<br/>open an app, a file, an alarm"}
    NEED -->|"no: question or lookup"| BACK["<b>Run on the backend</b><br/>answer shows on this device"]
    NEED -->|yes| NAMED{"Device named in the command?<br/>name or alias"}
    NAMED -->|yes| ONE{"Exactly one match?"}
    ONE -->|yes| TARGET["<b>Target chosen</b>"]
    ONE -->|no| CHOOSE["<b>Ask which one</b><br/>buttons with device names"]
    NAMED -->|no| DEF{"Taught default<br/>for this action?"}
    DEF -->|yes| TARGET
    DEF -->|no| HERE{"Can this device<br/>do it?"}
    HERE -->|yes| TARGET
    HERE -->|no| ONLINE{"Exactly one online<br/>device can?"}
    ONLINE -->|yes| TARGET
    ONLINE -->|no| CHOOSE
    TARGET --> READY{"Target online and<br/>remote control allowed?"}
    READY -->|yes| GO["<b>Build the plan</b><br/>with that device's tools"]
    READY -->|no| OFF["<b>Tell the user</b><br/>offline or not allowed. Queue for a short time, or cancel"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class START,BACK,TARGET,GO data
    class NEED,NAMED,ONE,DEF,HERE,ONLINE,READY rule
    class CHOOSE,OFF human
```

- The NLU needs a `device` entity (a retrain). Until then, a deterministic matcher over the names and aliases in the registry runs before the NLU. It takes the longest match and understands "on", "in" and "my".
- Only devices of the signed-in account are candidates. Another account's device never matches a name, even if the name is the same.
- A taught default is a Teach once preference: "use my Mac for design apps". The engine tuner can also learn per-user defaults from the user's choices.
- Device names appear in every approval preview, so a wrong device is visible before anything destructive runs.

### The signed job
```json
{
  "job_id": "j_7f3a",
  "controller": "dev_phone_1",
  "target": "dev_win_office",
  "issued_at": "2026-12-18T10:41:00Z",
  "expires_at": "2026-12-18T10:46:00Z",
  "counter": 1042,
  "plan_hash": "sha256:<hash of the plan>",
  "plan": {
    "plan_version": "1",
    "goal": "Open the sales report",
    "steps": [
      {"id": "s1", "tool": "app.open", "args": {"name": "Excel", "file": "Documents/sales.xlsx"}}
    ]
  },
  "signature": "<signature by the controller key over all fields above>"
}
```
The target accepts a job only if all of these hold:
1. The signature is valid for a controller key that was confirmed on this target and has not been revoked.
2. `expires_at` has not passed and `counter` is higher than the last one accepted from that controller.
3. Remote commands are allowed on this target for that controller.
4. `plan_hash` matches the plan.
5. The plan validates against this target's own registry, and every step passes the policy gate on its resolved arguments. Effect classes come from the target's registry, never from the plan, the controller or the backend.

Any failure means the job is refused, logged, and the controller is told.

The controller uses the target's tool list from the registry to pick a risk tier. Low risk (reads, and writes inside allowed folders) is signed without a prompt. A plan that contains destructive or external steps shows a summary first and needs the biometric. This only decides what the controller asks the user. The target's own registry and gate are what protect the target.

### Step approvals
- When the target's gate returns `require_approval`, the target sends the request through the relay: run, step, resolved arguments, and a preview made from a fixed template (never written by a model).
- The controller shows it as a visible notification, and in the app when it is open. The biometric signs it. The signature covers the run, the step, the hash of the arguments, the target and an expiry, and it carries a single-use nonce.
- Silent pushes are best-effort, and iOS may delay or drop them. Approval requests therefore use visible notifications, and the app also fetches pending approvals whenever it opens.
- If nobody approves before the step timeout, the step is skipped. It is never approved automatically.
- The user can also approve at the target itself.

### Transport and the agent
- Each device keeps an outbound, authenticated connection to the backend while it runs. No inbound port is opened on any computer.
- If the target is offline, the job waits in the queue until it expires. The default is 5 minutes, and the user can choose longer. When the target reconnects it checks the job again, and expired jobs are dropped. The controller shows "Office PC is offline, last seen ...".
- The agent runs in the signed-in user's session, as that user:
  - Windows: start the app at logon. Do not use a Windows service for it. Services cannot interact with the user's desktop, and a process that a service starts runs in Session 0, so its UI never appears in the user's session. If a service is ever needed, Microsoft's pattern is a helper app in the user's session that talks to the service over IPC.
  - macOS: a LaunchAgent or a login item. LaunchDaemons have no access to the window server and cannot launch GUI apps. LaunchAgents run in the user's GUI session, so the user must be logged in.
  - Linux: a systemd user service*.
- The app stays in the tray when its window is closed. Quit means offline.
- If the computer is locked or logged out, only tools that need no screen run (file operations in allowed folders, HTTP). The rest wait for the user to return.
- Nothing runs as administrator or root. There is no way around UAC or sudo.

### Safety rules on a target
- Remote commands are off by default and are allowed per controller.
- Remote runs are stricter than local runs: allowed folders only, an allowlist of tools, and no destructive tool without a signed step approval.
- Every remote run shows a notification and a tray indicator (who sent it and what it does), with a Stop button. The person at the machine can pause all remote control at any time.
- Results sent back to the controller are size-capped and limited to allowed paths. Reading sensitive files needs a signed step approval. This stops "read this file and send it back" being used to pull data out.
- Replay protection: job expiry, a counter per controller, and single-use nonces on approvals.
- An append-only local audit log (controller, plan hash, approvals, outcome), synced to the backend.
- Rate limits on jobs and on approval requests per controller.
- Files: seeing file names, taking files from allowed folders and receiving files are three separate switches on the device, off by default, per controller. Received files go to one folder, never overwrite, and are never opened or run automatically (see "Remote files: browse and transfer").

### Threats and defenses
| Threat | Defense |
|---|---|
| Lost or stolen phone | The signing key needs a biometric. Revoke the phone from another device. Jobs expire in minutes |
| Hacked backend | It can route but not authorize. It has no device key. It cannot add a controller, because a controller needs a certificate from a trusted device and the switch on the target. The target's policy gate still applies, and risky steps need a signed approval |
| Backend reading commands | It sees command text and plans, because it needs them to understand. Results of device steps should be encrypted to the controller's key so the backend relays ciphertext. This is a later hardening step |
| Replayed old job | Expiry, counter, nonces |
| Command sent to the wrong device | Name matching, a question when unsure, device names in every preview |
| Stolen account password | A new device needs a second factor and approval from an existing device, and controlling a target needs the switch on the target |
| Malware on the controller | It can only send what the target's policy allows. Risky steps still need a biometric, and the user can see remote runs on the target |
| Someone at the target PC | They see every remote run and can stop it |
| Approval spam | Rate limits, grouping, short expiry |
| Phone asleep when approval is needed | A visible push, and the step waits until its timeout, then is skipped |

### Learning, lookup and multi-device plans
- Episodes record the controller, the target and the platform. A new failure type, "wrong device", comes from corrections such as "no, on the Mac". It feeds Teach once (an alias or a default) and the engine tuner (per-user defaults). It never changes policy.
- "Understood, but no tool on that device" goes into the backlog per platform.
- Lookup tools run on the backend, so they work from any controller, and the answer shows on the controller. "Open it on the Mac" is then an ordinary job.
- A plan that spans devices ("download on the PC, open on the Mac") is split into one job per device in the first version. Each job is signed, gated and approved on its own. "Run on all my computers" is one job per device. Passing files between devices is its own tool class with its own approval (see "Remote files: browse and transfer").

### Backend calls for devices (proposed, not built)
| Call | Purpose |
|---|---|
| `GET /v1/devices` | List this account's devices, their roles, tool lists and online status |
| `POST /v1/auth/sign-in` | Password and second factor. Returns a session token tied to one account |
| `POST /v1/devices/register` | A signed-in new device sends its public key and is listed as pending |
| `POST /v1/devices/{id}/approve` | An existing device approves or refuses, signing the new device's public key |
| `DELETE /v1/devices/{id}` | Remove a device. The change is pushed to every target |
| `POST /v1/jobs` | Submit a signed job for a target |
| `GET /v1/jobs/{id}/events?after=` | Progress and results, so a controller can reconnect and catch up |
| `POST /v1/jobs/{id}/approvals` | A signed step approval |
| `POST /v1/jobs/{id}/cancel` | A signed cancel, from any trusted controller or from the target |
| `WS /v1/connect` | The live outbound connection from each device |

Rows marked * are general knowledge that I did not check in this session.

Sources: https://msdn.microsoft.com/en-us/library/ms683502 , https://learn.microsoft.com/en-us/answers/questions/1359252/windows-service-works-with-other-user-than-the-adm , https://developer.apple.com/library/content/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/DesigningDaemons.html , https://eclecticlight.co/2018/05/22/running-at-startup-when-to-use-a-login-item-or-a-launchagent-launchdaemon , https://documentation.onesignal.com/docs/en/data-notifications.md , https://help.pushwoosh.com/hc/en-us/articles/26713265335581-Understanding-Silent-Push-Notification-Behavior-and-Limits-on-iOS , https://docs.talsec.app/appsec-articles/articles/ios-keychain-vs.-android-keystore , https://github.com/OWASP/owasp-mastg/blob/v1.5.0/Document/0x05f-Testing-Local-Authentication.md

### Decisions needed for remote devices
1. Which targets at launch: Windows only, or also macOS and Linux?
2. How long may a command wait for an offline computer? The default here is 5 minutes.
3. Which actions may run remotely without a prompt? The default here is reads and writes inside allowed folders.
4. Is it acceptable that command text passes through your backend? Hiding it from the backend would need the NLU on the device.
5. Should phones be targets as well (for example "ring my phone")? iOS limits background work, so a phone target needs the app awake or a visible notification*.
6. Is "run on all my computers" needed at launch?

## Accounts and data isolation
Two rules (2026-12-18):

1. A user adds a new device by installing the app and signing in to the same account.
2. One user's data is never mixed with another user's data, or with everyone's data. Each user's data stays under that user's own account.

The UI design has the matching screens: on the phone "Add a device", "Sign in" and "Approve the new device" (and "Account" for what is stored), and on a computer "Approve this computer" and "Who can command it".

### Joining a new device
```mermaid
flowchart TD
    INST["<b>Install the app</b><br/>on the new device"] --> SIGN["<b>Sign in to the same account</b><br/>password and second factor"]
    SIGN --> KEY["<b>Device makes its own key</b><br/>in secure hardware, never leaves"]
    KEY --> PEND["<b>Backend lists it as pending</b><br/>public key only"]
    PEND --> OTH{"Another device of this<br/>account is reachable?"}
    OTH -->|yes| ASK["<b>Approve on that device</b><br/>name, platform and time shown, biometric signs"]
    OTH -->|"no: first device or all lost"| REC["<b>Second factor or recovery code</b><br/>every computer must be allowed again"]
    ASK -->|"Not me"| DENY["<b>Refused</b><br/>sign out everywhere"]
    ASK -->|approved| CERT["<b>Device joins the account</b><br/>certificate signed by a trusted device"]
    REC --> CERT
    CERT --> LIST["<b>Member of the account</b><br/>sees the device list, can send commands"]
    LIST --> ALLOW{"<b>Each computer decides</b><br/>switch on at that computer, off by default"}
    ALLOW -->|on| CAN["<b>May command that computer</b>"]
    ALLOW -->|off| CANT["<b>Cannot command that computer</b>"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class INST,SIGN,KEY,PEND,LIST,CERT data
    class OTH,ALLOW rule
    class ASK,REC,DENY,CAN,CANT human
```

- Signing in proves the account. The existing-device approval stops a stolen password from adding a device by itself.
- Joining does not give any control. Every computer keeps its own switch for each controller, and it starts off.
- The device key is made on the device and never leaves it. See "Remote devices" for the signed jobs that use it.

### What belongs to an account
| Data | Where it lives | Who can read it |
|---|---|---|
| Device list, device public keys, certificates | Backend rows with the account id | That account's devices |
| Jobs, runs, step events, approvals, audit log | The target device (a store per account) and backend rows with the account id | That account |
| Command history and feedback (episodes) | Backend rows with the account id | That account. Shared training uses a copy only if the account opted in, and de-identified |
| Personal overlay (aliases, defaults, taught phrases) | Backend rows with the account id | That account. Loaded per request and never merged into the base model |
| Lookup budgets, history and cached results | Counters and cache keys that include the account id | That account |
| Rules the user set on a computer | That computer, per account | That account |
| Shared base model | Model files on the backend | Read-only for requests. Changed only by the release gate |

### How the separation is enforced
```mermaid
flowchart TD
    REQ["<b>Request from a device</b><br/>with a session token"] --> AUTH{"<b>Backend checks the token</b><br/>account id comes from the token only"}
    AUTH -->|invalid| NO["<b>Refused</b>"]
    AUTH -->|valid| SCOPE["<b>Account scope</b><br/>every step below uses this account id"]
    SCOPE --> DB["<b>Database</b><br/>row-level security: only this account's rows"]
    SCOPE --> RELAY["<b>Relay</b><br/>only this account's devices"]
    SCOPE --> OVER["<b>Personal overlay</b><br/>what this user taught"]
    OVER --> ANS["<b>NLU answer</b><br/>base model plus this account's overlay"]
    OPT["<b>Opted-in, de-identified examples</b><br/>off by default, per account"] --> TRAIN["<b>Retraining and release gate</b>"]
    TRAIN --> BASE["<b>Shared base model</b><br/>read-only for requests"]
    BASE --> ANS
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class REQ,DB,RELAY,SCOPE data
    class OVER,ANS,BASE,TRAIN model
    class AUTH rule
    class NO,OPT human
```

- The account id comes from the verified session token and nowhere else. It is never read from the request body, the URL or a field the device reports.
- Every table with user data has a required `account_id`. Keys and foreign keys include it, so a row cannot point at a row of another account.
- Postgres row-level security is a second layer. A policy compares `account_id` with a setting made for each request. The app connects as a role that does not own the tables and cannot bypass the policy, and it sets the account id inside each transaction*. A bug in query code then returns no rows instead of another user's rows.
- IDs are not secrets. Every read checks the account, so guessing another account's job or device ID returns "not found".
- The relay delivers a job only between devices of the same account. The target also checks the certificate chain, so a routing bug alone cannot make another account's device command it.
- A request never changes the base model. The overlay is loaded by account id and applied in memory for that request.
- Per-account retraining reads only that account's rows. The shared base model learns only from examples whose account opted in, de-identified, and confirmed by a reviewer or by agreement across users (see "Learning loop"). The opt-in is off by default and can be turned off. Examples already used in a released model cannot be taken out of that model, so the opt-in text must say so. The next release leaves them out.
- Caches, queues and rate limits are keyed by account id. The Google lookup cache is already off by default.
- Logs and metrics carry an opaque account id and no command text. Support staff cannot see a user's data unless the user allows it for one case, and that access is logged.
- On a device, run state and audit logs sit in a folder per account inside the OS user's profile. Signing out removes the session and clears that account's local cache. The agent serves one account per OS user. Another OS user on the same computer has their own app, sign-in and data.
- "Delete my data" removes the account's rows, overlay and device certificates. Every target drops that account's keys, jobs and logs. Backups expire on their normal schedule.

### Cross-account tests
Create accounts A and B, each with devices, runs, an overlay and history. Then check:
- A's token cannot list, read, cancel, approve or route anything of B's, by ID or by name, and the answer is "not found".
- A job signed by A's device and addressed to B's device is rejected by the relay and again by the target.
- B's target ignores a controller with a certificate from A's account, even if the backend lists it.
- A's taught phrase and default device change nothing in B's answers. A's request never changes the base model.
- A name that exists in both accounts ("office PC") resolves only inside the caller's account.
- A query run with no account set, or with a role that tries to bypass the policy, returns no rows.
- The training-set builder includes only opted-in, de-identified examples, and nothing after an opt-out.
- "Delete my data" leaves no row, key or local file for that account.
- Shared logs and metrics contain no command text.

### Decisions needed for accounts
1. Which sign-in methods: email and password with an authenticator app code, passkeys, or a sign-in through another provider?
2. How does a user recover the account when every device is lost? The default here: a recovery code made at sign-up, and every computer must be allowed again on the computer.
3. Is the shared-model opt-in off by default? (Assumed: yes.)
4. Is one person per account enough, or must a family or a team share computers? (Assumed: one person per account. Sharing a computer between accounts would be an explicit later feature.)
5. Does support ever need to see a user's data? (Assumed: no, unless the user allows it for one case.)

## Remote files: browse and transfer
Requirement (2026-12-18): from any device, see which files are on another device of the same account, but only while that device is online, and move files between the account's devices using the same system.

Decisions taken here (change them if you disagree):
- Browsing is live. The controller asks the device and the device answers. The backend keeps no list of anyone's files, so an offline device simply cannot be checked.
- Files move only between devices of the same account. Nothing goes to another person's account (see "Accounts and data isolation").
- File contents are encrypted from the sending device to the receiving device. The backend relays ciphertext and cannot read it.
- Every file permission is a switch on the device itself, off by default, and set per controller, the same way "Allow remote commands" is.

### Browsing a device (live only)
```mermaid
flowchart TD
    ASK["<b>You open Files</b><br/>or say: what is in my Documents on the office PC"] --> ONLINE{"<b>Is the office PC online?</b><br/>the backend knows from its live connection"}
    ONLINE -->|no| OFF["<b>Cannot be checked</b><br/>shows last seen 3 h ago, no list<br/>(no list is stored anywhere)"]
    ONLINE -->|yes| JOB["<b>Your phone signs a read job</b><br/>fs.list: folder, page"]
    JOB --> SW{"<b>The PC checks</b><br/>signature, expiry, and its switch<br/>See file names, for this controller"}
    SW -->|off| DENY["<b>Refused</b><br/>shows: turned off on the office PC"]
    SW -->|on| GATE{"<b>Allowed folder?</b><br/>not hidden, not system, not protected"}
    GATE -->|no| HIDE["<b>Not shown, not readable</b>"]
    GATE -->|yes| LIST["<b>One page of names, sizes, dates</b><br/>capped in size"]
    LIST --> SHOW["<b>Phone shows the list live</b><br/>nothing is saved on the backend"]
    SHOW --> STALE["<b>If the PC goes offline</b><br/>the list is marked out of date<br/>and cannot be used to act"]
    classDef data fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef model fill:#EEEDFE,stroke:#534AB7,color:#3C3489
    classDef rule fill:#E1F5EE,stroke:#0F6E56,color:#085041
    classDef human fill:#FAEEDA,stroke:#854F0B,color:#633806
    class ASK,JOB,LIST,SHOW data
    class ONLINE,SW,GATE rule
    class OFF,DENY,HIDE,STALE human
```

- The online or offline status comes from the device's live connection to the backend. It is not a guess from the last time it was seen.
- If the device goes offline while a list is open, the list is marked out of date. A transfer or delete cannot start from an out-of-date list.
- Listing is a read, but it can leak a lot (names show habits and clients), so it has its own switch, separate from "Allow remote commands".

### Tools
These are device tools like the others. Their effect classes come from the device registry, never from the plan or the backend.

| Tool | What it does | Effect class | Limits |
|---|---|---|---|
| `fs.list` | One page of names, sizes and dates in one folder | read | Allowed folders only, hidden and system entries left out, one page at a time |
| `fs.stat` | Size, type and date of one item | read | Allowed folders only |
| `fs.search` | Find files by name or date inside allowed folders | read | Names and dates only, no file contents, capped number of results, capped time |
| `fs.send` | Copy named files from the source device to the destination device | transfer | Needs a signed job and a transfer preview; see below |
| `fs.fetch` | The same as `fs.send`, where the destination is the controller itself | transfer | The same rules |

`transfer` is a new effect class. It is never "low risk": the preview is always shown and the biometric always signs it, and it is never auto-approved, not even when a person has set "always allow" for other tools.

### Moving files between devices
```mermaid
sequenceDiagram
    participant C as Controller (phone)
    participant B as Backend (relay)
    participant S as Source device
    participant D as Destination device
    Note over C: Pick files and a destination.<br/>Preview from a fixed template:<br/>names, sizes, from and to.<br/>Fingerprint or face signs the job.
    C->>B: signed transfer job (source, destination, file list hash, expiry, counter)
    B->>S: job
    B->>D: job
    Note over S,D: Each device checks the signature, expiry, counter,<br/>device certificates and its own switch<br/>(take files from allowed folders / receive files).
    S-->>D: one-time key agreed from the two device keys<br/>(the backend cannot read it)
    S->>B: encrypted chunk 1 of n, with its hash
    B->>D: encrypted chunk 1
    Note over D: Decrypts, checks the chunk hash,<br/>writes to a temporary name in Received files.
    D-->>B: chunk 1 received
    B-->>S: continue
    Note over S,D: Chunks repeat. If the link drops, the transfer<br/>resumes from the next chunk number.
    Note over D: Whole-file SHA-256 matches.<br/>Renames into Received files, never overwrites,<br/>never opens or runs the file.
    D-->>B: done (names and sizes only)
    B-->>C: done
```

Rules on the sending device:
- Files are taken only from allowed folders, and only if the "Take files from allowed folders" switch is on for this controller.
- The file list in the job is fixed at signing time. The sender sends exactly those files and nothing else, and checks each path again when it opens it.
- Symbolic links and Windows junctions are not followed out of an allowed folder. A path is resolved first, then checked.
- Protected folders are never readable remotely, even when a user adds them by mistake: system folders, key and password stores, browser profiles and `.ssh`* (the starting list is in the decisions below).

Rules on the receiving device:
- Files are written only into one dedicated "Received files" folder, only if the "Receive files" switch is on for this controller or device.
- A file never overwrites another one. A name that already exists gets a numbered name instead.
- The destination sanitizes every name it receives: no path parts, no `..`, no reserved Windows names, no control or direction-changing characters, a length limit. The name is data, never a path.
- Nothing is opened, run, mounted or unpacked automatically. A file type that can run (for example `.exe`, `.msi`, `.bat`, `.ps1`, `.sh`, `.app`, `.dmg`, `.lnk`)* is saved with a warning, and opening it needs an extra approval on the receiving device.
- A file is written to a temporary name and renamed only after the whole-file SHA-256 matches. A failed or cancelled transfer leaves nothing behind.

How the bytes travel:
- The two devices agree a one-time key from their device keys (an authenticated key exchange, then an authenticated cipher such as AES-GCM or ChaCha20-Poly1305)*. The backend has neither device's private key.
- The file goes in chunks (starting size 256 KiB). Each chunk carries its own hash and number. If the link drops, the transfer resumes from the next chunk number.
- A transfer follows the job's expiry. If a device goes offline, the transfer waits up to 10 minutes and then stops. Storing an encrypted file on the backend until the destination returns is not in the first version (a decision below).
- Only names, sizes and the outcome are logged, on both devices. File names and contents are never stored on the backend.

### Limits (proposed starting values, not researched)
| Limit | Starting value |
|---|---|
| Largest single file | 1 GiB |
| Files in one transfer | 100 |
| Bytes per account per day | 10 GiB |
| Entries in one `fs.list` page | 200 |
| Results of one `fs.search` | 500 |
| Open transfers per device | 3 |
| Free space kept on the receiving device | the transfer refuses if it would leave less than 1 GiB |

### Threats and defenses
| Threat | Defense |
|---|---|
| A stolen phone session tries to pull files | A transfer needs the biometric signature of the controller's hardware key. The session token alone is not enough. |
| A compromised backend reads or swaps files | Ciphertext only, with a per-chunk hash and a whole-file hash checked on the receiving device. The device certificates tell each device who the other is. |
| A malicious file name (`../`, reserved names, look-alike Unicode) | The receiving device sanitizes names and writes only inside "Received files". |
| An attacker sends a program and waits for it to be opened | No automatic opening. Programs need an extra approval on the receiving device, and they are never run by the system. |
| Symlink or junction trick to leave an allowed folder | Resolve, then check; do not follow links out of allowed folders. |
| Filling a disk | Size and daily limits, and a free-space check before writing. |
| Listing used to spy on a person | A separate "See file names" switch on the device, per controller. Remote listing is also shown in the tray. |
| Sending to the wrong device with a similar name | The preview shows the device name and platform, and the destination must also have its own "Receive files" switch on. |
| Replay of an old transfer | Job expiry, a counter per controller, and a transfer id that is accepted once. |
| A phone is asked for files it cannot see | On iOS and Android the app sees only the files the user picks, or its own folder*. The phone's file tools say so instead of failing quietly. |

### What the NLU needs
- New actions: `browse_files`, `find_file`, `send_file`. New entities: `file`, `folder`, `device`, `to_device`. "Send the sales report from my PC to my MacBook" fills `file`, `device` and `to_device`.
- The NLU model must be retrained for these. Until then a small deterministic rule (verbs such as "send", "copy", "show files" and a known device name) turns the command into a plan for review. A plan from a rule is always previewed.
- Teach once works as before: a taught name like "my invoices" maps to a folder name that is looked up on the device. The overlay holds the alias, and the folder path stays on the device. File names are never used as training examples.

### Backend calls for files (proposed, not built)
| Call | Purpose |
|---|---|
| `POST /v1/jobs` | Browsing is an ordinary signed job for `fs.list`, `fs.stat` or `fs.search`. No new endpoint |
| `POST /v1/transfers` | Submit a signed transfer job (source, destination, file list hash, expiry, counter) |
| `GET /v1/transfers/{id}/events?after=` | Progress, so the controller can reconnect and catch up |
| `POST /v1/transfers/{id}/cancel` | A signed cancel, from the controller or from either device |
| `WS /v1/connect` | The same live connection carries the encrypted chunk frames between two devices of one account |

### Tests
- Two accounts: account A can never list, send to, or receive from a device of account B, on any call.
- Browse an offline device: no list, no cached list, a clear message.
- Switch off "See file names" on the device: the controller's list call is refused.
- A path that goes out of an allowed folder through `..`, a link or a junction: refused.
- A file name with `../x`, `CON`, or a right-to-left override: it ends up inside "Received files" under a safe name.
- A name that already exists: the new file gets a different name and the old one is unchanged.
- Flip one byte of a chunk, or of the whole file: the receiver rejects it and leaves nothing behind.
- Drop the connection mid-file: the transfer resumes from the right chunk, and the final hash matches.
- Destination offline for more than 10 minutes: the transfer stops and the sender is told.
- A tampered job (changed destination or file list): the signature check fails on both devices.
- An `.exe` arrives: it is saved with a warning and never opens by itself.
- Unattended run: a transfer is never auto-approved.

Items marked * in this section are general knowledge that I did not check in this session.

### Decisions needed for remote files
1. The size and daily limits above.
2. A destination that is offline: wait 10 minutes and stop (this version), or keep the encrypted file on the backend until it returns, for a fixed time such as 24 hours? The second option is more useful and means ciphertext sits on the server for a while.
3. For large files, should the devices connect directly (peer to peer, with the backend only helping them find each other) in a later version?
4. The starting list of protected folders: system folders, password and key stores, browser profiles, `.ssh`, cloud-sync credential folders. What would you add?
5. Programs and scripts: save them with an extra approval (this version), or refuse them completely?
6. Should a phone be allowed to be a source for files outside the ones the user picks? iOS and Android limit this*.

## Failure handling
- Transient (network, 5xx, timeout): retry with exponential backoff and jitter.
- Permanent (4xx, bad input, auth): fail fast, no retry.
- Validation failure: reject the plan and ask the planner to repair it.
- Side effects: never retry writes blindly. Use idempotency keys, or retry only steps marked idempotent.
- Partial failure: saga-style compensation steps for writes that must be undone.
- Replan: send the failure plus completed outputs to the planner, validate the patch plan, cap the number of replans.

## Safety checklist
- Per-user or per-tenant tool allowlist; least-privilege credentials injected by the engine, never present in the plan or the LLM context.
- Shell and code tools run in a sandbox: container, no network by default, CPU, memory and time limits.
- Approval gate for destructive actions, with a preview of the resolved arguments.
- Budgets and a kill switch (cancel run).
- Redact secrets in logs; keep an immutable audit trail.
- Prompt-injection tests: tool output containing "ignore previous instructions" must have no effect on the plan.
- Remote devices: a controller key signs each plan, a target trusts only controllers confirmed on the target, and the backend can route but cannot authorize (see "Remote devices").
- Nothing runs elevated: no administrator or root, remote or local.
- Accounts: one account per person. The account id comes from the verified session token only. Every row of user data carries it, and a test with two accounts must fail every cross-account read (see "Accounts and data isolation").
- A new device joins only after an existing device (or a second factor, if none is reachable) approves it. Computers are allowed per controller, on the computer.
- Files between devices: live listing only (no file index on the backend), end-to-end encrypted transfers, a signed and previewed job every time, one "Received files" folder, no overwrite, and nothing opened or run automatically.

## Build phases
1. MVP: plan schema, tool registry, validator, sequential runner, structured logs.
2. Dataflow and DAG: references, parallelism, retries, timeouts, persistence and resume. The reference code covers phases 1 and 2.
3. Control: policy and approvals, sandbox, budgets, cancel, planner repair loop, replanning.
4. Scale: queue and workers, Postgres state, multi-tenant, metrics and tracing (OpenTelemetry), SSE or WebSocket event streaming.
5. Learning: episode logging, personal overlay, engine tuner, gated retraining (see "Learning loop").
6. Apps: Python backend (with accounts and per-account data from the first release), then the Flutter apps with the engine on the device, then remote devices, then remote files (see "Apps and backend", "Remote devices" and "Remote files: browse and transfer", Steps 0 to 6).

## Build vs buy
Own the plan interpreter (validation, policy, tool registry), since that is where the product logic lives. Consider a durable-execution backend (Temporal or similar) or a queue with workers for the scheduling and persistence layer once you outgrow a single process. Evaluate before committing.

## Testing
- Golden plans with mocked tools.
- Fault injection: timeouts, 500s, crash mid-run then resume.
- Property tests for the validator: cycles, bad references, unknown tools.
- Replay a run from its event log.
- Prompt-injection and permission-escape cases.
- Two-account tests for every read, write, cancel, approve and route path (see "Accounts and data isolation").
- File listing and transfer: the cases in "Remote files: browse and transfer", including path escapes, tampered chunks, resume after a dropped link, and two accounts.

## Assumed stack (change as needed)
Backend: Python 3.10+ with asyncio, Pydantic for the plan schema, FastAPI for the API, Postgres for state, Redis or a queue for workers. Apps: Flutter (Dart) for Windows, macOS, Linux, Android and iOS, with the engine and policy gate on the device. See "Apps and backend". TypeScript equivalent for the backend: zod, BullMQ. Accounts: sign-in with a password and a second factor (an authenticator app code*), session tokens, and Postgres row-level security as a second layer*.

## Open questions
- Which actions must the engine support (HTTP APIs, database, shell, browser, files)?
- Who approves destructive steps, and in which UI?
- Synchronous results or long-running async jobs?
- Single tenant or multi-tenant? Decided 2026-12-18: multi-account, one account per person, and each account's data is kept apart (see "Accounts and data isolation").
