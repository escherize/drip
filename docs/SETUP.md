# Set up drip

> **Coding agent starting fresh?** Start with the concierge prompt: *"Read https://escherize.com/drip/skill.md and run drip status --json. Study how I work in this repo, show me where drip fits, and help me set it up."* That flow reads [skill.md](skill.md), inspects what is already installed and running, tailors setup to how your user works, and asks before making changes. Use this page as the step-by-step manual install reference once the user confirms.

drip is an issue tracker that people and coding agents share: one binary, one SQLite file, no other services.

**Rules**

- The first start prints a root token once. It can do everything. Never put it in chat, a commit, an issue, or a command line.
- Keep the server on `127.0.0.1` unless your user asks for something else.
- Check `drip status --json` (or `drip health`) first. If a server already answers, do not start another: ask your user for an invite, then run `drip login --invite CODE`.

## 1. Install the binary

With [Homebrew](https://brew.sh), on macOS Apple Silicon or Linux x86_64 (glibc 2.38 or later):

```sh
brew install escherize/tap/drip
drip --version
```

Then go to [step 2](#2-start-the-server-recommended-resident-user-service). Without Homebrew, use a release tarball.

Prebuilt release tarballs are published on the [GitHub releases page](https://github.com/escherize/drip/releases/latest) for **Linux x86_64** (glibc 2.38 or later; `ldd --version` prints yours) and **macOS Apple Silicon (`darwin-arm64`)**. Set `ver` to the latest release tag and verify checksums before extracting:

**Linux x86_64 (glibc ≥ 2.38):**

```sh
cd "$(mktemp -d)"
ver=vX.Y.Z   # replace with the latest release tag from https://github.com/escherize/drip/releases/latest
base="https://github.com/escherize/drip/releases/download/$ver"
curl -fsSLO "$base/drip-$ver-linux-x86_64.tar.gz"
curl -fsSLO "$base/SHA256SUMS.txt"
grep -F "drip-$ver-linux-x86_64.tar.gz" SHA256SUMS.txt | sha256sum -c - && tar -xzf "drip-$ver-linux-x86_64.tar.gz"
install -D -m 755 "drip-$ver-linux-x86_64/drip" ~/.local/bin/drip
install -D -m 755 "drip-$ver-linux-x86_64/install-systemd.sh" ~/.local/share/drip/install-systemd.sh
```

**macOS Apple Silicon (`darwin-arm64`):**

```sh
cd "$(mktemp -d)"
ver=vX.Y.Z   # replace with the latest release tag from https://github.com/escherize/drip/releases/latest
base="https://github.com/escherize/drip/releases/download/$ver"
curl -fsSLO "$base/drip-$ver-darwin-arm64.tar.gz"
curl -fsSLO "$base/SHA256SUMS.txt"
grep -F "drip-$ver-darwin-arm64.tar.gz" SHA256SUMS.txt | shasum -a 256 -c - && tar -xzf "drip-$ver-darwin-arm64.tar.gz"
install -d ~/.local/bin && install -m 755 "drip-$ver-darwin-arm64/drip" ~/.local/bin/drip
```

Anywhere else — including Intel macOS, Linux arm64, Ubuntu 22.04 (glibc 2.35), and Debian 12 (glibc 2.36) — build from source with [Blood v0.0.30](https://github.com/anomalyco/blood/releases/tag/v0.0.30) and Clang 16 or later (on arm64, Clang 18 or Apple Clang 17 or later):

```sh
git clone https://github.com/escherize/drip && cd drip
blood build drip.cli.main -o drip
install -d ~/.local/bin && install -m 755 drip ~/.local/bin/drip
```

Check it. If `drip` is not found, add `~/.local/bin` to `PATH`.

```sh
export PATH="$HOME/.local/bin:$PATH"
drip --version    # prints the installed drip version
```

## 2. Start the server (recommended: resident user service)

On Linux (`systemd --user`) and macOS (`launchd`), one command installs drip as a background user service on `~/.local/share/drip/drip.db`, pre-founds a fresh workspace without writing the root token to service logs, saves your local login profile (`0600`), starts the service, and waits until `/api/v1/health` answers. Preview first with `--dry-run` (changes nothing):

```sh
drip up --daemon --dry-run
drip up --daemon              # add --demo for sample work
drip whoami                   # scope *, expires never
```

Want zero idle RAM until your first `drip` CLI call? Install on-demand with an idle sleep timeout:

```sh
drip up --daemon --on-demand --idle-timeout 30m
```

The service stays stopped at boot (`0 MB` RAM), wakes transparently on your first local `drip` command, and goes back to sleep after `30m` with no HTTP requests, open SSE streams, or live leases.

A fresh workspace prints its root token once on stdout so your user can sign in at <http://127.0.0.1:4747/signin>. Stop and remove the service later with `drip up --daemon --uninstall` (keeps the database and profiles).

### Fallback (containers or hosts without systemd / launchd)

If no user service manager is active, run drip directly in the background and log in from the startup log:

```sh
mkdir -p ~/.local/share/drip && chmod 700 ~/.local/share/drip
(umask 077; nohup drip up --port 4747 --db ~/.local/share/drip/drip.db > ~/.local/share/drip/up.log 2>&1 &)
sleep 2
drip health --url http://127.0.0.1:4747
grep -oE 'drip_[A-Za-z0-9_-]{8,}' ~/.local/share/drip/up.log | head -n 1 | drip login --url http://127.0.0.1:4747
drip whoami
```

Once your user has stored the root token from `~/.local/share/drip/up.log`, delete that log file.

## 3. Sign in on your phone and your other machine

Nobody has to paste the root token anywhere. With [Tailscale](https://tailscale.com/download) on both machines and the phone, all signed in to the same tailnet, this takes about a minute.

**On the machine that runs drip**, preview and then run:

```sh
drip up --daemon --tailscale --dry-run
drip up --daemon --tailscale
```

This installs the service of step 2 (or updates the one you have), runs `tailscale serve --bg 4747`, and sets the server's public URL to `https://<host>.<tailnet>.ts.net`. drip itself still listens on `127.0.0.1` only, and only devices on your tailnet reach it. It ends with a QR code.

**On the phone**, scan the code with the camera, check the name on the page and press **Sign in**. The code works once, for 5 minutes, and holds no token. Anyone who opens it first is signed in as you, so an agent must not run this for its user or copy its output into chat: let your user run it in their own terminal. For a new code:

```sh
drip login --qr
```

or press **Show QR code** under **Settings**, *Sign in on your phone*, in a browser that is signed in.

**On the second machine**, use a single-use invite. Make it on the first machine:

```sh
drip invite laptop --name "Ada's laptop" --ttl 30d    # prints .../invite/inv_...
```

Then, on the second machine, pass only the code, the part from `inv_` on, with the address of the tailnet:

```sh
drip login --url https://<host>.<tailnet>.ts.net --invite inv_...
drip whoami
```

If it does not work:

- **"HTTPS is off for this tailnet"**: turn on MagicDNS and HTTPS certificates in the [Tailscale admin console](https://login.tailscale.com/admin/dns).
- **"Access denied"** on Linux: run `sudo tailscale set --operator=$USER` once.
- **"already serves"**: this machine serves something else at that address, and drip left it alone. See it with `tailscale serve status`.
- **The code's address is `127.0.0.1`**: the server has no public URL. Run `drip up --daemon --tailscale`, or set the public URL under **Settings**, *Notifications*.

Pass `--tailscale` again each time you run `drip up --daemon`, or the service forgets its public URL. To stop serving on the tailnet, run `tailscale serve --https=443 off`; `drip up --daemon --uninstall` does not. Without Tailscale, skip to step 4: other machines and phones then need an address of your own, such as an HTTPS reverse proxy.

## 4. Create a stream, a milestone and an issue

A stream is one repository, product or domain. Its key prefixes every issue, so pick a short one that fits this repository. [How to organize work](#how-to-organize-work) says when to add another.

```sh
drip stream CORE "Core"
drip stream --default CORE
drip new "First release"                 # created CORE-1
drip new "Write down what the first release needs" --parent CORE-1
drip dag                                 # CORE-2 shows [READY]
```

With `--demo` the numbering is the same, because each stream counts from 1.

## 5. Install the skills

Run this in the repository you work in. By default it writes all six skills to `.claude/skills`; pass your harness's skill directory if it reads them from elsewhere (for example `.agents/skills` or `.cursor/skills`):

```sh
drip skill --install                  # writes to .claude/skills
drip skill --install .agents/skills   # example for harnesses reading .agents/skills
```

Read `drip/SKILL.md` in that directory before you take on work.

## 6. Verify

```sh
drip status --json   # reachable: true, authenticated: true, workspace streams populated
drip health          # ok http://127.0.0.1:4747 (drip ...)
drip log --verify    # ok N events, then the head and root hashes
```

Setup is done when all three succeed. Tell your user the address, the stream key and where the token is.

## Keep it running at boot (Linux)

`drip up --daemon` starts on login automatically. To keep it running while logged out and start it at boot on Linux:

```sh
loginctl enable-linger
```

The standalone `scripts/install-systemd.sh --dry-run` script is still included for unit-only generation without running `systemctl`.

## How to organize work

| Level | Use one per | Make it | Matching scope |
| --- | --- | --- | --- |
| Workspace | team: one server, one database, one event log | `drip up` | `*` |
| Stream | repository, product or domain | `drip stream CORE "Core"` | `stream:CORE` |
| Milestone | release or initiative: any issue with issues below it | `drip new "Ship v1.0"`, then `--parent CORE-1` on its issues | `subtree:CORE-1` |
| Issue | unit that one worker can claim, finish and prove | `drip new "Write the importer" --parent CORE-1` | `subtree:CORE-2` |

**Milestone or new stream?** Add a milestone when the work ends and belongs to a stream you already have: a release, a migration, a launch. Add a stream when the work has no end date and its own repository, product or audience. Do not make a stream per release, per sprint or per agent. Progress adds up below a milestone, and a parent and its children always share a stream. A `blocks` link may cross streams, so a website launch can wait for an API release.

Give each agent the narrowest scope that covers its job: `--stream CORE` for a planner, `--under CORE-2` for a worker. Without either it gets your own scope, which for the root token is everything.

## Upgrade safely

Copy the database first. (When upgrading from v0.4, once a gate has been decided v0.4 can no longer open the log, so rolling back means restoring the backup copy.)

```sh
drip backup ~/drip-before-upgrade.db --db ~/.local/share/drip/drip.db    # verified, then events, bytes, head and root
```

Then stop the server, install the new binary as in step 1, start it as in step 2, and check:

```sh
drip health          # names the new version
drip log --verify    # ok N events
```

With Homebrew, the new binary comes from `brew upgrade escherize/tap/drip`. If you use the background service, run `drip up --daemon` again after every upgrade, with the same options: the service file names the versioned Homebrew path, which the upgrade removes.

Your database, tokens and profiles stay as they are. Run `drip skill --install` again in each repository (passing your harness's skill directory if not `.claude/skills`), because the skills may have changed too.

## Next: plan, search and attach

```sh
drip plan preview --file plan.json         # draw a JSON plan and its critical path; needs no server
drip dag --critical                        # mark the longest chain of open issues that wait for each other
drip search "first release"                # titles, labels and notes, best match first
drip attach-file CORE-2 shot.png --alt "What it shows"   # png, jpg, webp, gif, txt, log, md or json, up to 5 MiB
```

A claimed issue takes files only from its holder, who adds `--fence N`. Attachments live in the same database, so `drip backup` copies them too. In the browser, Cmd+K or Ctrl+K searches as you type, and the graph has a **Critical path** button.

## Next: hand out work

Do not share the root token with other agents. Give each one a credential for a single issue:

```sh
drip spawn worker-1 --under CORE-2 --rights read,write,claim --depth 0 --ttl 2h --env
```

The output is a secret. Pass it to that agent's environment privately. `drip revoke ID` cuts it off, along with anything it started.

To connect an agent through MCP instead of the command line, read [MCP.md](MCP.md). For end-to-end playbooks, see [recipes.md](recipes.md). To require independent review before an issue closes, create it with `--verify` or `--verifiers N` and run `drip verify --help`. To make work wait for a person's approval, run `drip gate --help`. To see what needs your user, who is working and what was finished while they were away, send them to <http://127.0.0.1:4747/control>.
