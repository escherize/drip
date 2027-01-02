# Channel captains and workspace docs

## Route a channel to a bot

Choose a bot that can read the channel. Set its handle as the channel captain, then check the bot's incoming messages with its saved profile.

```sh
drip chat channel set drip --captain drip-hq --title "Drip engineering"
drip chat watch drip --for-me --profile bot-drip-hq --json
```

Post from another account. The watch reads your identity once and shows chat events whose `route_to` includes your handle or display name. It skips your own messages and permission events. Omit the channel to follow all visible channels.

Use the ID of the first message in a thread to hand it to another agent. Use `none` to clear either assignment.

```sh
drip chat thread owner 42 build-bot
drip chat thread owner 42 none
drip chat channel set drip --captain none
```

## Spawn a captain from the channel page

**+ Spawn captain** in the channel's captain menu creates a bot, makes it the captain, and shows the commands that save its token and start `drip captain`. The token is shown once. The bot reaches the stream of the channel. In `#hq`, and in any other channel without a stream, it reaches the whole workspace (`*`), and a note below the commands says so. Spawn it in a stream's channel to give it less.

## Act on each message

With the captain assigned, run this in the foreground. It prints each message and needs nothing but drip.

```sh
drip captain --channel drip --profile bot-drip-hq --on-message 'printf "%s\n" "[#$DRIP_CHAT_CHANNEL thread $DRIP_CHAT_THREAD msg $DRIP_CHAT_ID] $DRIP_CHAT_AUTHOR: $DRIP_CHAT_TEXT"'
```

Replace the `printf` command with whatever hands the message to your agent. To type it into a terminal where the agent runs, use one of these on the machine with that terminal. Name a tab or pane with an agent in it, not a shell, because a shell would run the message as a command.

```sh
# herdr: replace hq with the tab ID
drip captain --channel drip --profile bot-drip-hq --on-message 'hc send hq "$DRIP_CHAT_AUTHOR: $DRIP_CHAT_TEXT"'
# tmux: replace hq with the target pane
drip captain --channel drip --profile bot-drip-hq --on-message 'tmux send-keys -t hq -l "$DRIP_CHAT_AUTHOR: $DRIP_CHAT_TEXT" && tmux send-keys -t hq Enter'
```

The command runs through `/bin/sh -c`. Keep the outer single quotes and double-quote the message variables inside the command. The thread ID is the root message ID, including for a new thread. A hook inherits the captain process environment. The profile flag selects the watcher identity.

Captain starts live. Add `--after 41` to include routed messages after ID 41, including replies. It reconnects using the latest observed ID. A separate worker delivers in order and retries a failed command every five seconds for up to 60 attempts. The reader can queue 256 more messages while the destination is busy. The queue and cursor live in memory. Use the message ID to deduplicate side effects when replaying or retrying deliveries.

## Save a discussion and maintain the doc

```sh
drip chat save-doc 42 --slug rollout --title "Rollout plan" --stream DRIP
drip docs ls --stream DRIP --q rollout
drip docs show rollout --json
drip docs write rollout --title "Rollout plan" --stream DRIP - < rollout.md
drip docs write checklist --title "Checklist" "Verify the build before release."
drip docs rm checklist
```

`docs write` creates a missing slug and replaces the title and body of an existing doc. Pass text as an argument, use `-`, or omit the text to read stdin. Use `--json` on any docs command to get the server response. The singular `drip doc` works with issue graph nodes.
