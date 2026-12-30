# Enforce independent verification with deterministic oracles and optional review panels

**You end up with** a primary **deterministic eval/oracle bot** (`scripts/drip-verify-ci.sh` minted with `--rights read,verify` for CI test suites, DST/fuzz runners, benchmarks, or Playwright checks) that records zero-hallucination `PASS`/`FAIL` verdicts on `--verify` issues; a builder (`read,write,claim`) mathematically blocked from closing a `--verify` issue, stripping or lowering its `verify` label, or forging a `verdict@1` block; a delegating builder and its spawned child bot both refused (`self_verification` and `descendant_verification`); an optional second-layer 3-verifier panel (`--verifiers 3`, e.g., CI oracle + cross-model reviewers, or a 3-model review panel with `codex-rev`, `agy-rev`, and `claude-rev` on `--rights read,verify`) where a `FAIL` vetoes auto-close and bounces `in-review` back to `todo`; a builder fix advancing `subject_seq` so old passes reset to `0/3` until all 3 pass on the new subject and auto-close the issue to unblock downstream work; and proof that revoking a verifier capability drops its standing pass live.

See also: [Recipes](../recipes.md), [Run parallel coding agents in isolated git worktrees](parallel-worktrees.md), `scripts/drip-verify-ci.sh --help`, `drip verify --help`, `drip new --help`.

## Primary pattern: deterministic eval & oracle bots first

`Right.Verify` is built first for **mechanical, zero-hallucination verifiers**: CI test suites, deterministic simulation / fuzz harnesses, benchmarks, or Playwright checks that hold only `--rights read,verify` and judge work strictly by exit code. Because an oracle bot holds neither `write` nor `claim` and is minted as a sibling of builders (never spawned by them), it can close an issue only by recording a `PASS` verdict pinned to the current `subject_seq`.

For most issues, `--verify` (`verify=1`) backed by `scripts/drip-verify-ci.sh` is the cleanest separation-of-duty gate:

```sh
drip spawn ci-oracle --under SEC-1 --rights read,verify --depth 0 --ttl 8h --save-profile ci-oracle

# Sweep open `in-review` verify=N issues once (use --watch --interval 15 for a resident verifier loop)
scripts/drip-verify-ci.sh --profile ci-oracle --under SEC-1 --once \
  --cmd 'make test && ./scripts/fuzz-check.sh'
```

`scripts/drip-verify-ci.sh` polls eligible `in-review` `verify=N` issues, runs `--cmd` with `DRIP_NODE`, `DRIP_SUBJECT_SEQ`, and `DRIP_VERIFY_TITLE` exported, redacts any token from the last 20 lines of output, and calls `drip verify KEY --pass|--fail --expected-seq SEQ --idem ...`.

When an issue also calls for subjective design, API, or security judgment beyond mechanical checks, raise the quorum with `--verifiers N` (for example `--verifiers 3`: one CI/fuzz oracle plus two cross-model LLM reviewers, or three independent reviewers). The kernel enforces the exact same `VerdictProof` laws regardless of whether each verifier principal is a deterministic runner or an LLM reviewer — as walked through live below.

## Prerequisites

- A running drip server and a logged-in person profile (here `alice`, default profile) with default stream `SEC`.
- A milestone `SEC-1`, a single-verifier issue `SEC-2` (`--verify`, sets `verify=1`), a 3-verifier panel issue `SEC-3` (`--verifiers 3`, sets `verify=3`), a downstream issue `SEC-4` blocked by `SEC-3`, a leaf builder (`read,write,claim`), and a delegating builder (`read,write,claim,spawn_bot,verify`, `--depth 1`):

```sh
drip stream SEC "Security" && drip stream --default SEC
drip new "Harden auth & rollout" --milestone
drip new "Validate JWT audience claim" --parent SEC-1 --verify \
  --body "Reject tokens whose aud claim does not match the service ID."
drip new "Ship constant-time HMAC verifier" --parent SEC-1 --verifiers 3 \
  --body "Replace string equality with constant-time compare and add fuzz tests."
drip new "Enable strict token verification in prod" --parent SEC-1 \
  --body "Flip STRICT_AUTH=1 once SEC-3 is verified."
drip link SEC-3 SEC-4
drip dag SEC
```

