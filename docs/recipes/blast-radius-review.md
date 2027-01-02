# Review a branch by its blast radius

**You end up with** one command, `scripts/drip-review.sh`, that looks at how much a branch can break. It has an independent, read-only verifier pass or fail a small change, and leaves a risky one to a person. The drip kernel enforces the independence: the bot that built the change cannot pass it, and neither can any bot it spawned.

See also: [Recipes](../recipes.md), [independent verification](independent-verification.md), `scripts/drip-review.sh --help`.

## The three tiers

| Radius | What changed | Who decides |
|---|---|---|
| `low` | Docs, CSS, tests, or a single view or script | The verifier |
| `medium` | `packages/cli`, the rest of `packages/server`, a file that every page shares, or several views and scripts | The verifier |
| `high` | `packages/core`, `packages/store`; in any package a file named after auth, sessions, capabilities, proofs, gates, policy, migrations or schema; manifests, CI, the review scripts; any path the script does not know; more than 15 files; more than 800 changed lines | A person |

The highest tier among the files counts. Added and deleted lines both count, and a renamed file counts as both of its paths. The change is what the branch has added since it left `--base` (default `main`).

Classifying needs no server:

```sh
scripts/drip-review.sh --classify-only --base cb570ac~1 --head cb570ac
```

`--json` prints the same as one object, with `radius`, `reasons`, `files` and `lines`. `--issue KEY --dry-run` also prints the steps a review would take.

## Before you start

- The issue has the label `verify=1` (`drip new --verify`, or `drip edit KEY --label verify=1`). **A PASS then closes the issue**, merged or not.
- Its builder has added `proof@1`, set it to `in-review` and released it.
- The branch is checked out with nothing uncommitted.
- The reviewer has a profile of its own, which never works on issues:

  ```sh
  drip spawn reviewer --stream ENG --depth 1 \
    --rights read,write,spawn_bot,verify --save-profile reviewer
  ```

  Whoever spawned the builders can review as well, if it has the `verify` right and never claimed the issue or added a proof, finding, handoff or attachment to it.

## Run a review

In the worktree of the branch:

```sh
scripts/drip-review.sh --issue ENG-1 --profile reviewer
```

For `low` and `medium` it:

1. runs `scripts/verify-smart.sh`, which picks the checks for the change
2. spawns a bot with `--rights read,verify --depth 0 --ttl 30m`, limited to the issue
3. gives the issue, the diff and the repository to the first of `codex`, `agy` and `claude` that is installed and did not build the issue, in its read-only mode
4. records the answer as that bot, for the version of the issue it was shown: `drip verify ENG-1 --pass --expected-seq 12`
5. revokes the bot, also when it is interrupted

Observed output, with Codex as the verifier, and without the output of the checks:

```text
radius:   low
changed:  1 files, 2 lines, 6dcd00c86efd..e129cf602ce1
  low: README.md (docs)
checks:   passed
verdict:  PASS by p_8ad48d0e8f6862a5e3b1 on subject 12
action:   verified
```

`drip show` then has the issue as `done`, with the verifier's reasons in its `verdict@1`. It reads `0/1 passed`, because a pass stops counting when its verifier is revoked; the issue stays closed.

## When a person has to look

The issue gets the label `needs-human=true` when:

- the radius is `high`. The checks still run, but no verifier does, and no verdict is recorded
- the checks or the verifier fail it. That records a FAIL, which sends the issue back to `todo`, and adds a `finding@1` with the reasons
- the verifier gives no clear answer, or takes more than 25 minutes. No verdict is recorded

While the label is there, the script passes nothing. After looking, take it off:

```sh
drip edit ENG-1 --clear-label needs-human
```

A `high` change stays `high`, so the next review adds the label again: a person closes that issue.

| Exit status | Meaning |
|---|---|
| `0` | Classified, passed, or left to a person because of its radius or label. `action` in the `--json` output says which |
| `1` | Not passed |
| `2` | The review could not be done, for example because the issue is still claimed or changed meanwhile |

## Use your own verifier

```sh
scripts/drip-review.sh --issue ENG-1 --profile reviewer --verifier-cmd './my-verifier'
```

The command gets the instructions on stdin, the read-only bot's `DRIP_TOKEN`, and the paths of the diff and the issue in `DRIP_REVIEW_DIFF` and `DRIP_REVIEW_ISSUE`. The last line it prints must be `VERDICT: PASS` or `VERDICT: FAIL`. A PASS counts only with exit status 0.

## Limits

- It is no sandbox. The checks run the branch's own code, and a verifier command runs, with your user's access.
- It reviews only issues with `verify=1`. For more verifiers, see [independent verification](independent-verification.md).
- A branch can change the script that reviews it. Such a change is `high`, but only to an unchanged copy, so run the one of your main checkout by its full path.
