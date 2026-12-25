# drip: Architecture & First-Principles Specification

## 1. Thesis: Working With the Bitter Lesson

Issue trackers fail coding agents in two opposite ways:
- **Too rigid:** Hardcoding 6 workflow columns, fixed role matrices, and mandatory ceremonies fights frontier models as they become more capable of planning, decomposing work, and verifying their own output.
- **Too loose:** Plain chat logs lack atomic coordination physics (exclusive claims, causal dependencies, cycle-free work trees, bounded blast radius when bots spawn sub-bots).

**`drip` separates physics from policy:**
- **The Kernel (Physics: permanent, tiny, formally checked):**
  1. **Semi-immutable hash-chained & Merkle-committed Event Log** with a **content-addressed redactable payload store**.
  2. **Causal Work DAG** (`parent_of` tree decomposition + `blocks` dependency edges, cycle-rejected via `pkg/graph`).
  3. **Atomic Exclusive Claims / Leases** with TTLs and CAS semantics.
  4. **Extensible Typed Schema Blocks** (`comment@1`, `finding@1`, `decision@1`, `proof@1`, `handoff@1`, or any user-defined `name@version` schema).
  5. **Attenuable Object Capabilities (OCap)** for People, Bots, and Child-Bots, including **subtree-scoped capabilities** (`subtree:DRIP-42`).
  6. **Linear Ghosts of Departed Proofs (GDP)** making unauthorized mutations, cyclic edges, unheld claim releases, and privilege escalation **compile-time unrepresentable** in Blood.
- **Views & Skills (Policy: fluid, user-written, evolvable):**
  - Linear-like baked-in views (`board`, `list`, `dag`, `agents`, `log`) plus **user-written declarative views** (`ViewSpec`) that let any team or agent define custom columns, grouping labels, filters, subtree slices, and layouts.
  - A full **skillfile suite** (`skills/`) encoding workflows like `pstack`/`poteto-mode`, coordinator decomposition, bounded worker loops, and verification gates.

---

## 2. Object Capability Model (Replacing Legacy RBAC)

Every actor is a `Principal`:
- `Person`: human identity (bootstrap founder or invited teammate).
- `Bot { owner, creator, depth }`: agent identity permanently attributed to its human `owner` and its immediate `creator` (human or parent bot), at delegation depth `depth >= 1`.

**Zero ambient authority:** There is no "Admin" role or hidden superuser column on principals. Every request presents a bearer `CapToken` (or signed browser session cookie bound to a `CapId`). The server stores only `blake3(token)`.

**Which credential the CLI uses:** `--token` or `--profile`, then `DRIP_TOKEN`, then `DRIP_PROFILE`, then the saved default profile. With `DRIP_TOKEN` set, even to nothing, `DRIP_PROFILE` and the default are ignored, so a bot never acts as the person whose shell started it. A saved token is sent only to the server it was saved for.

A `Capability` carries:
- `id: CapId`, `holder: PrincipalId`, `parent_cap: Option<CapId>`
- `scope: CapScope { stream: Option<StreamKey>, subtree: Option<NodeKey> }`
- `rights: CapRights { read, write, claim, spawn_issue, spawn_bot, grant, redact, manage_views }`
- `max_bot_depth: u8`: maximum remaining delegation hops (`0` means leaf worker; cannot spawn child bots)
- `expires_at: Option<u64>`: optional Unix epoch seconds expiration
- `revoked: bool`

### Attenuation Lattice (`child <= parent`)
Minting a child capability (for an invited person, a personal bot, or a bot spawning a child-bot) is legal **if and only if**:
1. `parent` is live (not revoked, not expired, and every ancestor capability and holder up to the root is live).
2. Scope narrows monotonically:
   - If `parent.scope.stream == Some(s)`, `child.scope.stream` MUST be `Some(s)`.
   - If `parent.scope.subtree == Some(root)`, `child.scope.subtree` MUST be `Some(node)` where `node == root` or `node` is a live descendant of `root` in the current DAG.
   - If `parent.scope.subtree == None`, `child.scope.subtree` MAY be `None` or `Some(any_node_in_stream)`.
