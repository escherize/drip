---
name: drip-verify
description: Verify drip with Blood checks, model checking, Merkle replay, and live multi-actor CLI and HTTP/SSE scenarios.
---

# Prove drip works

Record the revision, Blood version, fixture, exact commands, and observations in `proof@1`. Mark missing prerequisites and unrun checks explicitly. Use a disposable store and separate temporary credentials.

## Build and check the model

```sh
blood check
blood test
blood lint packages/core packages/store packages/web packages/server packages/cli
blood build drip.cli.main -o drip
```

Require executed tests and inspect their counts. Run the core suite containing the `pkg/verify` model checks — including `packages/core/src/verify_verdicts_tests.blood` (`VerdictProof` exhaustive model check covering self/descendant-verification refusal, `FAIL` veto, `subject_seq` invalidation on edit, live revocation dropping standing passes, open gate holding auto-close, and bot guard bypasses, with 6 planted mutants verified caught). Record the explored bounds and any counterexample. Cover cycle rejection over both edge types, claim exclusivity and expiry, attenuation in each dimension, transitive revocation, gates that only a person closes, independent `verify=N` verdicts, and deterministic event projection. Run the server loopback HTTP/SSE tests as part of the workspace suite.

## Exercise the compiled binary

Start `drip up` on an isolated loopback endpoint with a fresh store. Create an in-scope prerequisite and dependent plus an unrelated subtree. Capture the authorized graph and event head before each expected denial. Give each actor a distinct credential.

| Actor or scenario | Observable check |
| --- | --- |
| Human | Create issues and edges. Reject an edge that closes a cycle and confirm the graph stayed intact. |
| Read-only viewer | List visible nodes through CLI and web. Deny mutations and filter HTTP/SSE to authorized events. |
| Parent bot | Spawn a narrower child. Reject broader scope, extra rights, excessive lifetime, and nondecreasing depth. |
| Child bot | Claim a ready in-scope issue, add typed evidence, and release. Deny access outside its subtree and bot spawning at depth zero. |
| Claim race | Run eligible claims on the same node concurrently. Exactly one succeeds. After expiry and reacquisition, deny release with the old lease. |
| Revocation | Revoke the parent grant. Confirm the existing child token immediately fails on subsequent requests, including subsequent protected SSE delivery. |
| Gate | As a bot, try `drip gate KEY --approve`, `drip edit KEY --status done`, `drip claim KEY` and an `approval@1` note: each exits 4. As a person, change the evidence, then approve with the old `--expected-seq`: it exits 4. Approve the current version: `--check` exits 0 and the dependent is ready. |
| Verdict | Create a `--verifiers 3` issue. As a builder, verify `drip done`, `edit --status done`, `--clear-label verify`, lowering `verify`, forging `verdict@1`, self-verifying, and a builder-spawned child verifying all exit 4. With sibling `read,verify` verifiers, confirm `FAIL` vetoes auto-close and bounces `in-review` → `todo` (`verdict_failed` in builder inbox), a new `proof@1` invalidates prior passes (`subject_moved`), `3/3` pass on the new subject auto-closes to `done`, and `drip revoke` drops a standing pass live on an open issue. |
| MCP | Start `drip mcp --profile NAME`. Compare the 20 tools filtered by rights (including `drip_verify` for `verify` and `drip_use_gate` for `write`). Claim, submit proof and complete one issue. Spawn a worker and confirm that no answer holds its token. Revoke it: its profile is gone and its next call fails. |
| Attachment | Attach a png and fetch its `/blobs/HASH`: 200 for a reader of the issue, 404 for a bot out of its reach, 401 without a credential. An `attachment@1` note is refused. Redact the block's payload hash: the address answers 410. |
| Search | Search for a word in an issue outside a bot's subtree: the bot gets a total of 0. Redact a block: its words no longer match. |
| Critical path | Chain three issues and run `drip dag --critical`: all three are `[CRITICAL]` and the first `unblocks 2`. Close it: two are left. |
| Control room | Open `/control` with a gate awaiting. Decide it: it leaves the list without a reload. "Mark caught up" and then finish an issue: "Since last visit" shows that one. A scoped reader sees only what is in reach. |

Exercise the JSON output and exit codes from the [CLI contract](../drip/SKILL.md). Check rejected requests for absence of the requested mutation. Reconnect SSE and compare its ordered authorized events with a fresh projection. Shut down the server after collecting evidence.

## Replay the event log

Run `drip log --verify` against the server, or `drip log --verify --db PATH` against the scenario store. Record the verified event count and Merkle root. Restart on the same store, rerun verification, and compare the event head and projected state at the same log position. In the disposable fixture, redact a test payload with `drip log --redact HASH`. Verify that the blob now resolves to a tombstone, also at an earlier `?at=`, the redaction event is present, and the resulting chain and root verify.

Then check replay: `GET /api/v1/replay?at=SEQ` returns `root_ok: true` and the claims that were live at that event. The graph at `?at=SEQ` has no forms, and a scoped reader sees nothing of the past that is out of reach today.
