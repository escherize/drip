# drip

drip is a causal work tracker for people and coding agents. Model a goal as a graph of verifiable work, claim a node before editing, and give each worker a credential bounded to its assignment. Keep the evidence with the issue so the next person or agent can pick up where you left off.

## Thesis

The Bitter Lesson favors coordination primitives that stay useful as agents improve. In drip, the kernel owns causal edges, exclusive leases, typed evidence, and delegated authority. Teams put their review queues, workflow labels, and playbooks in views and skills.

- **Blood v0.0.22** provides typed boundaries and effect interfaces. Core and web hold zero ambient I/O capabilities.
- **Object capabilities** bind authority to a principal, scope, rights, lifetime, and delegation depth. A worker can receive access to one issue subtree. Every authorization checks the live grant chain, so revoking an ancestor disables its descendants.
- **Linear Ghosts of Departed Proofs** make kernel mutations consume sealed witnesses for authorization, acyclicity, lease ownership, attenuation, or a person's approval as required by the operation.
- **A semi-immutable Merkle event log** preserves causal history. The log commits to payload hashes, with bytes stored in a content-addressed blob store. Redaction replaces the bytes with a tombstone and records a new event. Replay verifies the chain and reconstructs the projection.

## Architecture

```mermaid
flowchart LR
    CLI[drip CLI] --> Server[HTTP API and SSE]
    Web[Web UI] --> Server
    Server --> Core[Blood kernel]
    Core -->|proof-gated events| Log[(SQLite WAL event log)]
    Log -->|payload hashes| Blobs[(Redactable blobs)]
    Log -->|deterministic fold| State[Work DAG, claims, grants, and evidence]
    State --> Views[Board, list, DAG, and custom views]
    Views --> Server
```

`parent_of` records decomposition. `blocks` records a prerequisite, directed from the producer to the dependent. The Ready Frontier identifies work eligible for a claim. The exclusive lease settles who gets the node when two workers see it ready.

[Architecture specification](DESIGN.md) · [Why not Vercel Board?](docs/WHY_NOT_VERCEL_BOARD.md) · [skill.md](docs/skill.md) · [llms-full.txt](docs/llms-full.txt) · [Recipes](docs/recipes.md) · [Agent setup](docs/SETUP.md) · [MCP](docs/MCP.md)

## Quickstart

Send your agent:

```
Read https://escherize.com/drip/skill.md and run drip status --json, then teach me what drip can do and help me set it up for how I work.
```