3. Rights narrow monotonically: for every right bit `r`, `child.rights[r] => parent.rights[r]`.
4. Delegation depth strictly decreases when spawning a bot: `parent.max_bot_depth > 0` and `child.max_bot_depth < parent.max_bot_depth`.
5. Expiration narrows monotonically: if `parent.expires_at == Some(t_p)`, `child.expires_at` MUST be `Some(t_c)` with `t_c <= t_p`.

### Transitive Live Revocation
Every authorization check resolves the full chain `cap -> parent_cap -> ... -> root`:
- Effective scope = narrowest scope along the chain (verified against current DAG ancestry).
- Effective rights = bitwise intersection of every link's rights.
- Revoking a person's capability or disabling a parent bot **instantaneously invalidates every descendant bot and token** without needing cascading deletes.

---

## 3. Structural Ghosts of Departed Proofs in Blood

In Blood, `linear struct` types have **compiler-sealed construction and destructuring** restricted strictly to their declaring `(package, namespace)`, and linear values **must be consumed exactly once** (`linear_not_consumed`).

`namespace drip.proofs` exports four sealed linear witnesses:

| Linear Proof Type | Minted By | Consumed By | Compile-Time Guarantee |
| --- | --- | --- | --- |
| `AuthProof` | `proofs.authorize(...)` | Every mutating engine op | No mutation can bypass live OCap chain + subtree verification |
| `AcyclicEdgeProof` | `proofs.prove_acyclic(...)` | `engine.add_edge` / `create_node` | No cycle can ever enter the `parent_of` or `blocks` DAG |
| `HeldClaimProof` | `proofs.prove_claim_held(...)` | `engine.renew_claim` / `release_claim` / `complete_node` | Only the current active lease holder can renew, release, or complete |
| `AttenuationProof` | `proofs.prove_attenuation(...)` | `engine.mint_capability` / `spawn_bot` | No principal or bot can ever escalate scope, rights, depth, or TTL |

---

## 4. Semi-Immutable Event Log & Content-Addressed Blobs

```
+-------------------------------------------------------------------+
| APPEND-ONLY EVENT LOG (SQLite `events` table)                     |
| seq | at | actor | cap_id | kind | payload_hash | prev_hash | root|
+-------------------------------------------------------------------+
                 |                               |
                 | hash-chained +                | references
                 | Merkle RootHasher             v
                 |                   +-------------------------------+
                 v                   | CONTENT-ADDRESSED BLOBS       |
       drip log --verify             | hash -> bytes | redacted_at   |
       (deterministic replay)        +-------------------------------+
                                     (scrubbable on secret leak
                                      via PayloadRedacted event!)
```

- All read state (`WorldState`: streams, principals, capabilities, nodes, DAG edges, claims, schema blocks, saved views) is a **pure deterministic fold** over the event log (`drip.state.apply_event`).
- Redacting a leaked secret replaces the blob bytes with a tombstone and appends a `PayloadRedacted` event. Payload hashes are salted per event, so each copy of a secret has its own hash and needs its own redaction. Causal order, `prev_hash` chaining, and the Merkle tree remain verifiable.

---

## 5. Baked-In Linear-Like Views & User-Written Views

The kernel stores no hardcoded Kanban enum. Nodes carry open `labels: Map<str, str>` (conventionally `status=backlog|todo|in-progress|in-review|done|cancelled`, `priority=0..4`, plus arbitrary user/agent tags). Any status is accepted, but only `done` and `cancelled` close a node, so the CLI warns on a status outside that list.

- **Baked-in views:**
  - `board`: dark instrument-panel Linear-style Kanban board
  - `list`: compact scannable issue table with filters & Ready Frontier indicator
  - `dag`: deterministic Sugiyama-layered DAG of HTML cards over laned SVG edges (dashed `parent_of` hierarchy, solid `blocks` arrows, Ready Frontier glow), with an inspector that says why each issue is in its state
  - `agents`: live People & Bots delegation tree showing every capability's scope, depth, rights, and revocation status
  - `log`: live SSE tail of the hash-chained event log + Merkle root audit bar
- **User-written views:** Saved as `ViewSaved` events (`ViewSpec` JSON: `layout`, `group_by`, `columns`, `filter`, `under_node`, `has_schema`, `sort`), rendered identically in the web UI and via `drip view <slug>`.
