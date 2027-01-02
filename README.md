# drip

drip is the harness-agnostic control plane for autonomous coding swarms: Claude Code, Codex, Antigravity, OpenCode, or any CLI agent.

1. **Causal Work Graph.** Structure releases, nested milestones, and blockers in one DAG. Agents pull the next ready task instead of colliding.
2. **Sandboxed Multi-Machine Workers.** Drain one queue across Linux, macOS, and cloud boxes with any harness. Isolate each lease with bwrap or a container, and resume from its `checkpoint@1` after a crash.
3. **Live Control Room & Time-Travel Replay.** Watch every agent live in one fast UI, and scrub the BLAKE3 Merkle log back to any moment.

Underneath: scoped, revocable Agent Passes, oracle-first verification, and human gates, in a single native Blood binary on SQLite WAL.

Everything on this page compiles, passes tests, and is model-checked in `pkg/verify` today.

[skill.md](docs/skill.md) · [Recipes](docs/recipes.md) · [llms-full.txt](docs/llms-full.txt) · [MCP](docs/MCP.md) · [Setup](docs/SETUP.md) · [DESIGN.md](DESIGN.md) · [Why not Vercel Board?](docs/WHY_NOT_VERCEL_BOARD.md)

## Start here: let your agent study how you work

Paste this into Claude Code, Codex, Antigravity, or OpenCode:

```text
Read https://escherize.com/drip/skill.md and run drip status --json. Study how I work in this repo, show me where drip fits, and help me set it up.
```

drip gives you hard primitives without forcing a rigid process. Your agent inspects your repo, harnesses, and habits read-only first, then proposes a minimal setup tailored to how you already work — changing nothing until you confirm.

### Or try the demo yourself

