# drip

drip is a causal work tracker for people and coding agents. Model a goal as a graph of verifiable work, claim a node before editing, and give each worker a credential bounded to its assignment. Keep the evidence with the issue so the next person or agent can pick up where you left off.

**Checkout status.** This branch contains the architecture, Blood package scaffolding, and operating skills. The CLI currently prints a version banner. The quickstart, exit codes, and ViewSpec examples specify target behavior.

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

[Architecture specification](DESIGN.md)

## Quickstart

On a build with the target CLI implemented, start a local instance with `drip up`. From a second terminal with the instance's bootstrap credential, open a goal and inspect the graph:

```sh
drip issue "Verify the importer against a representative fixture"
drip dag
```

Use the issue ID returned by `drip issue` in the delegation command. This example assumes DRIP-42:

```sh
drip bot spawn worker-42 --under DRIP-42 --rights read,write,claim --depth 0 --ttl 2h --env
```

Deliver the emitted credential privately to the worker process. The worker checks `drip whoami`, claims the ready node, runs the acceptance checks, and attaches findings and proof. The reviewer checks the evidence and closes the node. The coordinator retires the capability.

## Views

Use the built-in board or list for triage, the DAG to trace blocked work, the agents view to inspect delegation, and the log to follow events. A saved ViewSpec can show one subtree, group by your status labels, or filter by a schema such as `proof@1`. Run it with `drip view run <slug>` or open it in the web UI.

## Skills

| Skill | Use it to |
| --- | --- |
| [drip](skills/drip/SKILL.md) | Navigate, claim, record evidence, and handle credentials. |
| [drip-coordinator](skills/drip-coordinator/SKILL.md) | Decompose goals, delegate ready units, and review submissions. |
| [drip-worker](skills/drip-worker/SKILL.md) | Execute a bounded assignment and hand it off. |
| [drip-pstack](skills/drip-pstack/SKILL.md) | Run pstack playbooks and preserve their verification verdicts. |
| [drip-views](skills/drip-views/SKILL.md) | Write declarative views and workflow conventions. |
| [drip-verify](skills/drip-verify/SKILL.md) | Check models, replay the log, and exercise live multi-actor behavior. |
