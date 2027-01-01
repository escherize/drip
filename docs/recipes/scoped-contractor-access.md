# Give a contractor or sub-agent scoped, revocable access to one subtree

**You end up with** a read-only leaf capability that hides sibling subtrees and refuses all writes (exit `4`), a delegating contractor (`--depth 1`) that can only spawn strictly narrower sub-bots, and a single `drip revoke` on the ancestor capability that cuts off both the contractor and its delegated child immediately (exit `6`) while dropping the child's active lease.

See also: [Recipes](../recipes.md), `drip spawn --help`, `drip revoke --help`, `drip whoami --help`.

## Prerequisites

- A running drip server, stream `PROD`, and two sibling subtrees under milestone `PROD-1`: `PROD-2` (contractor subtree, containing `PROD-3`) and `PROD-4` (internal sibling):

```sh
drip stream PROD "Product" && drip stream --default PROD
drip new "Q4 Launch" --milestone
drip new "Public SDK docs" --parent PROD-1 --body "Contractor subtree: audit API examples."
drip new "Fix curl snippets" --parent PROD-2
drip new "Internal pricing engine" --parent PROD-1 --body "Confidential margin tables: do not expose."
```

## 1. Mint a read-only leaf capability for `PROD-2`

```sh
drip spawn auditor --under PROD-2 --rights read --depth 0 --ttl 4h --save-profile auditor
drip --profile auditor whoami
```

Observed output:

```text
auditor (bot, owner p_2503f54eb994a76e0195, delegation level 1)
principal      p_993fbd5228d20612333e
capability     cap_8f824cbe85d646952739
scope          subtree:PROD-2
rights         read
max bot depth  0 (cannot spawn bots)
expires        2026-12-27T06:36:12Z
```

Check access against both `PROD-2` (in scope) and sibling `PROD-4` (out of scope):

```sh
drip --profile auditor whoami --check PROD-2
# access  allowed: read (scope subtree:PROD-2 covers PROD-2)

drip --profile auditor whoami --check PROD-4 --json
# exit 0; check.in_scope is false, check.allowed_rights is []
```

Note that `whoami --check` always exits `0` — even when access is denied — so scripts must read `check.in_scope` and `check.allowed_rights` from `--json`.

## 2. Prove sibling issues are invisible and writes are refused

`auditor` sees only `PROD-2` and its descendant `PROD-3`:

```sh
drip --profile auditor dag PROD
```

```text
PROD-2 Public SDK docs [backlog]
└── PROD-3 Fix curl snippets [backlog] [READY]
Ready Frontier (1): PROD-3
```

Reading the sibling `PROD-4` fails with exit `4` (`out_of_scope`), and searching for text inside `PROD-4` returns nothing:

```sh
drip --profile auditor show PROD-4 --json-errors
# exit 4:
# {"error":{"code":"out_of_scope","message":"action outside capability scope (your scope: subtree:PROD-2, target: PROD-4)","exit":4},"hint":"Inspect your allowed scope with: drip whoami"}

drip --profile auditor search margin
# exit 0 (stderr warning):
# drip: warning: nothing you may see matches 'margin'
```

Every write or claim inside `PROD-2` also fails with exit `4`:

```sh
drip --profile auditor note PROD-3 "Trying to comment"    # exit 4: capability lacks the write right
drip --profile auditor claim PROD-3                       # exit 4: capability lacks the claim right
drip --profile auditor edit PROD-3 --status in-progress   # exit 4: capability lacks the write right
```

## 3. Delegate with `--depth 1` and verify strict attenuation

Now grant a delegating contractor `vendor-lead` on `PROD-2` (`--depth 1`, `read,write,claim,spawn_bot`):

```sh
drip spawn vendor-lead --under PROD-2 \
  --rights read,write,claim,spawn_bot --depth 1 --ttl 4h \
  --save-profile vendor-lead --json
# cap: cap_60d2c5fa8beac94fd5ac
```

The kernel refuses every escalation attempt (all exit `4`):

