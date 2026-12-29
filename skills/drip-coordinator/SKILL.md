---
name: drip-coordinator
description: Run a drip project from /control, maintain the Ready Frontier, delegate bounded work, and review evidence before closing nodes.
---

# Coordinate from /control

Use [drip](../drip/SKILL.md) for the CLI contract and [drip-worker](../drip-worker/SKILL.md) for the worker handoff.

## Organize the work

| Level | Use one per | Make it | Matching scope |
| --- | --- | --- | --- |
| Workspace | team: one server, one database, one event log | `drip up` | `*` |
| Stream | repository, product or domain | `drip stream CORE "Core"` | `stream:CORE` |
| Milestone | release or initiative: a root issue labelled `kind=milestone` | `drip new "Ship v1.0" --milestone` | `subtree:CORE-1` |
| Issue | unit that one worker can claim, finish and prove | `drip new "Write the importer" --parent CORE-1` | `subtree:CORE-2` |

**Milestone or new stream?** Add a milestone when the work ends and belongs to a stream you already have: a release, a migration, a launch. Add a stream when the work has no end date and its own repository, product or audience. Do not make a stream per release, per sprint or per agent. Progress adds up below a milestone, and a parent and its children always share a stream. A `blocks` link may cross streams, so a website launch can wait for an API release.

Scope a planner to its stream (`--stream KEY`) and a worker to its issue (`--under KEY`). A bot spawned with neither gets your own scope. Size an issue so that one worker can finish and prove it under one lease. If it needs two workers, split it.

## Build the issue DAG

- Put the outcome and acceptance checks on the root. Mark structural release roots and release gates with `--milestone` (`kind=milestone`); rollups count `parent_of` descendants on roots and incoming `blocks` prerequisites on childless gates. Give each child a deliverable, a write boundary, a verification command or procedure, and an expected result.
- Use `parent_of` from goal to unit (`drip new TITLE --parent GOAL`). Use `blocks` from prerequisite to dependent (`drip link PREREQUISITE DEPENDENT`) **only** when B genuinely needs A's output (an API, schema, fixture, or artifact). Shared files or preferred ordering are **not** reasons to add `blocks` — keep parallel work independent with separate write boundaries, worktrees, and merge-time integration instead. Decomposition alone establishes no execution order. A `blocks` link into a scoped worker's subtree shows that worker the key of the outside issue, but no title or text. The worker's issue is not `[READY]` while the outside one is open.
- Search for each unit before you create it (`drip search WORDS`), so that known work is linked and not repeated.
- Check for a return path from destination to source before adding an edge. On cycle rejection, reread the graph and correct the dependency or split the unit. Preserve any already-created node and inspect its edges before retrying.
- Record cross-unit choices as `decision@1` and make the relevant context available on each delegated node. Give concurrent units separate write boundaries and worktrees where needed.

Write a goal with several units as one JSON plan. Before dispatching any plan, run `drip plan preview --file PLAN` (needs no server), compare the critical-path length against the total issue count, and justify every link on the critical path — remove any `needs`/`blocks` edge that is only habit, shared-file caution, or preferred ordering. Check it with `drip new --file PLAN --dry-run`, then create it with `drip new --file PLAN --idem KEY` (`-` reads stdin). Issues, parents, and links are validated together, and a cycle is refused before anything is written.

For example, DRIP-40 can parent DRIP-41 (publish fixture) and DRIP-42 (verify importer), while DRIP-41 blocks DRIP-42. Put the fixture ID and evidence on DRIP-42 before dispatch.

## Dispatch the Ready Frontier

Use `drip dag` (or `drip dag --milestones` / `--depth 0` for high-level progress) to check eligible open nodes with satisfied prerequisites and no live claim. Apply team conventions for review and parking on top. Refresh after claims, acceptance decisions, dependency changes, and lease expiry. When more is ready than you have workers for, `drip dag --critical` shows what to staff first: `[CRITICAL]` marks the longest chain of open issues, and `(unblocks N)` how many wait for each. It counts issues and knows nothing of their size. A ready snapshot reserves nothing. You can leave unfenced `comment@1` or `decision@1` steering notes on a claimed issue without revoking the worker's lease.