Or try the [v0.6.1 release](https://github.com/escherize/drip/releases/tag/v0.6.1) yourself, with sample work loaded (Linux x86_64, glibc 2.38 or later):

```sh
curl -fsSL https://github.com/escherize/drip/releases/download/v0.6.1/drip-v0.6.1-linux-x86_64.tar.gz | tar -xz
cd drip-v0.6.1-linux-x86_64 && ./drip up --demo
```

The first start prints a root token once, along with the address to sign in at. On older distributions, such as Ubuntu 22.04 (glibc 2.35) and Debian 12 (glibc 2.36), and on other platforms, [build from source](#build-from-source).

### First commands

The agent setup installs `drip` on your `PATH` and signs you in. If you ran the release by hand, use `./drip` from a second terminal in the same directory, with `DRIP_TOKEN` set to the root token.

Create a stream (a project), add an issue, and inspect the graph:

```sh
drip stream DRIP "Core"
drip new "Verify the importer against a representative fixture" --stream DRIP
drip dag DRIP
```

`ls`, `new`, and `dag` need no stream when the workspace has only one, or when your profile has a default: `drip login --stream DRIP` saves one at sign-in, and `drip stream --default DRIP` changes it. Run `drip -h` for every command on one screen.

Use the issue ID returned by `drip new` in the delegation command. This example assumes DRIP-1:

```sh
drip spawn worker-1 --under DRIP-1 --rights read,write,claim --depth 0 --ttl 2h --env
```

Deliver the emitted credential privately to the worker process. `DRIP_TOKEN` wins over `DRIP_PROFILE` and any saved profile, so the worker acts as itself. It checks `drip whoami`, claims the ready node, runs the acceptance checks, and attaches findings and proof. The reviewer checks the evidence and closes the node. The coordinator retires the capability.

### Build from source

With [Blood v0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22) and Clang 16 or later:

```sh
git clone https://github.com/escherize/drip && cd drip
blood build drip.cli.main -o drip
```

## How to organize work

Four levels, from the widest to the narrowest. Each has a matching capability scope, so the way you divide the work is also the way you hand it out.

| Level | Use one per | Make it | Matching scope |
| --- | --- | --- | --- |
| Workspace | team: one server, one database, one event log | `drip up` | `*` |
| Stream | repository, product or domain | `drip stream CORE "Core"` | `stream:CORE` |
| Milestone | release or initiative: a root issue labelled `kind=milestone` | `drip new "Ship v1.0" --milestone` | `subtree:CORE-1` |
| Issue | unit that one worker can claim, finish and prove | `drip new "Write the importer" --parent CORE-1` | `subtree:CORE-2` |

**Milestone or new stream?** Add a milestone when the work ends and belongs to a stream you already have: a release, a migration, a launch. Add a stream when the work has no end date and its own repository, product or audience. Do not make a stream per release, per sprint or per agent. Progress adds up below a milestone, and a parent and its children always share a stream. A `blocks` link may cross streams, so a website launch can wait for an API release.

```sh
drip spawn planner --stream CORE --rights read,write,claim,spawn_issue,spawn_bot --depth 1 --ttl 8h --env
drip spawn worker-1 --under CORE-2 --ttl 2h --env
```

The planner runs one stream. The worker reaches one issue and whatever is below it. Without `--stream` or `--under` a bot gets your own scope, which for the root token is `*`, so always name one.

## Watch and steer

All of it needs only the server and a browser, and each reader sees only what their scope allows.

- **Control room** (`/control`, or press `g` then `c`). What needs a person, most urgent first: gates to decide, leases about to end without a recent renewal, and proven work in review that nobody holds. Each gate shows its evidence with **Approve** and **Reject** beside it. Then come the active workers, plus Ready next and Recently finished.
- **Away digest**, at the top of the control room. It counts what was finished in the last 1h, 6h, 24h or 7d. Press **Mark caught up** when you leave, and **Since last visit** shows what was finished after that. The browser remembers the moment, not the server.
- **Live graph** (`/s/CORE/dag`). Claimed cards pulse and count down to the end of their lease. When an issue closes, a ripple runs along its edges to the work it unlocked. The page follows the server without reloading.
- **Critical path**. The button on the graph lights the longest chain of open issues that wait for each other, and the inspector says how many open issues each one holds up. It counts issues, not hours: drip has no estimates.
- **Plan on the graph**. With the right to write, select an issue and use **Plan** in the inspector to add a child, a blocker or a blocked issue, or to remove a link, with Undo. An issue's own page adds links in either direction: `From` or `To`.
- **Live delegation tree** (`/agents`). New bots appear under whoever spawned them, with the issues they hold. Point at a revoke button to see everything that would end with it. "Working now" keeps only the branches that hold a lease.
- **Replay**. Press **Replay** on the graph, an issue's page, the agents page or a saved view, then drag, step, or play it at 1, 4 or 16 events a second. On a graph or an issue the bar steps only over the events that touched it, and cards glide from one moment to the next. Nothing moves if your system asks for reduced motion. The bar shows the Merkle root of each moment and whether the log reaches it. `?at=` takes an event number or an RFC 3339 time, so a moment is a link: `/s/CORE/dag?at=120`.

## Plan, search and show your work

```sh
drip plan preview --file plan.json            # draw a JSON plan and its critical path; needs no server
drip dag CORE --critical                      # mark the critical path, and what each issue unblocks
drip search "importer last line"              # titles, labels and notes, best match first
drip attach-file CORE-2 shot.png --alt "The import screen" --fence 118
```

**Search** ranks with BM25F, written in Blood inside the binary, so there is no index to run. It sees only issues the caller may read, and an issue key finds that issue first. In the browser, press Cmd+K or Ctrl+K: results appear as you type, and the last word may be unfinished. Agents have the `drip_search` tool, and HTTP clients `GET /api/v1/search?q=WORDS`.

**Attachments** are png, jpg, webp, gif, txt, log, md or json files of up to 5 MiB. Attach one with `drip attach-file`, the form on an issue's page, or `POST /api/v1/nodes/{key}/attachments`. The file is stored once under its BLAKE3 hash and served from the same origin at `/blobs/{hash}`, only to those who may read an issue that has it. `drip show KEY` prints the payload hash of the `attachment@1` block. Redact that with `drip log --redact HASH`, and once no other block refers to the file, its bytes are deleted.

**Cards.** The web UI reads four kinds of note and puts the verdict first. The text is plain Markdown and stays below in full. The server checks none of it, so a card shows what its author claims.

| Block | Start it with | The card opens on |
| --- | --- | --- |
| `proof@1` | The commit, then each check with its result: `` `make test`: 212 passed, 0 failed `` | Commit, test count, and a verdict for each `blood`, `cargo`, `go`, `npm test` or `verify-*` check |
| `finding@1` | The severity: `P1: the importer drops the last line`. Say "Decision needed" if it is | Severity, and whether it needs a decision |
| `decision@1` | The call in one sentence, then a line that starts with `Why:` | The call, above the reasons |
| `handoff@1` | `Done:`, `Next:` and `Watch out:`, each on a line of its own | Those three parts |

## Ask a person first

A gate is an issue that only a person's decision closes. Bots can ask, look and check, but the kernel refuses a bot's decision however it is sent. Whatever the gate blocks waits: until a person approves, no bot can claim or close it, or anything further down the line. A person still can.

```sh
drip new "Deploy to production" --parent CORE-1                                                  # CORE-3
drip new "Deploy to production?" --parent CORE-1 --label kind=gate --body "Staging is green."   # CORE-4
drip link CORE-4 CORE-3               # the deploy waits for the gate
drip gate                             # what awaits a decision
drip gate CORE-4                      # the evidence
drip gate CORE-4 --approve --comment "Tested on staging"
drip gate CORE-4 --check && ./deploy.sh
```

People can also decide on the gate's page, from a phone if they like, or in the control room. A decision counts for the version that was read: if the evidence changed meanwhile, nothing is decided. `--check` exits 0 only while an approval stands, so run it right before acting.

## Connect an agent over MCP

`drip mcp` serves drip to any MCP client over stdin and stdout, with the credential of a saved profile:

```sh
claude mcp add drip -- drip mcp --profile worker-1
```

A client sees at most 18 tools, and only those its rights allow: search, claiming, notes and proof, spawning and revoking bots, creating issues, and asking for approval. [docs/MCP.md](docs/MCP.md) covers Claude Code, Codex, Antigravity and Cursor, and how a planner hands a profile to a worker.

## Views

Use the built-in board or list for triage, the DAG to trace blocked work (with `kind=milestone` release roots/gates, collapsible subtrees, `drip dag --depth N`, and `drip dag --milestones`), the agents view to inspect delegation, and the log to follow events. A saved ViewSpec can show one subtree, group by your status labels, or filter by a schema such as `proof@1`. Run it with `drip view <slug>` or open it in the web UI.

## Hosting and Sign-In

For a persistent user service on Linux, run `scripts/install-systemd.sh --dry-run` to inspect the generated `systemd` unit. Human web sign-in supports capability tokens by default, plus optional GitHub OAuth (`DRIP_GITHUB_CLIENT_ID`, `DRIP_GITHUB_CLIENT_SECRET`, explicit `DRIP_GITHUB_MAP`, and a dedicated revocable `DRIP_AUTH_ROOT_TOKEN`) and Tailscale Serve (`DRIP_TRUST_TAILSCALE=1` on isolated loopback hosts that do not run untrusted local bots).

## Skills

| Skill | Use it to |
| --- | --- |
| [drip](skills/drip/SKILL.md) | Navigate, claim, record evidence, and handle credentials. |
| [drip-coordinator](skills/drip-coordinator/SKILL.md) | Decompose goals, delegate ready units, and review submissions. |
| [drip-worker](skills/drip-worker/SKILL.md) | Execute a bounded assignment and hand it off. |
| [drip-pstack](skills/drip-pstack/SKILL.md) | Run pstack playbooks and preserve their verification verdicts. |
| [drip-views](skills/drip-views/SKILL.md) | Write declarative views and workflow conventions. |
| [drip-verify](skills/drip-verify/SKILL.md) | Check models, replay the log, and exercise live multi-actor behavior. |
