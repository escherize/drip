# Run multiple coding harnesses on one shared DAG

**You end up with** separate scoped bot profiles for different coding harnesses (`claude-w1`, `codex-w2`, `antigravity-w3`) sharing one milestone, an exclusive lease cleanly settling a concurrent claim race on the same issue, cross-harness handoff via `finding@1` and `drip search`, a verified Merkle event log (`drip log --verify`), and time-travel state inspection via `/api/v1/replay?at=SEQ`.

See also: [Recipes](../recipes.md), [MCP.md](../MCP.md), `drip log --help`.

## Prerequisites

- A running drip server (example URL `http://127.0.0.1:14846`), stream `SHIP`, and a milestone with two parallel ready tasks (`SHIP-2` P1, `SHIP-3` P2) both blocking an integration task (`SHIP-4`):

```sh
drip stream SHIP "Ship" && drip stream --default SHIP
drip new "v2 API migration" --milestone
drip new "Migrate auth middleware" --parent SHIP-1 --label priority=1
drip new "Update OpenAPI schema" --parent SHIP-1 --label priority=2
drip new "Run cross-client contract tests" --parent SHIP-1
drip link SHIP-2 SHIP-4
drip link SHIP-3 SHIP-4
```

```text
SHIP-1 v2 API migration [backlog] [MILESTONE]
├── SHIP-2 Migrate auth middleware [backlog] [P1] [READY]
├── SHIP-3 Update OpenAPI schema [backlog] [P2] [READY]
└── SHIP-4 Run cross-client contract tests [backlog] (blocked by: SHIP-2, SHIP-3)
Ready Frontier (2): SHIP-2, SHIP-3
```

## 1. Mint one scoped profile per harness

Each harness gets its own identity and capability under `SHIP-1` so every lease, note, and proof in the event log attributes cleanly to the exact worker:

```sh
drip spawn claude-w1 --under SHIP-1 --rights read,write,claim --depth 0 --ttl 4h --save-profile claude-w1
drip spawn codex-w2 --under SHIP-1 --rights read,write,claim --depth 0 --ttl 4h --save-profile codex-w2
```

Each harness runs either CLI commands with `--profile NAME` or MCP with `drip mcp --profile NAME` (see [MCP.md](../MCP.md)).

## 2. Settle a concurrent race with exclusive leases

Launch both harnesses against `SHIP-2` simultaneously:

```sh
drip --profile claude-w1 claim SHIP-2 --json &
drip --profile codex-w2  claim SHIP-2 --json &
wait
```

Exactly one succeeds (exit `0`) with a monotonic `fence`; the other loses with exit `4`:

```text
# Winner (claude-w1, exit 0):
{"seq":13,"replayed":false,"node":"SHIP-2",...,"claim":{"node":"SHIP-2","holder":"p_69bc6f6046280a1a5937","cap":"cap_94ced2a6b77cc86f9244","lease":1,"fence":13,"expires_at":1798342572}}

# Loser (codex-w2, exit 4):
drip: SHIP-2 is claimed by p_69bc6f6046280a1a5937 until 2026-12-27T03:36:12Z; it can be claimed then, unless the lease is renewed
hint: See who holds it, and until when, with: drip show SHIP-2 (a comment@1 or decision@1 needs no fence)
```

The loser calls `claim --ready` instead and atomically receives the next ready task (`SHIP-3`, fence `14`):

```sh
drip --profile codex-w2 claim --ready --under SHIP-1 --json
# {"seq":14,...,"node":"SHIP-3","claim":{...,"fence":14,...}}
```

To avoid races altogether when running a pool of harnesses, have every harness call `drip claim --ready --under SHIP-1` from the start: the server assigns the highest-priority unclaimed ready issue atomically so no two callers receive the same one.

## 3. Hand off durable context across harnesses

Both harnesses record `finding@1` (exact paths and decisions) and `proof@1` before closing their tasks:

```sh
# Harness 1 (claude-w1, fence 13)
drip --profile claude-w1 note SHIP-2 finding@1 \
  "Path: src/auth/middleware.ts (rev 9f8e7d6). Token header renamed from X-Legacy-Key to Authorization: Bearer." \
  --fence 13
drip --profile claude-w1 note SHIP-2 proof@1 "cmd='npm test auth' exit=0 (22/22 passed)" --fence 13
drip --profile claude-w1 done SHIP-2 --fence 13

# Harness 2 (codex-w2, fence 14)
drip --profile codex-w2 note SHIP-3 finding@1 \
  "Path: openapi/v2.yaml (rev 9f8e7d6). Added bearerAuth securityScheme matching SHIP-2 middleware." \
  --fence 14
drip --profile codex-w2 note SHIP-3 proof@1 "cmd='openapi-lint openapi/v2.yaml' exit=0 (0 errors)" --fence 14
drip --profile codex-w2 done SHIP-3 --fence 14
```

Now a third harness (`antigravity-w3`) joins the same subtree, finds the prior `finding@1` via `drip search`, claims the newly unblocked `SHIP-4`, and finishes it:

