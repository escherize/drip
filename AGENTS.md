# drip — Agent & HQ Operating Guide

This repository is **`drip`**: a first-principles causal event-log, DAG, and object-capability coordination system for people and coding agents, written **100% in Blood** (`v0.0.22`).

## Workflow & Engineering Rigor (`pstack`)

This repo uses **`pstack`** (`tommy-ca/pstack`, installed in Antigravity at `~/.gemini/config/plugins/pstack`) alongside `drip`'s own skillfile suite under `skills/`.

Core rules for every contributor and spawned agent:
1. **Foundational thinking first:** Keep the kernel minimal and physical (DAG nodes/edges, append-only Merkle event log + redactable blobs, atomic claims, typed schema blocks, attenuable object capabilities). Never weld opinionated workflow state machines into the kernel — put policy in **views** and **skills** (Bitter Lesson).
2. **Parse, Don't Validate:** Parse all external strings (CLI args, HTTP bodies, query params, tokens, keys) once at the boundary into opaque types in `drip.domain`. Internal code never accepts raw `str` for IDs, keys, or tokens.
3. **Ghosts of Departed Proofs (GDP) — Structural, Never Ceremonial:**
   - All proof witnesses (`AuthProof`, `AcyclicEdgeProof`, `HeldClaimProof`, `AttenuationProof`, `ApprovalProof`) are `linear struct` types sealed to `namespace drip.proofs`.
   - Every kernel mutation consumes the required linear proofs. Never bypass `drip.proofs` or replace proof consumption with boolean checks.
4. **True Object Capabilities (Zero Ambient Authority):**
   - No global "Admin" boolean, no legacy all-team hacks.
   - Every capability chains back to a root grant via `parent_cap`. Child capabilities MUST strictly attenuate (`C' <= C` in scope, rights, `max_bot_depth`, and TTL).
   - Revoking any ancestor capability or principal instantaneously invalidates all descendants.
5. **Blood Idioms (`v0.0.22`):**
   - Use `needs { ... }` / `fails { ... }` / `layer` / `provide { ... }` (Blood's native Effect-style architecture).
   - Keep `packages/core` and `packages/web` at `caps: []` (zero ambient IO).
   - No `/* */` block comments (`//` and `///` only). No `let mut` (locals are mutable until borrowed).
   - Inner loop: `blood test`. Finish gate: `blood check && blood test && blood lint && blood build`.
6. **Prove It Works:** Never declare done from "it compiles." Run unit tests, `pkg/verify` model checks, loopback HTTP/SSE tests, and real CLI + server verification against the compiled `drip` binary.
7. **Simple Unchained Commands for External Tools:** Never chain `git push`, `hc`, `gh`, or `git worktree` commands with `&&`, `;`, or subshells (`$(...)`). Run each external command as its own simple, literal, prefix-matchable invocation so approval rules generalize cleanly.

## Workspace Layout

- `packages/core` — Pure Blood kernel (`caps: []`): domain types, OCap lattice, linear GDP proofs, Merkle event log, DAG projection (`pkg/graph`), view evaluator, and `pkg/verify` model checks.
- `packages/store` — Persistent SQLite WAL + content-addressed blob store (`pkg/sql` + `pkg/sql/sqlite`).
- `packages/web` — Pure Blood HTML/SVG/CSS UI (`caps: []`): landing page, Linear-like Board/List/Detail views, interactive Sugiyama-layered DAG view, live Delegation Tree, control room, gate pages, replay scrubber, user-written views, and Event Log viewer.
- `packages/server` — Multi-user HTTP/1.1 + SSE server (`pkg/http`), JSON API, OCap auth, invite links, gates, replay, the live pulse stream, and loopback integration tests.
- `packages/cli` — Native `drip` binary: server runner (`drip up` / `drip serve`), agent/human CLI client, ASCII DAG renderer, MCP server (`drip mcp`), and bundled skills (`drip skill`).
- `skills/` — Full skillfile suite (`drip`, `drip-coordinator`, `drip-worker`, `drip-pstack`, `drip-views`, `drip-verify`). After editing one, copy it into `packages/cli/src/skills_embed.blood`: tests compare the two byte for byte.
- `docs/skill.md`, `docs/llms-full.txt`, `docs/SETUP.md`, `docs/MCP.md`, `docs/recipes.md` and `docs/recipes/*.md` — Any running server and the exported site also serve these, at the same path below the root. After editing one, copy it into `packages/web/src/agent_docs_embed.blood`: a test compares them byte for byte. Another checks that the HTTP table in `docs/llms-full.txt` names every `/api/` route.
