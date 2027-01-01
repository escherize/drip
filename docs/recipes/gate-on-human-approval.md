# Gate irreversible actions on a person's approval and wait

**You end up with** a `kind=gate` issue blocking an irreversible action, kernel proof that a bot cannot claim the action or decide its own gate, a human approval pinned to the exact evidence reviewed (`--expected-seq`), a pre-execution `drip gate KEY --check && ...` guard, and proof that adding new evidence after approval invalidates it.

See also: [Recipes](../recipes.md), `drip gate --help`.

## Prerequisites

- A running drip server and a logged-in person profile (here `alice`, default profile) with default stream `OPS` (`drip stream OPS "Operations" && drip stream --default OPS`).
- A milestone root `OPS-1`, an action issue `OPS-2`, and a scoped bot profile `deploy-bot` that has `spawn_issue` so it can create a gate:

```sh
drip new "Release v1.4" --milestone
drip new "Drop legacy sessions table" --parent OPS-1 \
  --body "Run DROP TABLE legacy_sessions after 30d zero-read check."
drip spawn deploy-bot --under OPS-1 \
  --rights read,write,claim,spawn_issue --depth 0 --ttl 2h \
  --save-profile deploy-bot
```

`--save-profile` stores the bot token locally without printing it.

## 1. Bot creates the gate and links it before the action

Put all evidence in the gate body before asking a person to decide. Adding evidence later voids an approval.

```sh
drip --profile deploy-bot new "Approve dropping legacy_sessions?" \
  --parent OPS-1 --label kind=gate \
  --body "Zero reads in last 30 days (metric pg_stat_user_tables.seq_scan=0, idx_scan=0). Rollback: restore from snapshot snap-2026-12-26."

drip --profile deploy-bot link OPS-3 OPS-2
drip --profile deploy-bot dag OPS
```

Observed output:

```text
created OPS-3
added OPS-3 blocks OPS-2
OPS-1 Release v1.4 [backlog] [MILESTONE]
├── OPS-2 Drop legacy sessions table [backlog] (blocked by: OPS-3)
└── OPS-3 Approve dropping legacy_sessions? [backlog] [GATE]
Ready Frontier (0)
```

Notice `Ready Frontier (0)`: a gate is never `[READY]`, and anything waiting on an open gate is not ready either.

## 2. Kernel blocks the bot from bypassing or deciding the gate

Every bypass attempt fails with exit code `4`:

```sh
# Cannot claim the gated action
drip --profile deploy-bot claim OPS-2
# exit 4:
# drip: OPS-2: it waits for gate OPS-3; until a person approves that, no bot can claim it

# Cannot claim the gate itself
drip --profile deploy-bot claim OPS-3
# exit 4:
# drip: OPS-3: a gate cannot be claimed; it waits for a person's decision

# Cannot approve its own gate
drip --profile deploy-bot gate OPS-3 --approve
# exit 4:
# drip: OPS-3 is a gate: only a person can decide it
# hint: No bot can decide it, whatever its rights. Ask a person to open the page /n/OPS-3 of this server, or to run 'drip gate OPS-3 --approve' with their own token; then wait with: drip wait OPS-3

# Pre-execution check fails before approval
drip --profile deploy-bot gate OPS-3 --check
# exit 4:
# drip: nobody has decided gate OPS-3
```

## 3. Bot waits while a person inspects and approves

The bot can block on `drip wait --ready` instead of polling:

```sh
drip --profile deploy-bot wait --ready OPS --under OPS-1 --timeout 10m
```

Meanwhile, the person lists pending gates and inspects `OPS-3`:

```sh
drip gate
```

```text
OPS-3  [pending]  Approve dropping legacy_sessions?  (blocks: OPS-2)
next: drip gate OPS-3
```

```sh
drip gate OPS-3
```

