# Answer blocked agents in hc terminals from chat

An agent in an `hc` terminal that stops to ask something waits until somebody looks at that terminal. `drip bridge --hc` posts the prompt in a drip channel instead, as a permission card with **Allow once**, **Allow for session** and **Deny**. Your answer is pressed in the terminal. If you answer in the terminal, the card is cancelled.

It works for Claude Code, Codex and Antigravity (`agy`), for tool prompts, trust prompts and questions. You need `hc` and a drip server with chat.

Whoever may decide in the channel can allow commands on these machines, and can type notes to the agents there. The cards hold what the terminal shows, such as full commands and paths. Choose a channel whose members may do and see that. A bot can never decide.

## 1. Look before you start it

```sh
drip bridge --hc --channel drip --space drip --dry-run
```

This needs no token, posts nothing and presses nothing. For each blocked terminal it prints the prompt and the keys that each answer would press:

```text
t1yt antigravity Bash ENG-1
  | Requesting permission for:
  |    mkfifo /var/tmp/fifo
  |
  | Run this command?
  allow_once: 1
  allow_session: 2
  deny: 4
```

`--space NAME` keeps to one space of `hc`. Terminals whose `drip.issue` label names an issue of the channel's stream count too, in any space, so background workers are covered. Without `--space` the bridge watches every terminal.

## 2. Give it a bot

Use HQ's bot, or make one that can do no more than read and write in the stream:

```sh
drip spawn hc-bridge --stream DRIP --rights read,write --ttl 30d --save-profile hc-bridge
drip --profile hc-bridge bridge --hc --channel drip --space drip
```

The examples below use HQ's profile, `bot-drip-hq`. Always name a profile: without one the bridge acts as the machine's default profile, which may be you.

Run one bridge for all machines that `hc` is connected to. A second one that sees the same terminals would post each prompt twice.

## 3a. Linux: a systemd user unit

`~/.config/systemd/user/drip-hc-bridge.service`, beside `drip-runner.service`:

```ini
[Unit]
Description=Ask in drip chat what agents in hc terminals are blocked on

[Service]
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=/usr/bin/env drip --profile bot-drip-hq bridge --hc --channel drip --space drip
Restart=on-failure
RestartSec=10
RestartPreventExitStatus=2 6

[Install]
WantedBy=default.target
```

```sh
systemctl --user daemon-reload
systemctl --user enable --now drip-hc-bridge
journalctl --user -u drip-hc-bridge -f
```

## 3b. macOS: a launchd agent

`~/Library/LaunchAgents/dev.drip.hc-bridge.plist`, with your user name for `YOU`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.drip.hc-bridge</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/Users/YOU/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
  </dict>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/env</string><string>drip</string>
    <string>--profile</string><string>bot-drip-hq</string>
    <string>bridge</string><string>--hc</string>
    <string>--channel</string><string>drip</string>
    <string>--space</string><string>drip</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>/Users/YOU/Library/Logs/drip-hc-bridge.log</string>
  <key>StandardErrorPath</key><string>/Users/YOU/Library/Logs/drip-hc-bridge.log</string>
</dict>
</plist>
```

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.drip.hc-bridge.plist
```

## What each answer does

The card says which option of the prompt each button picks.

| You press | In the terminal |
| --- | --- |
| Allow once | The option that allows this call only |
| Allow for session | The option that allows such calls from now on. If there are several, the one that ends with the session or conversation. Some agents offer only a lasting one, such as "always allow ... from this project". If there is none, the same as Allow once |
| Deny | The option that refuses. A note is then typed to the agent |
| Allow once with a note, on a question | The option with that number or name. Any other text dismisses the question and is typed to the agent |
| Allow once without a note, on a question | The marked option, which the card names |

A note with an allowance of a tool call stays in drip.

Just before it presses a key, the bridge reads the screen again. If the prompt has changed it presses nothing and says so in the channel. If it cannot read how to allow something, the card says that, and Allow presses nothing.

Cards of workers with a `drip.issue` label link to the issue and go into its thread. Workers started with `drip-work.sh --harness claude` already ask through [their own hook](chat-and-permissions.md#workers-started-with-drip-worksh), so the bridge leaves those tool prompts alone and posts only their questions.

When the bridge stops, it cancels its open cards. After a crash, the next start does. Prompts that are still on screen are then posted again.

## When a prompt does not show up

- `hc ls` must say `blocked` for the terminal. An agent that asks in plain text at the end of a turn is `done`, not blocked.
- `drip bridge --hc --dry-run` without `--space` shows whether the space was the reason.
- The log names prompts that the server refused.

## Cancel a request yourself

`POST /api/v1/permissions/{id}/cancel`, with an optional `note`, takes back a request that still waits. Whoever asked may do it, and so may a person who could decide it. Waits end with `status: "cancelled"`, and `drip permit` exits with 2, as for a denial. After a decision it answers 409 `already_decided`.

## Checked

The bridge was run on Linux against a local drip server and real prompts of Claude Code 2.1.358, Codex and Antigravity 1.6.7: allow once, allow for session, deny with a note, a question answered by name, an answer given in the terminal, and a stop with a card open. With one card open, a decision reached the terminal in about 0.1 seconds; with several it can take a second or more each. Not run: the systemd and launchd units, terminals on another machine, and the `ctrl+x` keys of Claude Code's auto mode, which are only covered by a test with a made-up screen.
