---
name: drip-coordinator
description: Run a drip project from /hq, maintain the Ready Frontier, delegate bounded work, and review evidence before closing nodes.
---

# Coordinate from /hq

Use [drip](../drip/SKILL.md) for the CLI contract and [drip-worker](../drip-worker/SKILL.md) for the worker handoff.

## Build the issue DAG

- Put the outcome and acceptance checks on the root. Mark structural release roots and release gates with `--milestone` (`kind=milestone`); rollups count `parent_of` descendants on roots and incoming `blocks` prerequisites on childless gates. Give each child a deliverable, a write boundary, a verification command or procedure, and an expected result.
- Use `parent_of` from goal to unit (`drip new TITLE --parent GOAL`). Use `blocks` from prerequisite to dependent (`drip link PREREQUISITE DEPENDENT`) only where the dependent needs that result. Decomposition alone establishes no execution order. A `blocks` link into a scoped worker's subtree shows that worker the key of the outside issue, but no title or text. The worker's issue is not `[READY]` while the outside one is open.
- Check for a return path from destination to source before adding an edge. On cycle rejection, reread the graph and correct the dependency or split the unit. Preserve any already-created node and inspect its edges before retrying.
- Record cross-unit choices as `decision@1` and make the relevant context available on each delegated node. Give concurrent units separate write boundaries and worktrees where needed.

Write a goal with several units as one JSON plan. Check it with `drip new --file PLAN --dry-run`, then create it with `drip new --file PLAN --idem KEY` (`-` reads stdin). Issues, parents, and links are validated together, and a cycle is refused before anything is written.

For example, DRIP-40 can parent DRIP-41 (publish fixture) and DRIP-42 (verify importer), while DRIP-41 blocks DRIP-42. Put the fixture ID and evidence on DRIP-42 before dispatch.

## Dispatch the Ready Frontier

Use `drip dag` (or `drip dag --milestones` / `--depth 0` for high-level progress) to check eligible open nodes with satisfied prerequisites and no live claim. Apply team conventions for review and parking on top. Refresh after claims, acceptance decisions, dependency changes, and lease expiry. A ready snapshot reserves nothing. You can leave unfenced `comment@1` or `decision@1` steering notes on a claimed issue without revoking the worker's lease.

Between dispatches, run `drip inbox --wait 10m --after CURSOR` with the cursor of the last answer: it returns when a worker mentions you, comments on work you created or sets it to `in-review`, or when an issue becomes ready. To follow one node, use `drip wait KEY --after SEQ --timeout 10m`, then `drip show KEY --after SEQ` for only its new blocks. Each answer ends with a `next:` line to copy. For a pool of interchangeable workers, scope them to a common parent and let each take its next node with `drip claim --ready --under KEY --wait 10m`. Pass long acceptance criteria to `drip new TITLE --parent GOAL --body -` on stdin.

From the authorized coordinator identity, mint a leaf capability for DRIP-42:

```sh
drip spawn worker-42 --under DRIP-42 --rights read,write,claim,spawn_issue --depth 0 --ttl 2h --env
```

Omit `spawn_issue` when the assignment needs no child issues. This issues a drip identity and credential. Before launching, confirm the grant with `drip whoami --check DRIP-42 --cap CAP_ID`, which explains what that capability may do there. Launch the worker with the host's agent runner and inject the credential privately. Keep `--env` output out of captured logs and shell traces. Record the principal and capability IDs, issue, and expiry in the dispatch record. Reconcile an ambiguous spawn before retrying.

Give the worker its issue, approved paths, base revision, prerequisite evidence, acceptance checks, and review handoff. Include any context its subtree cannot read.

## Review and retire

1. Take released `status=in-review` nodes into review. `drip inbox` lists those you created under `review`; `drip ls --status in-review` lists all. Compare the deliverable to the issue criteria at the submitted revision. Examine the proof's actual exits and output. Rerun decisive checks where possible.
2. Record acceptance or specific rework as `decision@1`. For rework, return the unit to the team's eligible status with the missing behavior or evidence. Close accepted work via an authorized reviewer. `drip done` needs a held lease: once the worker has released, run `drip claim KEY`, then `drip done KEY --fence N` with the fence it printed.
3. Retire finished workers. Confirm their final blocks and release, revoke the worker capability with `drip revoke cap_...`, and remove the credential from the runner. Check descendant access when revoking a delegating worker. If a worker vanishes, revoke promptly and reconcile any outstanding lease before redispatching.
   `drip agents` hides expired capabilities; `drip agents --all` shows them.
4. Refresh downstream readiness after accepted completion. Close the goal only after checking the integrated outcome.
5. On the server's machine, take a verified copy before risky changes and at each release: `drip backup DEST --db PATH`. Check it later with `drip log --verify --db DEST`.
