# Hand an issue back instead of guessing

**You end up with** a worker that hits a blocker, records durable `finding@1` and `handoff@1` context under its fence, takes the issue off the Ready Frontier before calling `drip release`, and proves that another worker skips it until the blocker is closed.

See also: [Recipes](../recipes.md), `drip release --help`, `drip link --help`.

## Prerequisites

- A running drip server, stream `APP`, milestone `APP-1`, and ready issue `APP-2`:

```sh
drip stream APP "App" && drip stream --default APP
drip new "Billing export v2" --milestone
drip new "Generate monthly CSV export" --parent APP-1 \
  --body "Export invoices for active orgs. Must include VAT ID."
drip spawn worker-csv --under APP-1 --rights read,write,claim,spawn_issue --depth 0 --ttl 2h --save-profile worker-csv
drip spawn worker-pool --under APP-1 --rights read,write,claim --depth 0 --ttl 2h --save-profile worker-pool
```

## 1. Claim the issue and record the blocker while fenced

```sh
drip --profile worker-csv claim --ready --under APP-1 --json
# {"seq":10,...,"node":"APP-2","claim":{...,"fence":10,...}}
```

Before releasing, write what you verified and what the next actor needs. Work blocks (`finding@1`, `handoff@1`, `proof@1`) require `--fence` while you hold the lease:

```sh
drip --profile worker-csv note APP-2 finding@1 \
  "Path: db/schema.sql (rev deadbeef). Org table has no vat_id column; cannot export VAT ID without schema migration." \
  --fence 10

drip --profile worker-csv note APP-2 handoff@1 \
  "Blocked on missing org.vat_id column. No code edits made. Next actor: add vat_id migration (blocker issue), then resume APP-2." \
  --fence 10
```

## 2. Avoid the trap: bare `drip release` puts the issue straight back into `[READY]`

If you call `drip release APP-2 --fence 10` without adding a blocker or changing status, the Ready Frontier immediately offers `APP-2` to the next worker in the pool:

```sh
drip --profile worker-csv release APP-2 --fence 10
drip --profile worker-pool ls --ready --under APP-1
```

Observed output:

```text
released APP-2
APP-2  [backlog]  [READY]  Generate monthly CSV export
```

Another worker calling `drip claim --ready` would immediately grab `APP-2` and hit the same dead end. Always prevent re-dispatch **before** releasing using one of the two patterns below.

## 3. Pattern A: create and link a blocking follow-up, then release

Use this when the worker has `spawn_issue` and knows the missing prerequisite.

```sh
# (Reclaim if released above; use the new fence returned by claim)
drip --profile worker-csv new "Add vat_id column to orgs table" --parent APP-1 \
  --body "Needed by APP-2 CSV export."
# created APP-3

drip --profile worker-csv link APP-3 APP-2
# added APP-3 blocks APP-2

drip --profile worker-csv release APP-2 --fence 14
```

Now inspect the DAG and Ready Frontier as the pool worker:

```sh
drip dag --under APP-1
```

```text
APP-1 Billing export v2 [backlog] [MILESTONE]
├── APP-2 Generate monthly CSV export [backlog] (blocked by: APP-3)
└── APP-3 Add vat_id column to orgs table [backlog] [READY]
Ready Frontier (1): APP-3
```

```sh
drip --profile worker-pool ls --ready --under APP-1
```

```text
APP-3  [backlog]  [READY]  Add vat_id column to orgs table
```

`APP-2` is skipped. If the worker was scoped only to `--under APP-2` (not `--under APP-1`) and has `spawn_issue`, it can create a child instead (`drip new "Add vat_id column" --parent APP-2`): an open child also keeps `APP-2` out of `[READY]` without needing a `blocks` link or parent-level scope.

## 4. Pattern B: park in `in-review` when the worker cannot spawn issues

Workers spawned without `spawn_issue` get exit `4` (`drip: capability lacks the spawn_issue right`) if they run `drip new`. Instead, record `finding@1` + `handoff@1` (mentioning `@coordinator` in a `comment@1` if needed), set `--status in-review`, and release:

```sh
# Suppose worker-pool claimed APP-3 (fence 19), did the migration, and submits it:
drip --profile worker-pool note APP-3 proof@1 \
  "Migration 0042_add_vat_id.sql applied and rolled back cleanly on test db (exit 0)." \
  --fence 19
drip --profile worker-pool edit APP-3 --status in-review --fence 19
drip --profile worker-pool release APP-3 --fence 19
```

`in-review` is excluded from the Ready Frontier:

```sh
drip --profile worker-pool ls --ready --under APP-1
# (empty, exit 0)

drip --profile worker-pool claim --ready --under APP-1
# exit 5:
# drip: nothing ready to claim
```

## 5. Resolve the blocker and watch the original issue return to `[READY]`

Once the reviewer verifies `APP-3`, claims it, records `decision@1`, and closes it:

```sh
drip claim APP-3 --json     # e.g. fence=23
drip note APP-3 decision@1 "Migration reviewed and verified. Closing APP-3." --fence 23
drip done APP-3 --fence 23
drip dag --under APP-1
```

Observed output:

```text
APP-1 Billing export v2 [backlog] [MILESTONE]
├── APP-2 Generate monthly CSV export [backlog] [READY]
└── APP-3 Add vat_id column to orgs table [done]
Ready Frontier (1): APP-2
```

`APP-2` is automatically ready again, with `worker-csv`'s `finding@1` and `handoff@1` still attached.

## Limits

- **Verified:** All commands above — bare-release pitfall, creating/linking `APP-3 blocks APP-2`, child-subtask blocking under single-issue scope (`--under KEY`), `spawn_issue` refusal (exit 4), `in-review` exclusion (`ls --ready` empty, `claim --ready` exit 5), explicit claim warning on a blocked non-gate issue, and automatic return to `[READY]` on `drip done` — were executed live against an isolated scratch `drip 0.5.0` server.
- **Not verified:** Coordinator inbox notification on `in-review` in this recipe (covered in [Wake a coordinator and resume after a crash](wake-a-coordinator.md)), and the same handoff over MCP without a shell (`drip_note`, `drip_edit`, then `drip_claim` with `action: "release"`).
- **Gotchas observed:**
  - An open non-gate blocker removes `APP-2` from `drip ls --ready` and `drip claim --ready`, but does **not** hard-lock explicit `drip claim APP-2`: an explicit claim succeeds (exit `0`) with a stderr warning (`drip: warning: ... is blocked by ...`). Only `kind=gate` blockers hard-refuse explicit bot claims (exit `4`).
  - `drip done` requires holding a lease, so after a worker releases an `in-review` issue, the reviewer must run `drip claim KEY` before `drip done KEY --fence N`.