Prebuilt binaries are published on the [GitHub releases page](https://github.com/escherize/drip/releases/latest) for **Linux x86_64** (**glibc ≥ 2.38**: Fedora 39+, Ubuntu 24.04+, Debian 13+, Arch) and **macOS Apple Silicon (`darwin-arm64`)**:

```sh
# Homebrew, on either platform
brew install escherize/tap/drip
drip up --demo
```

Or without Homebrew:

```sh
# Install the latest release on either platform, checking SHA256SUMS.txt
curl -fsSL https://raw.githubusercontent.com/escherize/drip/main/scripts/install.sh | bash
~/.local/bin/drip up --demo
```

To pin a release, replace `| bash` with `| DRIP_VERSION=v0.10.0 bash`. Set `DRIP_INSTALL_DIR` the same way to change the destination. To run the demo from an extracted archive, choose your platform below.

```sh
# Linux x86_64 (glibc >= 2.38)
ver=v0.13.3  # or the latest tag from https://github.com/escherize/drip/releases/latest
curl -fsSL "https://github.com/escherize/drip/releases/download/$ver/drip-$ver-linux-x86_64.tar.gz" | tar -xz
cd "drip-$ver-linux-x86_64" && ./drip up --demo

# macOS Apple Silicon (darwin-arm64)
ver=v0.13.3  # or the latest tag from https://github.com/escherize/drip/releases/latest
curl -fsSL "https://github.com/escherize/drip/releases/download/$ver/drip-$ver-darwin-arm64.tar.gz" | tar -xz
cd "drip-$ver-darwin-arm64" && ./drip up --demo
```

To install drip as a resident background user service on either Linux (`systemd --user`) or macOS (`launchd`) and auto-save your local login profile in one step, run `drip up --daemon` (or `drip up --daemon --dry-run` to preview first). The first start prints a root token once and the local URL to open. On Intel macOS, Linux arm64, or older Linux distributions such as Ubuntu 22.04 (glibc 2.35) and Debian 12 (glibc 2.36), build from source.

### Build from source

Requires [Blood v0.0.30](https://github.com/anomalyco/blood/releases/tag/v0.0.30) and Clang 16+ (on arm64, Clang 18+ or Apple Clang 17+):

```sh
git clone https://github.com/escherize/drip && cd drip
blood build drip.cli.main -o drip
```

## Five problems when agents work in parallel

### 1. Runaway blast radius & sub-agent loops → Attenuable subtree capabilities + instant cascading revoke

drip has zero ambient authority and no global "admin" bit. Every bot credential chains back to a root grant and strictly attenuates (`scope`, `rights`, `max_bot_depth`, `ttl`). Scope a worker to one issue subtree with `--depth 0`, watch the live delegation tree at `/agents`, and revoke an ancestor capability to kill every descendant bot, active lease, and live SSE stream instantaneously:

```sh
drip spawn worker-1 --under PAY-12 --rights read,write,claim --depth 0 --ttl 2h --save-profile worker-1
drip agents                  # inspect live principal + capability chains (or open /agents)
drip revoke cap_...          # immediately invalidates this cap, every descendant, their leases, and SSE streams
```

### 2. Agents self-grading broken work → Independent `verify` right + sealed `VerdictProof`

Start with **independent deterministic eval/oracle bots** — CI test suites, DST/fuzz runners, benchmarks, or Playwright checks (such as `scripts/drip-verify-ci.sh`) minted with only `--rights read,verify` — as your primary, zero-hallucination separation-of-duty verifier (`--verify` sets `verify=1`). When an issue also warrants subjective design or security judgment, layer on optional cross-model LLM reviewers with `--verifiers N` (for example `--verifiers 3`: a CI/fuzz oracle plus two independent model reviewers). The kernel refuses any builder **and any bot it spawns at any depth** from verifying (`self_verification` / `descendant_verification`), and refuses early closes, stripping/lowering `verify=N`, or forging `verdict@1`. A `FAIL` vetoes auto-close and bounces `in-review` → `todo`; editing work advances `subject_seq` so prior passes go stale; reaching quorum auto-closes to `done` without ever granting verifiers `write` or `claim`; revoking a verifier drops its standing pass live:

```sh
# Primary layer: deterministic CI/eval oracle with read,verify only
drip new "Ship constant-time HMAC verifier" --parent SEC-1 --verify
drip spawn ci-oracle --under SEC-1 --rights read,verify --depth 0 --ttl 8h --save-profile ci-oracle
scripts/drip-verify-ci.sh --profile ci-oracle --under SEC-1 --once --cmd "make test"

# Optional second layer: combine the oracle with cross-model LLM reviewers (--verifiers 3)
drip new "Audit constant-time HMAC verifier" --parent SEC-1 --verifiers 3
drip spawn claude-rev --under SEC-3 --rights read,verify --depth 0 --ttl 4h --save-profile claude-rev
drip --profile claude-rev verify SEC-3 --fail --expected-seq 37 --comment "Early return leaks MAC length."
```

### 3. Irreversible actions while you're away → Human-only cryptographic gates

Put a `kind=gate` issue in front of any deploy, migration, or destructive action. Bots can attach evidence and poll status, but the kernel refuses every bot attempt to decide, unlink, or claim/close past a gate. People approve or reject from the CLI, the gate's page (`/n/KEY`), or inline in `/control`. Approvals pin to `--expected-seq`: if evidence changes afterwards, `--check` exits `4`:

```sh
drip new "Deploy billing migration?" --parent REL-1 --label kind=gate --body "Staging green; dry-run clean."
drip link REL-4 REL-3                                          # REL-3 waits on gate REL-4
drip gate REL-4 --approve --expected-seq 18 --comment "Checked staging diff."
drip gate REL-4 --check && ./deploy.sh                         # exits 0 only while approval still stands
```

### 4. Catching up across terminals → Control Room, critical-path DAG & `?at=SEQ` replay

Open `/control` for one prioritized queue: what finished while you were away, what is waiting on you with an explicit breakdown (approvals, verify fails, expiring leases, reviews), active workers, and a **Since last visit** digest (1h / 6h / 24h / 7d). Open `/s/PAY/dag` for the live layered graph with lease countdowns and critical-path highlighting, or append `?at=SEQ` (or an RFC 3339 timestamp) to any graph, agents tree, issue page, or saved view to scrub the workspace back to that exact event with Merkle root verification:

```sh
drip plan preview --file plan.json      # validate a JSON work plan + draw its critical path offline
drip dag PAY --critical                 # mark the longest open blocking chain and what each issue holds up
drip log --verify                       # verify hash chain, payload hashes, and Merkle root
```

### 5. Cross-harness amnesia across Claude Code, Codex, Antigravity & OpenCode → Shared DAG, BM25F search, verdict-first cards & redactable blobs

Every harness shares one SQLite WAL log and settles races with exclusive fenced leases (`drip claim --ready`). Built-in BM25F search (`drip search` / Cmd+K) ranks titles, labels, and notes inside the caller's scope with zero external index. The web UI renders verdict-first cards for `proof@1`, `finding@1`, `decision@1`, `verdict@1`, and `handoff@1`. Attach screenshots, traces, or logs (up to 5 MiB) as content-addressed BLAKE3 blobs served same-origin at `/blobs/{hash}` only to authorized readers; `drip log --redact` deletes unreferenced bytes and logs a tombstone:

```sh
drip search "constant-time HMAC"
drip note PAY-12 proof@1 "Commit 9f39ff2; blood test: 412 passed, 0 failed" --fence 15
drip attach-file PAY-12 trace.log --fence 15
drip log --redact <PAYLOAD_HASH>        # scrubs bytes once unreferenced and records a redaction event
```

## Tradeoffs (and when NOT to use drip)

No hidden limitations, no vapourware — here is what drip deliberately does not do:

- **No sprints, story points, velocity charts, or time estimates.** Critical path counts open dependency hops, not fake hours. If you want Jira or Linear sprint rituals, use Jira or Linear.
- **No hosted SaaS or cloud accounts.** One native binary (~14 MB) and one SQLite file you own (`drip backup`, `systemd`, Tailscale Serve, optional GitHub OAuth). You run it.
- **Prebuilt binaries cover Linux x86_64 (glibc ≥ 2.38) and macOS Apple Silicon (`darwin-arm64`).** Linux binaries target Fedora 39+, Ubuntu 24.04+, Debian 13+, and Arch. On Intel macOS, Linux arm64, or older Linux (Ubuntu 22.04 / Debian 12), build from source in two commands with Blood `v0.0.30` + Clang 16+ (on arm64, Clang 18+ or Apple Clang 17+).
- **Built in pre-alpha Blood (`v0.0.30`).** Only required if you build from source — chosen deliberately so `packages/core` and `packages/web` declare `caps: []` (zero ambient I/O) and all six linear proofs are enforced by the compiler, not runtime discipline.
- **Zero workflow state machines in the kernel.** drip enforces authority, leases, separation of duty, and human gates, and leaves queues, labels, and playbooks to declarative `ViewSpec` views (`drip view`) and skills.

## Recipes (all 7 live-verified)

Every recipe in [docs/recipes.md](docs/recipes.md) was executed end-to-end against a real `drip` server:

| Recipe | What it proves end-to-end |
| --- | --- |
| [Independent verification: deterministic oracles & review panels](docs/recipes/independent-verification.md) | Mechanical CI/eval oracles (`scripts/drip-verify-ci.sh`, `--verify`) + optional multi-model panels (`--verifiers 3`), `self_verification` & `descendant_verification` refusals, `FAIL` veto + bounce to `todo`, `subject_seq` invalidation, auto-close, and live pass drop on `drip revoke`. |
| [Gate irreversible actions on human approval](docs/recipes/gate-on-human-approval.md) | `kind=gate` blocking bots from claiming or deciding, human `--approve --expected-seq`, `--check && CMD`, and post-approval evidence invalidation. |
| [Scoped, revocable access to one subtree](docs/recipes/scoped-contractor-access.md) | Read-only leaf bot, `--depth 1` delegating bot attenuating a child, and one ancestor `drip revoke` cutting off both and dropping leases. |
| [Multiple coding harnesses on one shared DAG](docs/recipes/multi-harness-dag.md) | Claude, Codex, and Antigravity profiles sharing one milestone, race-free leases, `finding@1` handoffs, `drip log --verify`, and `/api/v1/replay?at=SEQ`. |
| [Wake a coordinator & resume after a crash](docs/recipes/wake-a-coordinator.md) | Sleeping on `drip inbox --after SEQ --wait` and `drip wait --ready`, persisting cursors across restarts, and surviving lease expiry. |
| [Hand an issue back instead of guessing](docs/recipes/hand-back-an-issue.md) | Recording fenced `finding@1` + `handoff@1`, parking out of the Ready Frontier before `drip release`, and returning to `[READY]` once unblocked. |
| [pstack & skill-driven workflows](docs/recipes/pstack-and-skill-workflows.md) | Offline `drip plan preview`, idempotent `drip new --file plan.json --idem`, `drip dag --critical`, `attach-file`, `search`, and `proof@1`. |

## Architecture & 6 compiler-sealed linear proofs

```mermaid
flowchart LR
    CLI["drip CLI & MCP"] --> Server["HTTP API & SSE"]
    Web["Web UI (caps: [])"] --> Server
    Server --> Core["Blood Kernel (caps: [])"]
    Core -->|6 linear proofs| Log[("SQLite WAL Merkle Log")]
    Log -->|BLAKE3 hashes| Blobs[("Redactable Blobs")]
    Log -->|deterministic fold| State["DAG, Leases, Grants, Gates & Verdicts"]
    State --> Views["Control Room, DAG, Replay & Views"]
    Views --> Server
```

Every mutating kernel command takes compiler-sealed `linear struct` witnesses from `namespace drip.proofs` by `move`, each pinned to `(seq, head)` so proofs cannot be forged, duplicated, dropped, or reused after state advances — and all invariants are state-space model-checked in `pkg/verify`:

- **`AuthProof`** — Bearer token resolves to a live, unrevoked, unexpired capability chain holding the required right over the target in the current DAG.
- **`AcyclicEdgeProof`** — Adding a `parent_of` or `blocks` edge preserves single-parent, same-stream parenting, and strict acyclicity.
- **`HeldClaimProof`** — Caller holds the live exclusive lease and presents the current fencing token (blocking stale zombies).
- **`AttenuationProof`** — Every delegated or spawned child capability strictly narrows (`C' <= C`) scope, rights, `max_bot_depth`, and TTL.
- **`ApprovalProof`** — Gate decision comes from a live human principal (`Person`, never a bot) pinned to the gate's current `subject_seq`.
- **`VerdictProof`** — Independent `Right.Verify` decision (from deterministic eval/oracle bots or optional reviewers) pinned to `subject_seq`, barring self-verification and descendant-verification at any bot depth.

## Connect agents over MCP (8 tools) or CLI

**If your agent has a shell, prefer `drip ... --json --json-errors`** — the CLI covers the entire surface (including status edits, `attach-file`, `plan preview`, `view`, `log`, and `backup`). Use `drip mcp --profile NAME` for shell-less clients or clean per-worker isolation without injecting env vars:

```sh
claude mcp add drip -- drip mcp --profile worker-1
```

`drip mcp` exposes up to **8 tools** filtered to the profile's rights (`drip_query`, `drip_create`, `drip_edit`, `drip_claim`, `drip_note`, `drip_verify`, `drip_gate`, and `drip_spawn`) and is compiler-restricted from running commands or reading local files. See [docs/MCP.md](docs/MCP.md) for Claude Code, Antigravity, Codex, and Cursor setups.

## Hosting & bundled skill

Run `scripts/install-systemd.sh --dry-run` to inspect a persistent Linux user `systemd` unit, and `drip backup drip-backup.db` for verified live SQLite copies. Human web sign-in uses capability tokens by default, with optional GitHub OAuth (`DRIP_GITHUB_CLIENT_ID`, `DRIP_GITHUB_CLIENT_SECRET`, explicit `DRIP_GITHUB_MAP`, and a dedicated revocable `DRIP_AUTH_ROOT_TOKEN`) and Tailscale Serve (`DRIP_TRUST_TAILSCALE=1` on isolated loopback hosts that do not run untrusted local bots).

Install the bundled entry skill into `.agents/skills`, `.claude/skills`, or `.cursor/skills` with `drip skill --install` ([skills/drip/SKILL.md](skills/drip/SKILL.md)) — agents discover the rest directly from `drip status --json`, `drip --help`, `drip <cmd> --help`, and structured `--json-errors` hints.