Observed output:

```text
SEC-1 Harden auth & rollout [backlog] [MILESTONE]
├── SEC-2 Validate JWT audience claim [backlog] [VERIFY 0/1] [READY]
├── SEC-3 Ship constant-time HMAC verifier [backlog] [VERIFY 0/3] [READY]
└── SEC-4 Enable strict token verification in prod [backlog] (blocked by: SEC-3)
Ready Frontier (2): SEC-2, SEC-3
```

Spawn the builder profiles (`--save-profile` stores tokens locally without printing them):

```sh
drip spawn builder --under SEC-1 \
  --rights read,write,claim --depth 0 --ttl 4h \
  --save-profile builder

drip spawn lead-builder --under SEC-1 \
  --rights read,write,claim,spawn_bot,verify --depth 1 --ttl 4h \
  --save-profile lead-builder
```

## 1. Builder is structurally blocked from bypassing `--verify`

`builder` claims `SEC-2` (fence `15`) and attaches `proof@1`:

```sh
drip --profile builder claim SEC-2 --json   # fence=15
drip --profile builder note SEC-2 proof@1 "Added aud check; unit tests pass (18/18)." --fence 15
```

Every shortcut a bot might try fails at the kernel with exit code `4` (`guarded`):

```sh
# Cannot close via drip done before quorum
drip --profile builder done SEC-2 --fence 15
# exit 4:
# drip: SEC-2: verdict quorum not satisfied (0/1 passed)

# Cannot close directly via drip edit --status done (or cancelled)
drip --profile builder edit SEC-2 --status done --fence 15
# exit 4:
# drip: SEC-2: verdict quorum not satisfied (0/1 passed)

# Cannot strip verify=1 or lower verify=3 to verify=1
drip --profile builder edit SEC-2 --clear-label verify --fence 15
# exit 4:
# drip: SEC-2: only a person can remove or lower verify=1

drip --profile builder edit SEC-3 --label verify=1
# exit 4:
# drip: SEC-3: only a person can remove or lower verify=3

# Cannot forge a verdict@1 block directly
drip --profile builder note SEC-2 verdict@1 "PASS (subject 1)" --fence 15 --json-errors
# exit 4:
# {"error":{"code":"guarded","message":"SEC-2: a verdict@1 block is written only by recording a verdict","exit":4},"hint":null}
```

Instead, the builder parks `SEC-2` in `in-review` and releases its lease:

```sh
drip --profile builder edit SEC-2 --status in-review --fence 15
drip --profile builder release SEC-2 --fence 15
```

## 2. Self-verification and spawned child verifiers are both refused

Even if a bot holds both `verify` and `spawn_bot`, touching the work disqualifies both the bot itself **and** every descendant it spawns.

Here `lead-builder` claims `SEC-2` (fence `19`), posts a `finding@1` (moving `subject_seq` to `20`), releases it, and spawns a child bot `rubber-stamp` with `read,verify`:

```sh
drip --profile lead-builder claim SEC-2 --json   # fence=19
drip --profile lead-builder note SEC-2 finding@1 "Verified empty aud array is also rejected." --fence 19
drip --profile lead-builder release SEC-2 --fence 19

drip --profile lead-builder spawn rubber-stamp --under SEC-2 \
  --rights read,verify --depth 0 --ttl 1h \
  --save-profile rubber-stamp
```

Inspecting `SEC-2` as `rubber-stamp` immediately reports `can verify  no (descendant_verification)`:

```sh
drip --profile rubber-stamp verify SEC-2
```

```text
SEC-2  Validate JWT audience claim
status      in-review [VERIFY 0/1]
verify      0/1 passed (subject seq=20)
label       verify=1
parent      SEC-1
seq         20
subject     seq=20
passed      0/1
builders    p_663ce55b54d7cbf74065 (builder), p_6ae5be566c40e7649a6b (lead-builder)
can verify  no (descendant_verification)
...
```

Both `lead-builder` and `rubber-stamp` are refused with exit code `4`:

