# Recipes

A recipe takes one outcome and works it end to end. Each command in a recipe was run against a real drip server, and each recipe ends with what was and was not verified.

## Written

| Recipe | You end up with |
| --- | --- |
| [Gate irreversible actions on a person's approval and wait](recipes/gate-on-human-approval.md) | A `kind=gate` issue blocking an action, proof that a bot cannot claim the action or decide the gate, a human `--approve` pinned to `--expected-seq`, a `--check && ...` guard, and proof that post-approval evidence invalidates the approval. |
| [Hand an issue back instead of guessing](recipes/hand-back-an-issue.md) | A blocked worker that records `finding@1` and `handoff@1`, removes the issue from the Ready Frontier (by linking an open blocker or setting `in-review`) before `drip release`, and sees the original issue return to `[READY]` once the blocker closes. |
| [Wake a coordinator and resume after a crash](recipes/wake-a-coordinator.md) | A coordinator that sleeps on `drip inbox --after SEQ --wait` and `drip wait --ready`, persists its cursor (`cursor` and `at`), survives a restart without missing a single event, and handles lease expiry without duplicate reports. |
| [Give a contractor or sub-agent scoped, revocable access to one subtree](recipes/scoped-contractor-access.md) | A read-only leaf bot that cannot see siblings or mutate issues (exit 4), a delegating bot (`--depth 1`) that spawns an attenuated child, and a single `drip revoke` on the ancestor capability that cuts off both immediately (exit 6) and drops the child's lease. |
| [Use drip as the record for a pstack or skill-driven workflow](recipes/pstack-and-skill-workflows.md) | An offline `drip plan preview`, an idempotent `drip new --file plan.json --idem`, critical-path tracking (`drip dag --critical`), fenced `finding@1` + `attach-file` + `proof@1` evidence, `drip search` lookup, and a reviewer `decision@1` + `drip done` close. |
| [Run multiple coding harnesses on one shared DAG](recipes/multi-harness-dag.md) | Separate scoped profiles (`claude-w1`, `codex-w2`, `antigravity-w3`) sharing one milestone, an exclusive lease settling a concurrent claim race, cross-harness `finding@1` handoff, Merkle log verification (`drip log --verify`), and time-travel inspection via `/api/v1/replay?at=SEQ`. |
| [Enforce independent verification with deterministic oracles and optional review panels](recipes/independent-verification.md) | A primary deterministic CI/eval oracle (`scripts/drip-verify-ci.sh`, `--rights read,verify`) on `--verify` issues plus an optional `--verifiers N` review panel; a builder blocked from closing `--verify` issues, stripping `verify`, or forging `verdict@1`; `self_verification` and `descendant_verification` refusals; `FAIL` veto, `subject_seq` invalidation, and auto-close unblocking downstream work; and live pass drop on `drip revoke`. |
| [Review a branch by its blast radius](recipes/blast-radius-review.md) | `scripts/drip-review.sh` rating a branch `low`, `medium` or `high` by the files it touches, an independent read-only verifier that passes or fails the first two with `drip verify`, and the label `needs-human=true` on what a person has to look at. |
| [Run parallel coding agents in isolated git worktrees](recipes/parallel-worktrees.md) | Per-issue worktrees (`drip run KEY --worktree`, as a leaf bot of its own unless `--same-identity` is given), `scripts/drip-work.sh` for Claude Code / Codex / AGY / omp, deterministic CI verification via `scripts/drip-verify-ci.sh`, and clean branch merge + `--cleanup`. |
| [Start workers on a machine from the Run button](recipes/machine-runner.md) | `drip runner --stream ENG --target HOST` kept running with `--daemon` (systemd or launchd) and a scoped bot (`--depth 1`), for one stream, several (`--stream` again) or `--all-streams`, each with its own repository if you like (`--repo STREAM=PATH`), which starts a worker in its own worktree once for each `dispatch@1` that a person adds with **▶ Run**, and comments on the issue with what it launched. |
| [Move a drip server to Fly.io](recipes/fly-deploy.md) | One always-on Fly machine serving drip over HTTPS with its database on a volume, a verified `drip backup` carried over with the same `head` and `root`, and CLI profiles switched with `drip login`. The container was run locally; the `fly` commands were not. |
| [Discuss a change and ask a person before running a tool](recipes/chat-and-permissions.md) | A chat thread with replies, a diff and an issue made out of it, `drip chat watch` waking an agent on new activity, and `drip permit` holding a tool call until a person allows it, by hand or as a Claude Code `PreToolUse` hook. |
| [Route a channel to a captain and keep its threads as docs](recipes/channel-captains-and-docs.md) | A bot that answers a channel when a message names nobody (`drip chat channel set --captain`), a thread handed to another agent and back, `drip captain` running a command for each message routed to it, and a thread saved as a doc that `drip docs` and `/docs` read and change. |
| [Answer blocked agents in hc terminals from chat](recipes/hc-permission-bridge.md) | `drip bridge --hc` kept running by systemd or launchd with a scoped bot: prompts and questions of Claude Code, Codex and Antigravity become permission cards, your answer is pressed in the terminal, and a card is cancelled when you answer there. |

## Recover a worker after a crash

Run one matching issue with `drip worker --stream CORE --match team=web --once --worktree --sandbox auto --push-wip -- ./build-issue`. For a bounded batch, replace `--once` with `--max-jobs 5`. For a specific issue, use `drip run CORE-42 --sandbox bwrap --offline -- ./build-issue`.

While holding the lease, review the files to publish and save a recovery point from the worktree:

```sh
drip checkpoint CORE-42 --fence "$DRIP_FENCE" --summary "Parser handles empty input" --next-step "Run the integration tests" --push
```

The push publishes a snapshot on `origin` at `drip/wip/CORE-42` before recording `checkpoint@1`. Without `--push`, the note lists dirty paths but their contents stay local.

After a crash, wait for the old lease to expire, claim `CORE-42` again. A worker with `--push-wip` then resumes by itself. By hand, inspect `drip checkpoint CORE-42 --show` and in a clean checkout run `drip checkpoint CORE-42 --resume`. Check the restored SHA against the card and continue from **Next** with the new fence.

## Planned

| Recipe | drip already has | Missing |
| --- | --- | --- |
| Run an overnight software-factory loop | `drip claim --ready --wait`, `drip run KEY -- CMD`, `drip gate --check`, `drip revoke`, `--ttl` leases | A supervisor wrapper that spawns fresh agent sessions per claimed issue, enforces a token/cost budget, and halts on repeated failures. |
| Turn labelled issues into GitHub PRs on a loop | `drip ls --ready --label`, `drip inbox --wait`, `drip note KEY proof@1`, `drip edit --status in-review`, `drip mcp` | A webhook or polling bridge syncing PR merge/review status back to `drip done` or rework `decision@1` blocks. |
| Report weekly outcome rates and stall causes | `drip log`, `GET /api/v1/replay?marks=N`, `GET /api/v1/replay?at=SEQ`, `GET /api/v1/pulse`, saved views (`drip view --save`) | A built-in aggregation query or report command computing cycle time, rework rate, lease-expiry rate, and gate wait time across a date window. |
| Share one backlog across machines over Tailscale or OAuth | `drip up --host`, `drip invite`, `drip login --invite`, `drip backup`, GitHub OAuth (`DRIP_GITHUB_*`), Tailscale Serve (`DRIP_TRUST_TAILSCALE=1`), scoped capabilities | A live two-machine walkthrough exercising Tailscale Serve or GitHub OAuth sign-in alongside a second person's invite and bot delegation. |
