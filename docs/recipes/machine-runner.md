# Start workers on a machine from the Run button

**You end up with** a machine that starts a coding agent on an issue when a person presses **▶ Run** on its page. `drip runner --daemon` keeps that going as a service, with a bot of its own that can touch only the streams you name. It works in any git repository and needs only `drip`, `git` and a coding agent.

See also: [Recipes](../recipes.md), [parallel worktrees](parallel-worktrees.md), `drip runner --help`.

## How it works

The button adds a `dispatch@1` block to the issue: a harness, a target machine and an optional brief. The runner holds a stream open to the server, so the machine needs no open port. For each new dispatch it does what this does:

```text
drip run KEY --as-bot NAME-KEY --worktree -- HARNESS "You are working on drip issue KEY. …"
```

So each worker has:

- a git worktree of its own, `.worktrees/KEY`, on branch `drip/KEY`
- a bot of its own that can touch only `KEY`, and is revoked when the worker ends
- the lease on the issue, renewed for as long as it runs

The runner comments on the issue: `Launched claude on my-laptop (dispatch #812)`, or that the launch failed. Workers go on when the runner stops.

| Harness | Command line |
|---|---|
| `claude` | `claude -p --permission-mode bypassPermissions --no-session-persistence` |
| `codex` | `codex exec --dangerously-bypass-approvals-and-sandbox --skip-git-repo-check` |
| `agy` | `agy -p --dangerously-skip-permissions` |
| `opencode` | `opencode run --auto` |
| `pi` | `pi -p --no-session` |

It launches a dispatch only if a **person** wrote it, it names this machine or `any`, and the issue is open, unclaimed and not a gate. It launches each one at most once, also when several runners hear it. It ignores whatever was asked while it was not running: press Run again.

**Anyone who can write to the stream as a person can start an agent on this machine, with a brief of their choice.** Nobody is there to ask, so the agent runs without permission prompts, and a worktree is no sandbox: it can do what your user can. Limit the streams it serves to people you would give a shell.

## Before you start

- The repository is cloned on the machine and has at least one commit.
- `drip` and the harness work there from a terminal, and the harness is signed in.
- `.worktrees/` is in the repository's `.gitignore`.
- Every issue you want to run has a description (`body@1`), or you write a brief when you press Run. The runner refuses an issue with neither.

## 1. Give the machine a bot

Once per machine, as yourself. Name the bot after the machine:

```sh
drip spawn my-laptop-runner --stream ENG --depth 1 \
  --rights read,write,claim,spawn_issue,spawn_bot --ttl 30d --save-profile my-laptop-runner
```

`--depth 1` lets it create the short-lived bot that each worker acts as, and those cannot create more. After 30 days the runner stops with exit status 6. Spawn a new bot then, or stop this one sooner with `drip revoke`.

`--save-profile` writes to the machine you run it on. For another machine, leave it out, and give the token that is printed to `drip login --profile NAME --url URL` there, on stdin.

## 2. Try it in a terminal

In the repository:

```sh
drip --profile my-laptop-runner runner --stream ENG --target my-laptop --once
```

Press **▶ Run** on an open issue that nobody holds, then **Launch worker**. The runner prints what it launched and where the worker's output goes, and exits. Follow the worker with:

```sh
tail -f ~/.local/state/drip/runner/ENG-7-*.log
```

Without `--target` the machine goes by its host name.

## 3. Keep it running

In the repository, on Linux and macOS alike:

```sh
drip --profile my-laptop-runner runner --stream ENG --target my-laptop --daemon
```

This writes and starts a user service: the systemd unit `~/.config/systemd/user/drip-runner.service`, or the launchd agent `~/Library/LaunchAgents/com.escherize.drip.runner.plist`. Add `--dry-run` to see the file and the commands first. The service:

- works in the repository you called it in, and in those of `--repo`
- serves the streams you named, or all of them with `--all-streams`
- acts as the profile you named, else your default one. It never holds a token, so one from `--token` or `DRIP_TOKEN` is refused
- has the `PATH` you have now. Run the command again after you install a harness somewhere new. Other variables, such as API keys, are not taken over: sign the harness in instead

There is one runner service per user, so name all its streams in one command. Running the command again replaces it, and keeps the old file as `.bak`.

| | Linux | macOS |
|---|---|---|
| Log | `journalctl --user -u drip-runner -f` | `tail -f ~/Library/Logs/drip-runner.log` |
| Keep it going while logged out | `loginctl enable-linger` | |
| Remove it | `drip runner --daemon --uninstall` | `drip runner --daemon --uninstall` |

The log says why a dispatch was skipped.

## Serve several streams

One runner can serve more than one stream. Give `--stream` again for each, and say with `--repo` where the workers of a stream are to work, if not in the repository the runner is started in:

```sh
drip --profile my-laptop-runner runner --stream ENG --stream OPS --repo OPS=$HOME/src/ops --target my-laptop
```

`--all-streams` serves every stream that the bot reaches, also those created later. `--repo` may be given once for each stream.

The bot must cover them all. Spawn it with `--stream ENG --stream OPS`, or without `--stream` for everything you can reach yourself. `/settings` also makes such a token, for one stream or for **All streams (\*)**. The issue page warns next to **▶ Run** when no live bot could start a worker on the issue.

## See workers in a terminal

With `--terminal tmux` each worker opens in a tmux session of its own, such as `drip-eng-7`; attach with `tmux attach -t drip-eng-7`. With `--terminal hc` it opens in a herdr tab. There the harness runs interactively and asks for permission as you have set it up, and comments that people write on the issue are typed to it. It holds the issue until you close it. Name a profile, because such a worker does not get a token from the runner's environment.

## Start workers with a program of your own

`--exec CMD` names a program to run in place of the built-in launcher:

```text
CMD KEY [--hc] --harness NAME [--profile NAME] [--url URL] [--prompt-file PATH]
```

`--hc` is there only with `--terminal hc`. The environment has `DRIP_DISPATCH_KEY`, `DRIP_DISPATCH_HARNESS`, `DRIP_DISPATCH_BRIEF`, `DRIP_DISPATCH_SEQ` and `DRIP_DISPATCH_TARGET`. No shell reads the brief on the way; quote it in yours. The program should start the worker and return: the runner waits for it, kills it after five minutes, and deletes the prompt file when it ends.

## When nothing starts

| The runner says | What to do |
|---|---|
| `a bot wrote it` | Press Run yourself, signed in as a person. |
| `it is for X, not for Y` | Choose `any`, or the name given to `--target`. |
| `ENG-7 is claimed` | Wait for the lease to end, or release it. |
| `ENG-7 has no description` | Describe the issue, or write a brief. |
| `there is no claude on the runner's PATH` | Install it, then run the `--daemon` command again from a terminal where it works. |
| `the worker ended with status …` | It ended within three seconds. Read its log in `~/.local/state/drip/runner/`. |
| nothing | The dispatch was added before the runner started, or is in a stream that the runner does not serve: add `--stream`, or use `--all-streams`. |