```text
OPS-3  Approve dropping legacy_sessions?
status      backlog
label       kind=gate
parent      OPS-1
blocks      OPS-2
seq         9
asked by    p_72ffab6516bd05f121ba (deploy-bot) 2026-12-27T02:35:24Z
standing    pending
subject     seq=9

body@1  p_72ffab6516bd05f121ba (deploy-bot)  2026-12-27T02:35:24Z  seq=9
payload 9bfe88b8edf13b67b6fc6d91cda49c9d8f8afb7408fa0c802c1594d1546255ab
    Zero reads in last 30 days (metric pg_stat_user_tables.seq_scan=0, idx_scan=0). Rollback: restore from snapshot snap-2026-12-26.

to reject it: drip gate OPS-3 --reject --expected-seq 9
next: drip gate OPS-3 --approve --expected-seq 9
```

Pin `--approve` to `--expected-seq 9` so that if someone modifies the gate while you are reading it, the server refuses the approval (exit `4`, showing what changed since seq `9`) instead of approving unseen text:

```sh
drip gate OPS-3 --approve --expected-seq 9 --comment "Verified zero reads in prod dashboard"
```

```text
APPROVED. This is what was judged:
...
approved OPS-3 subject=9 seq=11
```

The waiting `drip wait --ready` call immediately wakes up with exit `0` and prints `OPS-2 [backlog] [READY]`.

## 4. Bot checks right before acting and claims the work

Always guard the irreversible command with `drip gate KEY --check && ...`, even after the gate closed:

```sh
drip --profile deploy-bot gate OPS-3 --check && \
  drip --profile deploy-bot claim OPS-2
```

Observed output:

```text
OPS-3 approved by p_77dae2581714baddee4c at 2026-12-27T02:35:24Z (seq=11)
claimed OPS-2 fence=14 until 2026-12-27T03:35:24Z
```

## 5. What invalidates an approval (and what does not)

A plain `comment@1` leaves the approval standing:

```sh
drip --profile deploy-bot note OPS-3 "Started deploy job #401"
drip --profile deploy-bot gate OPS-3 --check
# exit 0:
# OPS-3 approved by p_77dae2581714baddee4c at 2026-12-27T02:35:24Z (seq=11)
```

Appending a `finding@1` (or `proof@1`, or editing the gate's title/status/labels) invalidates the approval immediately:

```sh
drip --profile deploy-bot note OPS-3 finding@1 "Replica lag metric showed 1 read on standby"
drip --profile deploy-bot gate OPS-3 --check --json-errors
```

Observed output (exit `4`):

```json
{"error":{"code":"gate_changed","message":"gate OPS-3 has changed since it was decided","exit":4},"hint":null}
```

## 6. Rejecting a gate keeps it open and blocking

If the person rejects instead:

```sh
drip gate OPS-4 --reject --comment "Keep audit_archive for compliance window"
```

```text
rejected OPS-4 subject=18 seq=20
it stays open and goes on blocking OPS-2
```

`drip --profile deploy-bot gate OPS-4 --check` exits `4` (`drip: gate OPS-4 was rejected`), and the rejection comment is recorded on `OPS-4` as an `approval@1` block so the bot can read why.

## Limits

- **Verified:** All commands, outputs, and exit codes above (`claim` refusal exit 4, self-approve refusal exit 4, stale `--expected-seq` refusal exit 4, `wait --ready` waking with exit 0 upon approval, `gate --check` passing after `comment@1` and failing with `gate_changed` exit 4 after `finding@1`, and `--reject` leaving the gate open with `approval@1` block) were executed live against an isolated scratch `drip 0.5.0` server.
- **Not verified:** Approving/rejecting in the browser UI (`/control` or gate page), approver capability revocation invalidating an existing approval, and making and checking a gate over MCP (`drip_create` with the label `kind=gate`, `drip_gate`).
- **Gotchas observed:**
  - A bot without the `spawn_issue` right cannot create a gate itself (exit `4`); in that case it must ask the coordinator to create and link the gate.
  - Approval invalidation is retroactive on `drip gate KEY --check`, not on an already-claimed issue's lease: if a bot already claimed `OPS-2` before `OPS-3` changed, the bot only discovers the invalidation if it runs `drip gate OPS-3 --check` right before executing the irreversible command.
  - `drip wait OPS-2` does **not** wake when a blocker closes — use `drip wait --ready OPS --under OPS-1` to wake when a gate approval makes `OPS-2` ready.