```sh
drip spawn antigravity-w3 --under SHIP-1 --rights read,write,claim --depth 0 --ttl 4h --save-profile antigravity-w3

drip --profile antigravity-w3 search "bearerAuth"
# SHIP-3  [done]  Update OpenAPI schema  (finding@1)
#     Path: openapi/v2.yaml (rev 9f8e7d6). Added bearerAuth securityScheme matching SHIP-2 middleware.

drip --profile antigravity-w3 claim --ready --under SHIP-1 --json   # SHIP-4, fence=25
drip --profile antigravity-w3 note SHIP-4 proof@1 "Verified middleware + OpenAPI v2 contract tests (exit 0)." --fence 25
drip --profile antigravity-w3 done SHIP-4 --fence 25
```

## 4. Verify the event log and rewind the run

Verify the full hash chain and Merkle root, and inspect `SHIP-2`'s causal history:

```sh
drip log --verify
```

```text
ok 29 events
head 14b126a396b673e36b1b57927527e62cca695de3b6d8b956227604738d0a5e23
root 259729f41c924a20a05fad90a57acec76df7e80f2d38901a6174051dbd750d41
```

```sh
drip log --node SHIP-2
```

```text
4   2026-12-27T02:36:12Z  NodeCreated    SHIP-2  p_249c6b5615ed9af5f969 (Alice (@alice))  -  01b8a89359aa2660251460916d49b68ce28293dfd1bd2492bb6ca361e6e3a707
13  2026-12-27T02:36:12Z  ClaimAcquired  SHIP-2  p_69bc6f6046280a1a5937 (claude-w1)       fence=13 until 2026-12-27T03:36:12Z  -
15  2026-12-27T02:36:12Z  BlockAppended  SHIP-2  p_69bc6f6046280a1a5937 (claude-w1)       finding@1  51c2ea59b37aeb8205218d4437b177e65b1bb7cb761c765f96620bea7ce41e50
16  2026-12-27T02:36:12Z  BlockAppended  SHIP-2  p_69bc6f6046280a1a5937 (claude-w1)       proof@1  57dcf72890b489b383a17673aba43931aaa65024b0c3061019fde3696f88906a
17  2026-12-27T02:36:12Z  NodeUpdated    SHIP-2  p_69bc6f6046280a1a5937 (claude-w1)       status=done  -
18  2026-12-27T02:36:12Z  ClaimReleased  SHIP-2  p_69bc6f6046280a1a5937 (claude-w1)       -  -
next: drip log --after 28 --node SHIP-2
```

To rewind the whole workspace to just before and just after event `13` (`ClaimAcquired` on `SHIP-2`), query `/api/v1/replay` with an authorized token in `$DRIP_TOKEN` (never paste tokens into shared logs or commits):

```sh
# List visible event marks (seq, at, kind, node)
curl -sS -H "Authorization: Bearer $DRIP_TOKEN" "http://127.0.0.1:14846/api/v1/replay?marks=50"

# Snapshot at seq 12 (before claude-w1 claimed SHIP-2)
curl -sS -H "Authorization: Bearer $DRIP_TOKEN" "http://127.0.0.1:14846/api/v1/replay?at=12&stream=SHIP"
# -> "dag": { ..., "ready": ["SHIP-2","SHIP-3"] }, "claims": []

# Snapshot at seq 13 (right after claude-w1 won the race)
curl -sS -H "Authorization: Bearer $DRIP_TOKEN" "http://127.0.0.1:14846/api/v1/replay?at=13&stream=SHIP"
# -> "root_ok": true, "dag": { ..., "ready": ["SHIP-3"] }, "claims": [{"node":"SHIP-2","holder":"p_69bc6f6046280a1a5937","fence":13,...}]
```

## Limits

- **Verified:** All commands, outputs, and HTTP replay calls above (spawning separate harness profiles, concurrent `claim` race returning exit 0 vs exit 4, atomic `claim --ready` fallback, cross-profile `finding@1` + `search` handoff, `drip log --verify`, `drip log --node`, and `GET /api/v1/replay?marks=50` + `?at=12` / `?at=13` comparing `dag.ready` and `claims`) were executed live against an isolated scratch `drip 0.5.0` server.
- **Not verified:** Launching actual Claude Code, Codex, Antigravity, or OpenCode agent processes against `drip mcp`, git worktree isolation between concurrent harnesses (drip coordinates the task graph, not filesystem write boundaries), and browser replay scrubbing (`?at=SEQ`).
- **Gotchas observed:**
  - Because `drip` does not isolate git working directories, give concurrent harnesses separate worktrees or disjoint write boundaries in the issue body before they claim parallel ready nodes.
  - When a scoped bot queries `/api/v1/replay?at=SEQ`, passing a `seq` that is outside its authorized visibility returns `404` (`not_found: event N not found; the last one is M`). Use `/api/v1/replay?marks=N` first to list the exact `seq` values visible to that credential.
  - In this example each harness closed its own issue with `drip done`; for human or coordinator review gates, set `--status in-review` and call `drip release` instead (see [Hand an issue back instead of guessing](hand-back-an-issue.md)).