```sh
# Delegating builder cannot verify its own work
drip --profile lead-builder verify SEC-2 --pass --expected-seq 20 --comment "LGTM" --json-errors
# exit 4:
# {"error":{"code":"self_verification","message":"p_6ae5be566c40e7649a6b cannot verify SEC-2 after claiming or authoring work on it","exit":4},"hint":null}

# Spawned child cannot rubber-stamp its ancestor's work
drip --profile rubber-stamp verify SEC-2 --pass --expected-seq 20 --comment "LGTM" --json-errors
# exit 4:
# {"error":{"code":"descendant_verification","message":"p_39a75ee3b1a6bea9b022 cannot verify SEC-2: spawned by work author p_6ae5be566c40e7649a6b","exit":4},"hint":null}
```

A sibling verifier minted by the coordinator (not by any builder of `SEC-2` — in production, typically your deterministic `scripts/drip-verify-ci.sh` oracle bot) passes `SEC-2` and auto-closes it to `done`:

```sh
drip spawn solo-rev --under SEC-2 --rights read,verify --depth 0 --ttl 2h --save-profile solo-rev
drip --profile solo-rev verify SEC-2 --pass --expected-seq 20 --comment "Audited aud check and negative tests."
# passed SEC-2 (1/1 passed, subject=20, seq=26) — quorum reached, closed to done
```

## 3. Optional second layer: run a 3-verifier quorum panel where `FAIL` vetoes auto-close

When mechanical checks alone are not enough and you want subjective security or design judgment alongside (or on top of) your test oracle, mint independent leaf verifiers scoped to `SEC-3` with only `read,verify`. You can mix a deterministic CI oracle with model reviewers or run a 3-model review panel (Codex, Antigravity, Claude) as shown below:

```sh
drip spawn codex-rev  --under SEC-3 --rights read,verify --depth 0 --ttl 4h --save-profile codex-rev
drip spawn agy-rev    --under SEC-3 --rights read,verify --depth 0 --ttl 4h --save-profile agy-rev
drip spawn claude-rev --under SEC-3 --rights read,verify --depth 0 --ttl 4h --save-profile claude-rev
```

Because verifiers have only `read,verify`, they cannot claim or edit the issue (`drip --profile codex-rev claim SEC-3` and `edit` both exit `4`).

`builder` claims `SEC-3` (fence `35`), posts `proof@1`, parks it in `in-review`, and releases:

```sh
drip --profile builder claim SEC-3 --json   # fence=35
drip --profile builder note SEC-3 proof@1 "Implemented constant_time_eq; 100k fuzz iterations passed (exit 0)." --fence 35
drip --profile builder edit SEC-3 --status in-review --fence 35
drip --profile builder release SEC-3 --fence 35
```

Each verifier's `drip inbox` immediately wakes with `(verify)`, and `drip verify SEC-3` prints the pinned `subject seq=37` and next command:

```sh
drip --profile codex-rev inbox
# SEC-3  [in-review]  (verify)  Ship constant-time HMAC verifier
# next: drip inbox --wait 10m --after 38

drip --profile codex-rev verify SEC-3
```

```text
SEC-3  Ship constant-time HMAC verifier
status      in-review [VERIFY 0/3]
verify      0/3 passed (subject seq=37)
label       verify=3
parent      SEC-1
blocks      SEC-4
seq         37
subject     seq=37
passed      0/3
builders    p_663ce55b54d7cbf74065 (builder)
can verify  yes
...
to fail it: drip verify SEC-3 --fail --expected-seq 37
next: drip verify SEC-3 --pass --expected-seq 37
```

Now two reviewers pass while the third finds a subtle bug and vetoes with `--fail`:

```sh
drip --profile codex-rev  verify SEC-3 --pass --expected-seq 37 --comment "Constant-time XOR loop verified; no early return."
drip --profile agy-rev    verify SEC-3 --pass --expected-seq 37 --comment "Fuzz corpus and boundary lengths look solid."
drip --profile claude-rev verify SEC-3 --fail --expected-seq 37 --comment "Length mismatch returns early before comparing; leaks expected MAC length."
```

Observed output:

```text
passed SEC-3 (1/3 passed, subject=37, seq=39)
passed SEC-3 (2/3 passed, subject=37, seq=43)
failed SEC-3 (2/3 passed, 1 failed, subject=37, seq=45)
```

