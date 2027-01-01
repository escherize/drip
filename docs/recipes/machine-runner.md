# Start workers on a machine from the Run button

**You end up with** a machine that starts a coding agent on an issue when a person presses **▶ Run** on its page. `drip runner` runs there as a service, with a bot of its own that can touch one stream only.

See also: [Recipes](../recipes.md), [parallel worktrees](parallel-worktrees.md), `drip runner --help`, `scripts/drip-work.sh --help`.

## How it works

The button adds a `dispatch@1` block to the issue: a harness (`claude`, `codex` or `agy`), a target machine and an optional brief. The runner holds a stream open to the server, so the machine needs no open port. For each new dispatch it runs

```text
scripts/drip-work.sh KEY --hc --harness NAME [--profile NAME] [--url URL] [--prompt-file PATH]
```

and comments on the issue: `Launched claude on bazzite (dispatch #812)`, or that the launch failed.

It launches a dispatch only if a **person** wrote it, it names this machine or `any`, and the issue is open, unclaimed and not a gate. It launches each one at most once, also when several runners hear it. It ignores whatever was asked while it was not running: press Run again.

**Anyone who can write to the stream as a person can start an agent on this machine, with a brief of their choice.** Limit the stream to people you would give a shell.

## Before you start

- The repository is cloned on the machine, and `drip`, `hc` and the harnesses work there from a terminal.
- herdr is running, because each worker opens in an `hc` tab.
- Every issue you want to run has a description (`body@1`). `drip-work.sh` refuses one without.

## 1. Give the machine a bot

Once per machine, as yourself. Name the bot after the machine:

```sh
drip spawn bazzite-runner --stream ENG --depth 1 \
  --rights read,write,claim,spawn_issue,spawn_bot --ttl 30d --save-profile bazzite-runner
```

`--depth 1` lets it create the short-lived bot that each worker acts as, and those cannot create more. After 30 days the runner stops with exit status 6. Spawn a new bot then, or stop this one sooner with `drip revoke`.

`--save-profile` writes to the machine you run it on. For another machine, leave it out, and give the token that is printed to `drip login --profile mac-mini-runner --url URL` there, on stdin.

## 2. Try it in a terminal

```sh
cd ~/dv/drip
drip --profile bazzite-runner runner --stream ENG --target bazzite --once
```

Press **▶ Run** on an open issue that nobody holds, then **Launch worker**. The runner prints what it launched and exits.

Always pass `--profile`. Workers in an `hc` tab do not get the runner's environment, so without it they would act as the machine's default profile, which may be you.

## 3a. Linux: a systemd user unit

`~/.config/systemd/user/drip-runner.service`:

```ini
[Unit]
Description=Start drip workers on this machine

[Service]
WorkingDirectory=%h/dv/drip
Environment=PATH=%h/.local/bin:%h/.blood/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=/usr/bin/env drip --profile bazzite-runner runner --stream ENG --target bazzite
Restart=on-failure
RestartSec=10
RestartPreventExitStatus=2 6
# Stopping the runner leaves the workers it started alone.
KillMode=process

[Install]
WantedBy=default.target
```

```sh
systemctl --user daemon-reload
systemctl --user enable --now drip-runner
journalctl --user -u drip-runner -f
```

The journal says why a dispatch was skipped. To keep the runner going while you are logged out, run `loginctl enable-linger`.

## 3b. macOS: a launchd agent

`~/Library/LaunchAgents/dev.drip.runner.plist`, with your user name for `YOU`, since launchd expands neither `~` nor `$HOME`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.drip.runner</string>
  <key>WorkingDirectory</key><string>/Users/YOU/dv/drip</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/Users/YOU/.local/bin:/Users/YOU/.blood/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
  </dict>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/env</string><string>drip</string>
    <string>--profile</string><string>mac-mini-runner</string>
    <string>runner</string>
    <string>--stream</string><string>ENG</string>
    <string>--target</string><string>mac-mini</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>AbandonProcessGroup</key><true/>
  <key>StandardOutPath</key><string>/Users/YOU/Library/Logs/drip-runner.log</string>
  <key>StandardErrorPath</key><string>/Users/YOU/Library/Logs/drip-runner.log</string>
</dict>
</plist>
```

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.drip.runner.plist
tail -f ~/Library/Logs/drip-runner.log
```

To stop it: `launchctl bootout gui/$(id -u)/dev.drip.runner`.

## Start something other than `drip-work.sh`

`--exec PATH` names another program. It gets the same arguments, and `DRIP_DISPATCH_KEY`, `DRIP_DISPATCH_HARNESS`, `DRIP_DISPATCH_BRIEF`, `DRIP_DISPATCH_SEQ` and `DRIP_DISPATCH_TARGET` in its environment. No shell reads the brief on the way; quote it in yours. The program should start the worker and return: the runner waits for it, kills it after five minutes, and deletes the prompt file when it ends.

## When nothing starts

| The runner says | What to do |
|---|---|
| `a bot wrote it` | Press Run yourself, signed in as a person. |
| `it is for X, not for Y` | Choose `any`, or the name given to `--target`. |
| `ENG-7 is claimed` | Wait for the lease to end, or release it. |
| `… ended with status 2` | The issue may have no description. The lines above say. |
| nothing | The dispatch was added before the runner started, or is in another stream. |