Between dispatches, run `drip inbox --wait 10m --after CURSOR` with the cursor of the last answer: it returns when a worker mentions you, comments on work you created or sets it to `in-review`, or when an issue becomes ready. To follow one node, use `drip wait KEY --after SEQ --timeout 10m`, then `drip show KEY --after SEQ` for only its new blocks. Each answer ends with a `next:` line to copy. For a pool of interchangeable workers, scope them to a common parent and let each take its next node with `drip claim --ready --under KEY --wait 10m`. Pass long acceptance criteria to `drip new TITLE --parent GOAL --body -` on stdin.

With the `drip_...` MCP tools, call `drip_create_issue`, then `drip_spawn_worker` with `under`. The token is saved as a profile and never shown; start the worker's agent with the `mcp` entry in the answer, and call `drip_revoke_worker` when it is done. See [docs/MCP.md](https://github.com/escherize/drip/blob/main/docs/MCP.md).

**Never dispatch phantom `in-progress` work without a real bot lease:**
- Never flip an issue to `--status in-progress` under a human profile and run an untracked subagent — `/control` **Working now**, active DAG highlights, `/agents`, and independent verification (`verify=N`) all require a real scoped bot holding a live lease.
- **Default dispatch primitive (external harnesses & commands):** launch every external harness worker via `scripts/drip-work.sh KEY --harness claude|codex|agy|omp` as one simple, literal command — no inline `PATH=` / `HOME=` env assignments, `bash -c` wrappers, or chained shell commands (or wrap custom commands directly in `drip run KEY --as-bot NAME -- CMD`). This atomically mints a `subtree:KEY` (`depth=0`) leaf cap, claims/renews the lease as that bot, injects `DRIP_TOKEN`/`DRIP_NODE`/`DRIP_FENCE` (stripping `DRIP_PROFILE`), and revokes the cap on exit.
- **Sandboxed subagent rule:** when delegating to an IDE/CLI subagent whose sandbox blocks loopback access to `drip`, the coordinator itself must mint a scoped leaf bot (`drip spawn worker-KEY --under KEY --rights read,write,claim --depth 0 --ttl 2h --env`) and acquire/release the lease **with that bot's token** around the subagent's run (then post `proof@1` / `in-review` and revoke on finish) so `/control` **Working now**, `/agents`, and `?at=SEQ` replay always reflect real live worker leases and distinct principals.

Without `drip run --as-bot` or MCP, mint a leaf capability for DRIP-42 from the authorized coordinator identity:

```sh
drip spawn worker-42 --under DRIP-42 --rights read,write,claim,spawn_issue --depth 0 --ttl 2h --env
```

Omit `spawn_issue` when the assignment needs no child issues. This issues a drip identity and credential. Before launching, confirm the grant with `drip whoami --check DRIP-42 --cap CAP_ID`, which explains what that capability may do there. Launch the worker with the host's agent runner and inject the credential privately. Keep `--env` output out of captured logs and shell traces. Record the principal and capability IDs, issue, and expiry in the dispatch record. Reconcile an ambiguous spawn before retrying.

Give the worker its issue, approved paths, base revision, prerequisite evidence, acceptance checks, and review handoff. Include any context its subtree cannot read. Instruct workers **not** to regenerate or commit `docs/index.html`, `packages/web/src/agent_docs_embed.blood`, or `packages/cli/src/skills_embed.blood` — run `scripts/sync-embeds.sh` once at integration/merge time instead.

**Workspace-local temp & build hygiene (`TMPDIR`):** When launching parallel workers or Blood builds in sandboxed worktrees, instruct every worker to keep `TMPDIR`, compiler scratch files, and temporary test/build outputs strictly inside workspace-local gitignored `.blood/tmp`:

```sh
mkdir -p "$PWD/.blood/tmp" && export TMPDIR="$PWD/.blood/tmp"
```

This keeps parallel workers from exhausting `/tmp` tmpfs quota or triggering sandbox write permission prompts outside `$PWD`.

## Independent verification delegation (`verify=N`)

For work that should never be self-graded by its builder, mark the issue with `--verify` (`verify=1`), `--verifiers N` (`1..=64`), or `"verify": N` in `plan.json`:

