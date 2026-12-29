# Run parallel coding agents in isolated git worktrees

**You end up with** multiple coding harnesses (`claude`, `codex`, `agy`, or any shell command) working concurrently on ready issues in the same repository without stepping on each other's working tree or credentials, deterministic CI verification on each branch via `scripts/drip-verify-ci.sh`, and a clean merge + worktree cleanup sequence.

See also: [Recipes](../recipes.md), [Run multiple coding harnesses on one shared DAG](multi-harness-dag.md), [Enforce independent verification](independent-verification.md), `drip run --help`.

## Why `--worktree` + `--as-bot` belongs in the CLI, not the kernel

`drip`'s kernel stays pure (`caps: []`, zero git coupling): it only tracks causal issues, leases, proofs, and attenuable capabilities. `drip run --worktree` is a thin client wrapper that pairs three primitives in one invocation:

1. **Filesystem & branch isolation (`--worktree`):** creates or reuses `<repo>/.worktrees/<KEY>` on branch `drip/<KEY>`, starts `CMD` with `cwd` inside that worktree, exports `DRIP_WORKTREE` and `DRIP_BRANCH`, and prints a 1-line summary (ahead commits, dirty file count, path) on exit.
2. **Least-privilege identity (`--as-bot NAME`):** mints an ephemeral leaf capability scoped strictly to `subtree:KEY` (`max_bot_depth = 0`), injects `DRIP_TOKEN` and `DRIP_URL` (stripping `DRIP_PROFILE`), holds and renews the lease as that bot, and revokes the capability automatically when `CMD` exits.
3. **Safe cleanup (`--cleanup`):** when `CMD` exits `0` and `git status --porcelain` is empty, removes the worktree directory while **keeping branch `drip/<KEY>`** for review and merge. If uncommitted files remain, `--cleanup` refuses to delete the worktree and prints a stderr warning.

## Prerequisites

- A git repository with at least one commit and a running `drip` server (for example, `drip up --daemon`).
- A milestone with two parallel ready issues (`ENG-2`, `ENG-3`) requiring independent verification (`--verify`):

```sh
drip stream ENG "Engineering" && drip stream --default ENG
drip new "Parallel release prep" --milestone
drip new "Add rate-limit headers" --parent ENG-1 --verify --label priority=1
drip new "Add retry jitter tests" --parent ENG-1 --verify --label priority=2
drip dag ENG
```

## 1. Launch parallel workers in isolated worktrees

Run each ready issue in its own terminal (or background job) with `--as-bot` + `--worktree`:

```sh
# Worker 1 (Claude) on ENG-2 in <repo>/.worktrees/ENG-2 (branch drip/ENG-2)
drip run ENG-2 --as-bot claude-w1 --worktree --base main -- \
  claude -p 'Inspect $DRIP_NODE with `drip show`, implement and test in $DRIP_WORKTREE on $DRIP_BRANCH, commit cleanly, post proof@1 with --fence $DRIP_FENCE, and set --status in-review.'

# Worker 2 (Codex) on ENG-3 in <repo>/.worktrees/ENG-3 (branch drip/ENG-3)
drip run ENG-3 --as-bot codex-w2 --worktree --base main -- \
  codex exec 'Inspect $DRIP_NODE with `drip show`, implement and test in $DRIP_WORKTREE on $DRIP_BRANCH, commit cleanly, post proof@1 with --fence $DRIP_FENCE, and set --status in-review.'

# Worker 3 (Antigravity) or the helper launcher script
scripts/drip-work.sh ENG-4 --harness agy --base main --cleanup
```

What each worker receives in its environment:

| Variable | Value |
| --- | --- |
| `DRIP_NODE` | `ENG-2` (canonical issue key) |
| `DRIP_FENCE` | Monotonic lease fence held and auto-renewed by `drip run` |
| `DRIP_URL` / `DRIP_TOKEN` | Ephemeral `subtree:ENG-2`, `depth=0` leaf bot token (revoked on exit) |
| `DRIP_WORKTREE` | Absolute path `<repo>/.worktrees/ENG-2` (also `CMD`'s working directory) |
| `DRIP_BRANCH` | `drip/ENG-2` |

When each worker exits, `drip run` releases the lease, revokes the ephemeral bot capability, and prints one summary line to stderr:

```text
drip: warning: worktree drip/ENG-2: 2 commits ahead of main, 0 dirty files at /path/to/repo/.worktrees/ENG-2
```

Add `--json-errors` to receive the same summary as structured JSON (`{"warning":{"code":"worktree_summary","message":"..."}}`).

If a worker exits non-zero or needs another pass, re-running the exact same `drip run ENG-2 --as-bot claude-w1 --worktree -- ...` command reuses the existing worktree and branch in place.

## 2. Verify each branch independently with `scripts/drip-verify-ci.sh`

Because `ENG-2` and `ENG-3` have `verify=1`, the builder bots cannot mark them `done`. Mint a dedicated verifier bot (`--rights read,verify`) and run `scripts/drip-verify-ci.sh` to check out each `drip/$DRIP_NODE` branch and run your test command:

```sh
drip spawn ci-verifier --under ENG-1 --rights read,verify --depth 0 --ttl 8h --save-profile ci-verifier

scripts/drip-verify-ci.sh --profile ci-verifier --under ENG-1 --once --cmd '
  wt=".worktrees/${DRIP_NODE}"
  if [ -d "$wt" ]; then
    cd "$wt"
  else
    git worktree add "$wt" "drip/${DRIP_NODE}" && cd "$wt"
  fi
  blood check && blood test
'
```

For continuous verification while a pool of workers is active, swap `--once` for `--watch --interval 15`. When the verification command exits `0`, `ci-verifier` records a `PASS` verdict pinned to `--expected-seq`; once the quorum is satisfied, `drip` closes the issue automatically.

## 3. Merge verified branches and prune worktrees

Inspect which `drip/*` branches have commits ahead of `main`, merge verified ones, and clean up:

```sh
# Inspect active worktrees and ahead counts
git worktree list
for br in $(git for-each-ref --format='%(refname:short)' refs/heads/drip/); do
  printf '%s: %s commit(s) ahead of main\n' "$br" "$(git rev-list --count "main..${br}")"
done

# Fast-forward or merge verified work into main
git switch main
git merge --no-ff drip/ENG-2 -m "Merge drip/ENG-2: add rate-limit headers"
git merge --no-ff drip/ENG-3 -m "Merge drip/ENG-3: add retry jitter tests"

# Remove finished worktrees (if --cleanup was not passed) and delete merged branches
git worktree remove .worktrees/ENG-2
git worktree remove .worktrees/ENG-3
git branch -d drip/ENG-2 drip/ENG-3
```

## Notes & flags reference

- `--worktree-dir DIR`: place worktrees outside `<repo>/.worktrees` (for example, `--worktree-dir ../worktrees`).
- `--base REF`: base ref used when creating a new `drip/<KEY>` branch (default `HEAD`).
- `--cleanup`: remove `<worktree-dir>/<KEY>` on exit `0` only if `git status --porcelain` is empty; the git branch `drip/<KEY>` is always preserved.
- Add `.worktrees/` to `.gitignore` if you use the default worktree parent directory.