```sh
# Escalating scope to sibling PROD-4
drip --profile vendor-lead spawn rogue --under PROD-4 --rights read --depth 0 --ttl 1h --save-profile rogue
# exit 4: drip: action outside capability scope (your scope: subtree:PROD-2, target: subtree:PROD-4)

# Escalating rights to spawn_issue
drip --profile vendor-lead spawn rogue2 --under PROD-3 --rights read,spawn_issue --depth 0 --ttl 1h --save-profile rogue2
# exit 4: drip: rights read,spawn_issue exceed read,write,claim,spawn_bot

# Escalating delegation depth (must be strictly < parent depth)
drip --profile vendor-lead spawn rogue3 --under PROD-3 --rights read --depth 1 --ttl 1h --save-profile rogue3
# exit 4: drip: bot depth 1 must be below 1
```

Spawning a strictly narrower leaf child (`subtree:PROD-3`, `depth 0`, `ttl 1h`) succeeds, and the child can claim `PROD-3`:

```sh
drip --profile vendor-lead spawn vendor-helper --under PROD-3 \
  --rights read,write,claim --depth 0 --ttl 1h \
  --save-profile vendor-helper

drip --profile vendor-helper claim PROD-3
# claimed PROD-3 fence=15 until 2026-12-27T03:36:12Z
```

As the coordinator, `drip agents` shows the entire live delegation tree and active lease:

```sh
drip agents
```

```text
p_2503f54eb994a76e0195  Alice (@alice)  person
  cap_850351ca970f83092744  *  read,write,claim,spawn_issue,spawn_bot,grant,redact,manage_views  depth=8  expires=never  live
p_993fbd5228d20612333e  auditor  bot depth=1 owner=p_2503f54eb994a76e0195
  cap_8f824cbe85d646952739  subtree:PROD-2  read  depth=0  expires=2026-12-27T06:36:12Z  live
p_dd069efde7100471d308  vendor-lead  bot depth=1 owner=p_2503f54eb994a76e0195
  cap_60d2c5fa8beac94fd5ac  subtree:PROD-2  read,write,claim,spawn_bot  depth=1  expires=2026-12-27T06:36:12Z  live
p_1a82c0e61dadc57cb558  vendor-helper  bot depth=2 owner=p_2503f54eb994a76e0195
  cap_1a338e258498a5b33571  subtree:PROD-3  read,write,claim  depth=0  expires=2026-12-27T03:36:12Z  live
  claims PROD-3
```

## 4. Revoke the ancestor capability to cut off the entire branch

Revoke `vendor-lead`'s capability `cap_60d2c5fa8beac94fd5ac`:

```sh
drip revoke cap_60d2c5fa8beac94fd5ac
# revoked cap_60d2c5fa8beac94fd5ac
```

Both `vendor-lead` and its child `vendor-helper` immediately fail with exit `6` (revoked credential):

```sh
drip --profile vendor-lead whoami
# exit 6: drip: capability cap_60d2c5fa8beac94fd5ac is revoked

drip --profile vendor-helper whoami
# exit 6: drip: capability cap_60d2c5fa8beac94fd5ac is revoked

drip --profile vendor-helper note PROD-3 "still alive?"
# exit 6: drip: capability cap_60d2c5fa8beac94fd5ac is revoked
```

And `vendor-helper`'s active lease on `PROD-3` is immediately dropped — `PROD-3` returns to `[READY]`:

```sh
drip ls --ready --under PROD-2
```

```text
PROD-3  [backlog]  [READY]  Fix curl snippets
```

## Limits

- **Verified:** All commands, outputs, and exit codes above (`whoami --check` exit 0 on denial, `show` out-of-scope exit 4, `search` hiding sibling content, write/claim/edit refusals exit 4, scope/rights/depth escalation refusals exit 4, attenuated child spawn + claim, ancestor `revoke` causing exit 6 on both parent and child plus immediate lease drop, and cross-subtree `blocks` edge behavior) were executed live against an isolated scratch `drip 0.5.0` server.
- **Not verified:** Inviting a human contractor with `drip invite` / `drip login --invite`, natural TTL expiration of a capability after hours, and `drip_spawn` with `action: "revoke"` over MCP (which also removes local profile files).
- **Gotchas observed:**
  - `drip show PROD-2` from inside `subtree:PROD-2` still prints the parent key (`parent PROD-1`), and if an out-of-scope issue blocks an in-scope issue, `drip show` prints the blocker key with `(outside your scope, so it may be closed)` — never its title or body.
  - `drip revoke cap_...` revokes the capability on the server, but does not delete local CLI profiles saved on disk via `--save-profile` (`drip profile --rm NAME` cleans up the local entry).
  - `drip agents` hides expired capabilities by default; pass `drip agents --all` to audit expired grants.
