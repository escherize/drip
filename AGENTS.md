# drip — Agent & HQ Operating Guide

This repository is **`drip`**: a first-principles causal event-log, DAG, and object-capability coordination system for people and coding agents, written **100% in Blood** (`v0.0.30`).

## Workflow & Engineering Rigor (`pstack`)

This repo uses **`pstack`** (`tommy-ca/pstack`, installed in Antigravity at `~/.gemini/config/plugins/pstack`) alongside `drip`'s own skillfile suite under `skills/`.

Core rules for every contributor and spawned agent:
1. **Foundational thinking first:** Keep the kernel minimal and physical (DAG nodes/edges, append-only Merkle event log + redactable blobs, atomic claims, typed schema blocks, attenuable object capabilities). Never weld opinionated workflow state machines into the kernel — put policy in **views** and **skills** (Bitter Lesson).
2. **Parse, Don't Validate:** Parse all external strings (CLI args, HTTP bodies, query params, tokens, keys) once at the boundary into opaque types in `drip.domain`. Internal code never accepts raw `str` for IDs, keys, or tokens.
3. **Ghosts of Departed Proofs (GDP) — Structural, Never Ceremonial:**
   - All proof witnesses (`AuthProof`, `AcyclicEdgeProof`, `HeldClaimProof`, `AttenuationProof`, `ApprovalProof`) are `linear struct` types sealed to `namespace drip.proofs`.
   - Kernel-built structs (`drip.domain` keys, `Capability`, `LogEvent`, `WorldState`, `Engine`, the `*Grant`s, ...) are `@sealed`: only their exact home namespace may write a literal, a `..` update or a struct pattern, or implement a sealed service. Elsewhere, even in another core namespace, call a constructor or read fields. `pub` fields of an owned value stay writable, so keep a field `priv` when writing it would break an invariant. `EventStore`, `Clock` and `IdGen` stay unsealed, because `store` and `server` provide their layers.
   - Every kernel mutation consumes the required linear proofs. Never bypass `drip.proofs` or replace proof consumption with boolean checks.
4. **True Object Capabilities (Zero Ambient Authority):**
   - No global "Admin" boolean, no legacy all-team hacks.
   - Every capability chains back to a root grant via `parent_cap`. Child capabilities MUST strictly attenuate (`C' <= C` in scope, rights, `max_bot_depth`, and TTL).
   - Revoking any ancestor capability or principal instantaneously invalidates all descendants.