- **Always mint verifiers as siblings from the coordinator** with `--rights read,verify --depth 0` (no `write` or `claim` needed):

  ```sh
  drip spawn verifier --under DRIP-42 --rights read,verify --depth 0 --ttl 4h --save-profile verifier
  ```

- **Descendant ban:** Any principal who claimed or authored work on an issue — and **any bot it spawns at any depth** — is structurally refused from verifying it (`self_verification` / `descendant_verification`, exit `4`). Never let a builder spawn its own reviewer.
- **3-model review panel pattern:** Create high-risk work with `--verifiers 3` and mint three independent sibling verifiers (e.g., `codex-rev`, `agy-rev`, `claude-rev` on `read,verify`). Once the builder submits `proof@1`, sets `in-review`, and releases, each verifier wakes on `verify`, inspects `drip verify KEY` (`subject` seq), and records `--pass` or `--fail --expected-seq N`.
- **Deterministic CI verifier bot:** Run `scripts/drip-verify-ci.sh --profile verifier --cmd "make test" --watch` (holding only `read,verify`, `depth=0`) to automatically stamp real `verdict@1` PASS/FAIL verdicts pinned to `subject_seq`.
- **Veto, rework, and auto-close:** Any `FAIL` vetoes auto-close, atomically bounces `in-review` → `todo` (`[READY]`), and delivers `verdict_failed` to the builder's inbox. A builder fix advances `subject_seq`, invalidating earlier passes (`0/3`) until all `N` distinct verifiers pass on the new subject and auto-close the issue to `done`. Revoking a verifier (`drip revoke cap_...`) immediately drops its standing pass on open issues.

## Leave decisions to people

Take reversible choices that have a clear recommendation and report what you did. Stop and ask a person only for destructive actions (e.g., deleting files or data) or undecided product calls. While any question or gate is open, keep dispatching and executing all independent tracks that do not depend on the answer.

Put a gate before each step that a person must approve: `drip_request_approval`, `"gate": true` in a plan, or `--label kind=gate`. Put all the evidence on it first, since a later `finding@1`, `proof@1` or edit voids an approval. Tell the person the gate's key; `drip gate` and the control room at `/control` list what awaits them. Never decide a gate with a person's credential. Whoever acts on it runs `drip gate KEY --check` or atomically consumes the single-use approval with `drip gate KEY --use --digest HEX` / `--digest-text "$SHA"` right before acting.

`/control` also shows leases about to end and proven work in review that nobody holds, and lets a person approve or reject a gate in place. Its digest says what was finished in the last 1h, 6h, 24h or 7d, or since they last pressed "Mark caught up". Write the evidence on a gate so that its first lines suffice there. `/agents` shows what each worker holds and what a revocation would end. Both follow the server live.

## Review and retire

1. Take released `status=in-review` nodes into review. `drip inbox` lists those you created under `review`; `drip ls --status in-review` lists all. Compare the deliverable to the issue criteria at the submitted revision. Examine the proof's actual exits and output, and open its attachments. The pills on a card repeat what the author wrote; they verify nothing. Rerun decisive checks where possible.
2. Record acceptance or specific rework as `decision@1`: the call in one sentence, then `Why:`. For rework, return the unit to the team's eligible status with the missing behavior or evidence. Close accepted work via an authorized reviewer. `drip done` needs a held lease: once the worker has released, run `drip claim KEY`, then `drip done KEY --fence N` with the fence it printed.
3. Retire finished workers. Confirm their final blocks and release, revoke the worker capability with `drip revoke cap_...`, and remove the credential from the runner. Check descendant access when revoking a delegating worker. If a worker vanishes, revoke promptly and reconcile any outstanding lease before redispatching.
   `drip agents` hides expired capabilities; `drip agents --all` shows them.
4. Refresh downstream readiness after accepted completion. After merging branches that touched `skills/`, `docs/`, or `packages/web/`, run `scripts/sync-embeds.sh` once at integration/merge time to regenerate `packages/cli/src/skills_embed.blood`, `packages/web/src/agent_docs_embed.blood`, and `docs/index.html`. Close the goal only after checking the integrated outcome.
5. On the server's machine, take a verified copy before risky changes and at each release: `drip backup DEST --db PATH`. Check it later with `drip log --verify --db DEST`.
