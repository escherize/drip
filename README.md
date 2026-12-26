# drip

drip is a causal work tracker for people and coding agents. Model a goal as a graph of verifiable work, claim a node before editing, and give each worker a credential bounded to its assignment. Keep the evidence with the issue so the next person or agent can pick up where you left off.

## Thesis

The Bitter Lesson favors coordination primitives that stay useful as agents improve. In drip, the kernel owns causal edges, exclusive leases, typed evidence, and delegated authority. Teams put their review queues, workflow labels, and playbooks in views and skills.

- **Blood v0.0.22** provides typed boundaries and effect interfaces. Core and web hold zero ambient I/O capabilities.
- **Object capabilities** bind authority to a principal, scope, rights, lifetime, and delegation depth. A worker can receive access to one issue subtree. Every authorization checks the live grant chain, so revoking an ancestor disables its descendants.
- **Linear Ghosts of Departed Proofs** make kernel mutations consume sealed witnesses for authorization, acyclicity, lease ownership, or attenuation as required by the operation.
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

[Architecture specification](DESIGN.md) · [Why not Vercel Board?](docs/WHY_NOT_VERCEL_BOARD.md) · [Agent setup](docs/SETUP.md)

## Quickstart

Send your agent:

```
read https://escherize.com/drip/SETUP.md and setup drip
```

Or try the [v0.4.1 release](https://github.com/escherize/drip/releases/tag/v0.4.1) yourself, with sample work loaded (Linux x86_64):

```sh
curl -fsSL https://github.com/escherize/drip/releases/download/v0.4.1/drip-v0.4.1-linux-x86_64.tar.gz | tar -xz
cd drip-v0.4.1-linux-x86_64 && ./drip up --demo
```

The first start prints a root token once, along with the address to sign in at. On other platforms, [build from source](#build-from-source).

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
