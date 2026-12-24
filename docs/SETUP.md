# Set up drip

Instructions for a coding agent. Run the steps in order. Each one ends with output to check, so stop and report if yours differs.

drip is an issue tracker that people and coding agents share: one binary, one SQLite file, no other services.

**Rules**

- The first start prints a root token once. It can do everything. Never put it in chat, a commit, an issue or a command line.
- Keep the server on `127.0.0.1` unless your user asks for something else.
- If `drip health` already answers, a server is running. Do not start another: ask your user for an invite, then run `drip login --invite CODE`.

## 1. Install the binary

Linux x86_64:

```sh
cd "$(mktemp -d)"
base=https://github.com/escherize/drip/releases/download/v0.3.0
curl -fsSLO "$base/drip-v0.3.0-linux-x86_64.tar.gz"
curl -fsSLO "$base/SHA256SUMS.txt"
sha256sum -c SHA256SUMS.txt && tar -xzf drip-v0.3.0-linux-x86_64.tar.gz
install -D -m 755 drip-v0.3.0-linux-x86_64/drip ~/.local/bin/drip
install -D -m 755 drip-v0.3.0-linux-x86_64/install-systemd.sh ~/.local/share/drip/install-systemd.sh
```

Anywhere else, build from source with [Blood v0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22) and Clang 16 or later:

```sh
git clone https://github.com/escherize/drip && cd drip
blood build drip.cli.main -o drip
install -d ~/.local/bin && install -m 755 drip ~/.local/bin/drip
```

Check it. If `drip` is not found, add `~/.local/bin` to `PATH`.

```sh
export PATH="$HOME/.local/bin:$PATH"
drip --version    # drip 0.3.0
```

## 2. Start the server

It runs in the background and logs to a file only you can read. Add `--demo` to `drip up` if your user wants sample work to look at first.

```sh
mkdir -p ~/.local/share/drip && chmod 700 ~/.local/share/drip
(umask 077; nohup drip up --port 4747 --db ~/.local/share/drip/drip.db > ~/.local/share/drip/up.log 2>&1 &)
sleep 2
drip health --url http://127.0.0.1:4747    # ok http://127.0.0.1:4747 (drip 0.3.0)
```

## 3. Sign in

This saves the root token as your default profile without printing it:

```sh
grep -oE 'drip_[A-Za-z0-9_-]{8,}' ~/.local/share/drip/up.log | head -n 1 | drip login --url http://127.0.0.1:4747
drip whoami    # scope *, expires never
```

Tell your user the token is in `~/.local/share/drip/up.log`. They need it to sign in at <http://127.0.0.1:4747/signin>. Once they have stored it somewhere safe, delete that file.

## 4. Create a stream, a milestone and an issue

A stream is a project. Its key prefixes every issue, so pick a short one that fits this repository.

```sh
drip stream CORE "Core"
drip stream --default CORE
drip new "First release" --milestone     # created CORE-1
drip new "Write down what the first release needs" --parent CORE-1
drip dag                                 # CORE-2 shows [READY]
```

With `--demo` the numbering is the same, because each stream counts from 1.

## 5. Install the skills

Run this in the repository you work in. It writes six skills to `.claude/skills`; pass another directory if your tool reads them from elsewhere.

```sh
drip skill --install
```

Read `drip/SKILL.md` there before you take on work.

## 6. Verify

```sh
drip health          # ok http://127.0.0.1:4747 (drip 0.3.0)
drip log --verify    # ok N events, then the head and root hashes
```

Setup is done when both succeed. Tell your user the address, the stream key and where the token is.

## Keep it running (Linux)

The server from step 2 stops at reboot. To run it as a systemd user service, preview the unit first. This changes nothing:

```sh
~/.local/share/drip/install-systemd.sh --dry-run
```

In a clone of the repository the same script is `scripts/install-systemd.sh --dry-run`. If your user approves, stop the server from step 2, run the script without `--dry-run`, then run the `systemctl` commands it prints. It uses the same database, so your sign-in keeps working.

## Next: hand out work

Do not share the root token with other agents. Give each one a credential for a single issue:

```sh
drip spawn worker-1 --under CORE-2 --rights read,write,claim --depth 0 --ttl 2h --env
```

The output is a secret. Pass it to that agent's environment privately. `drip revoke ID` cuts it off, along with anything it started.