Recording `FAIL` on an `in-review` issue atomically keeps `SEC-3` open (`[VERIFY FAIL]`), bounces its status from `in-review` back to `todo` so it re-enters the Ready Frontier, keeps `SEC-4` blocked, and delivers `(verdict_failed, ready)` with the reviewer's comment straight to `builder`'s inbox:

```sh
drip dag SEC
```

```text
SEC-1 Harden auth & rollout [backlog] [MILESTONE]
├── SEC-2 Validate JWT audience claim [done]
├── SEC-3 Ship constant-time HMAC verifier [todo] [VERIFY FAIL] [READY]
└── SEC-4 Enable strict token verification in prod [backlog] (blocked by: SEC-3)
Ready Frontier (1): SEC-3
```

```sh
drip --profile builder inbox
```

```text
SEC-3  [todo]  (verdict_failed, ready)  Ship constant-time HMAC verifier
    Length mismatch returns early before comparing; leaks expected MAC length.
next: drip inbox --wait 10m --after 47
```

## 4. Builder fix advances `subject_seq` and all 3 pass to auto-close

`builder` reclaims `SEC-3` (fence `48`), posts the fix's `proof@1`, sets `in-review`, and releases:

```sh
drip --profile builder claim SEC-3 --json   # fence=48
drip --profile builder note SEC-3 proof@1 "Folded length comparison into constant-time accumulator; added timing regression test." --fence 48
drip --profile builder edit SEC-3 --status in-review --fence 48
drip --profile builder release SEC-3 --fence 48
```

Because work changed, `subject_seq` moved from `37` to `50`. Every earlier pass and fail on `subject=37` is invalidated (`passed 0/3`), and passing the stale `--expected-seq 37` is refused with exit `4` (`subject_moved`):

```sh
drip --profile codex-rev verify SEC-3 --pass --expected-seq 37 --comment "Stale pass" --json-errors
# exit 4:
# {"error":{"code":"subject_moved","message":"SEC-3 has changed since you looked (subject 37, now 50); review it again","exit":4},"hint":"See what is new with: drip show SEC-3 --after 37"}
```

All three reviewers re-inspect the diff after seq `37` and record `--pass --expected-seq 50`:

```sh
drip --profile codex-rev  verify SEC-3 --pass --expected-seq 50 --comment "Length check is now branchless."
drip --profile agy-rev    verify SEC-3 --pass --expected-seq 50 --comment "Timing regression test verified."
drip --profile claude-rev verify SEC-3 --pass --expected-seq 50 --comment "Veto cleared; constant-time across length mismatch."
```

Observed output:

```text
passed SEC-3 (1/3 passed, subject=50, seq=52)
passed SEC-3 (2/3 passed, subject=50, seq=54)
passed SEC-3 (3/3 passed, subject=50, seq=56) — quorum reached, closed to done
```

Quorum `3/3` with zero standing `FAIL` verdicts atomically closes `SEC-3` to `done` and unblocks `SEC-4` into the Ready Frontier:

```sh
drip dag SEC
```

```text
SEC-1 Harden auth & rollout [backlog] [MILESTONE]
├── SEC-2 Validate JWT audience claim [done]
├── SEC-3 Ship constant-time HMAC verifier [done]
└── SEC-4 Enable strict token verification in prod [backlog] [READY]
Ready Frontier (1): SEC-4
```

## 5. Revoking a verifier capability drops its standing pass live

If a verifier credential is compromised or decommissioned before an issue closes, revoking its capability immediately invalidates its standing pass.

Create a `verify=2` issue `SEC-5`, mint two verifiers (`rev-a` and `rev-b`), have `builder` submit it (`subject_seq=67`), and have `rev-a` pass:

```sh
drip new "Rotate session signing keys" --parent SEC-1 --verifiers 2 \
  --body "Dual-sign during 24h rollover window."
drip spawn rev-a --under SEC-5 --rights read,verify --depth 0 --ttl 4h --save-profile rev-a --json
# cap: cap_d72f806d7181b39d1f92
drip spawn rev-b --under SEC-5 --rights read,verify --depth 0 --ttl 4h --save-profile rev-b

drip --profile builder claim SEC-5 --json   # fence=65
drip --profile builder note SEC-5 proof@1 "Dual-sign verification passes for old and new key IDs." --fence 65
drip --profile builder edit SEC-5 --status in-review --fence 65
drip --profile builder release SEC-5 --fence 65

drip --profile rev-a verify SEC-5 --pass --expected-seq 67 --comment "Rollover window verified."
drip dag --under SEC-5
# SEC-5 Rotate session signing keys [in-review] [VERIFY 1/2]
```