5. **Blood Idioms (`v0.0.30`):**
   - Use `needs { ... }` / `fails { ... }` / `layer` / `provide { ... }` (Blood's native Effect-style architecture).
   - Keep `packages/core` and `packages/web` at `caps: []` (zero ambient IO).
   - No `/* */` block comments (`//` and `///` only). No `let mut` (locals are mutable until borrowed).
   - Inner loop: `blood test`. Finish gate: `blood check && blood test && blood lint && blood build`.
6. **Prove It Works:** Never declare done from "it compiles." Run unit tests, `pkg/verify` model checks, loopback HTTP/SSE tests, and real CLI + server verification against the compiled `drip` binary.
7. **Simple Unchained Commands for External Tools:** Never chain `git push`, `hc`, `gh`, `git worktree`, `drip`, `blood`, or `systemctl` commands with `&&`, `;`, or subshells (`$(...)`), and never prefix them with inline `PATH=` or `HOME=` environment assignments. Run one simple, literal, prefix-matchable command per call so approval rules generalize cleanly. Launch workers via `scripts/drip-work.sh` (see [Launching workers](#launching-workers)) rather than ad-hoc shell wrappers.
8. **Reversible Recommended Choices:** When a choice is reversible and has a clear recommendation, take it and report what you did. Only stop to ask Bryan about destructive actions (e.g., deleting files or data) or product decisions he has not made yet. While any question is open, keep executing all independent work that does not depend on the answer.
9. **No Manual Code-Review Gates:** Once the Tier 2/3 checks (`scripts/verify-smart.sh`) pass and `proof@1` is recorded, integrate and ship automatically. Never set `needs-human=true` for code review. Reserve `needs-human=true` and `kind=gate` strictly for product decisions and destructive actions.
10. **Release Order:** Push `main` first, wait for the `check` workflow to pass green on `main`, and only then create and push the release tag (`push main` → wait for `check` green → tag & push tag).

## Filing work

Split the work when you file it, before any worker starts:

- **One deliverable per issue.** If a description lists several things that could be reviewed, merged or sent back on their own, it is a milestone: file a parent issue, and one child for each (`drip new "Title" --stream DRIP --parent KEY --body - < body.md`, or all at once with `drip new --file plan.json --dry-run` first).
- **Parallel by default.** Children run at the same time unless one needs the result of another. Add a `blocks` edge only then, and not to put them in a preferred order.
- **Each child names the files it owns**, tests and verification scripts included. Two children that must edit the same file are one issue, or one blocks the other.
- **Dispatch children, never the milestone.** Each gets its own worker, branch, proof and review. The parent closes once all of them have.

A bundle that is already being built is finished as it is; split the next one.

## Launching workers

An HQ or any other session that hands an issue to a worker MUST start it with:

```sh
scripts/drip-work.sh KEY --hc --harness claude|codex|agy --profile bot-drip-hq
```

- **Never run a raw `hc run ... claude` (or `codex`, `agy`).** That worker gets no token of its own, so its `drip` calls fall back to the saved default profile, which is the person's login. `drip-work.sh` goes through `drip run --as-bot`, which gives the worker a leaf bot limited to its issue and revokes it at the end.
- **HQ has its own bot too.** `--profile bot-drip-hq` mints workers under HQ's bot and not under the person. Bryan creates it once, with his own login: `drip spawn drip-hq --stream DRIP --depth 1 --rights read,write,claim,spawn_issue,spawn_bot --save-profile bot-drip-hq`. HQ passes `--profile bot-drip-hq` to its own `drip` calls as well. The person's login is for review and gates; a bot can never approve a gate.
- **Describe the issue first.** The launcher reads the issue and refuses (exit 2) one without a `body@1` description. `--allow-empty-body` overrides that, for an issue whose title says it all.
- **Send multi-line Markdown from a file or stdin, never as `"...\n..."`.** In double quotes the shell leaves `\n` as two characters, and `drip new --body` and `drip note` refuse such text (exit 2). Use:

  ```sh
  drip new "Title" --stream DRIP --body - < body.md
  drip note KEY body@1 - < body.md
  scripts/drip-work.sh KEY --hc --harness claude --profile bot-drip-hq --prompt-file brief.md
  ```

## Workspace Layout

- `packages/core` — Pure Blood kernel (`caps: []`): domain types, OCap lattice, linear GDP proofs, Merkle event log, DAG projection (`pkg/graph`), view evaluator, and `pkg/verify` model checks.
- `packages/store` — Persistent SQLite WAL + content-addressed blob store (`pkg/sql` + `pkg/sql/sqlite`).
- `packages/web` — Pure Blood HTML/SVG/CSS UI (`caps: []`): landing page, Linear-like Board/List/Detail views, interactive Sugiyama-layered DAG view, live Delegation Tree, control room, gate pages, replay scrubber, user-written views, and Event Log viewer.
- `packages/server` — Multi-user HTTP/1.1 + SSE server (`pkg/http`), JSON API, OCap auth, invite links, gates, replay, the live pulse stream, and loopback integration tests.
- `packages/cli` — Native `drip` binary: server runner (`drip up` / `drip serve`), agent/human CLI client, ASCII DAG renderer, MCP server (`drip mcp`), and bundled skills (`drip skill`).
- `skills/` — Minimal bundled entry skill (`skills/drip/SKILL.md`); CLI `--help`, `drip status --json`, and `--json-errors` hints carry the rest. Workers leave `packages/cli/src/skills_embed.blood` untouched; run `scripts/sync-embeds.sh` once at integration/merge time (tests compare them byte for byte).
- `docs/skill.md`, `docs/llms-full.txt`, `docs/SETUP.md`, `docs/MCP.md`, `docs/recipes.md` and `docs/recipes/*.md` — Any running server and the exported site also serve these, at the same path below the root. Workers leave `packages/web/src/agent_docs_embed.blood` and `docs/index.html` untouched; run `scripts/sync-embeds.sh` once at integration/merge time (a test compares them byte for byte, and another checks that the HTTP table in `docs/llms-full.txt` names every `/api/` route).