Now revoke `rev-a`'s capability `cap_d72f806d7181b39d1f92`:

```sh
drip revoke cap_d72f806d7181b39d1f92
drip dag --under SEC-5
```

```text
revoked cap_d72f806d7181b39d1f92
SEC-5 Rotate session signing keys [in-review] [VERIFY 0/2]
Ready Frontier (0)
```

Standing immediately drops from `1/2` to `0/2` (the historical `verdict@1` block stays in the immutable audit log, but no longer counts toward quorum). When `rev-b` now passes, `SEC-5` reaches only `1/2` and stays open, while any further call by `rev-a` fails with exit `6`:

```sh
drip --profile rev-b verify SEC-5 --pass --expected-seq 67 --comment "Verified dual-sign rollover."
# passed SEC-5 (1/2 passed, subject=67, seq=72)

drip --profile rev-a verify SEC-5
# exit 6:
# drip: capability cap_d72f806d7181b39d1f92 is revoked
```

## Limits

- **Verified:** All commands, outputs, and exit codes in sections 1–5 (`drip done` / `edit --status done` / `--clear-label verify` / lowering `verify=3` -> `verify=1` / forging `verdict@1` all returning exit `4` `guarded`; `self_verification` and `descendant_verification` returning exit `4`; `read,verify` verifier denied `claim` and `edit` with exit `4`; duplicate `--pass` by the same verifier not double-counting; `comment@1` preserving `subject_seq`; `2/3 pass + 1 fail` staying open, bouncing `in-review` -> `todo`, and delivering `verdict_failed` to the builder's inbox; new `proof@1` + `in-review` advancing `subject_seq` and resetting prior passes to `0/3`; stale `--expected-seq` failing with exit `4` `subject_moved`; `3/3` pass on the new subject auto-closing `SEC-3` and moving `SEC-4` to `[READY]`; `drip revoke` dropping `rev-a`'s standing pass from `1/2` to `0/2` and returning exit `6` on `rev-a`; and `drip log --verify` passing over all 77 events) were executed live against an isolated scratch `drip 0.6.1` server. See [parallel-worktrees.md](parallel-worktrees.md) for wiring `scripts/drip-verify-ci.sh` to per-issue git worktrees.
- **Not verified:** Recording verdicts in the browser UI (`/n/KEY` or `/control`), `drip_verify` / `drip_create_issue` (`verify: N`) over MCP, natural capability TTL expiry dropping a standing pass, and combining `verify=N` with a holding `kind=gate` blocker (covered by kernel tests).
- **Gotchas observed:**
  - **What moves `subject_seq` (and what does not):** Plain `comment@1` notes, `verdict@1` blocks, and the automatic `in-review` -> `todo` bounce on `FAIL` do **not** advance `subject_seq` (so `node.seq` can be ahead of `subject_seq`). Work blocks (`proof@1`, `finding@1`, `body@1`, `handoff@1`) and explicit `drip edit` changes **do** advance `subject_seq`, invalidating all earlier verdicts. Always copy `--expected-seq` from `drip verify KEY`'s `subject` line, not `seq`.
  - **One vote per distinct principal:** Calling `drip verify KEY --pass` twice from the same verifier appends a second `verdict@1` block for the audit trail, but standing counts distinct verifiers (`1/3`, never `2/3`).
  - **Person override vs. `drip done`:** Even a person receives exit `4` (`verdict quorum not satisfied`) from `drip done KEY --fence N` while quorum is unmet; only a person (never a bot) can override by stripping/lowering the label (`drip edit KEY --clear-label verify`) or setting `--status done` directly via `drip edit`.
  - **Revocation is live for open issues:** `drip revoke` immediately removes a verifier's standing pass on open `verify=N` issues while keeping its historical `verdict@1` block in the event log; `drip profile --rm NAME` cleans up the local saved profile separately.
