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
- `scope: CapScope`: `Everywhere` (`*`), `Streams(set)` (`stream:A`, or `streams:A,B` sorted and without repeats; never empty) or `Subtree(root)` (`subtree:A-1`, whose key implies its stream)
- `rights: CapRights { read, write, claim, spawn_issue, spawn_bot, grant, redact, manage_views }`
- `max_bot_depth: u8`: maximum remaining delegation hops (`0` means leaf worker; cannot spawn child bots)
- `expires_at: Option<u64>`: optional Unix epoch seconds expiration
- `revoked: bool`

### Attenuation Lattice (`child <= parent`)
Minting a child capability (for an invited person, a personal bot, or a bot spawning a child-bot) is legal **if and only if**:
1. `parent` is live (not revoked, not expired, and every ancestor capability and holder up to the root is live).
2. Scope narrows monotonically:
   - Under `Everywhere`, any scope is legal.
   - Under `Streams(S)`, `child` MUST be `Streams(S')` with `S'` a non-empty subset of `S`, or `Subtree(node)` with the stream of `node` in `S`.
   - Under `Subtree(root)`, `child` MUST be `Subtree(node)` where `node == root` or `node` is a live descendant of `root` in the current DAG.
   - The root of a `Subtree` MUST exist.
3. Rights narrow monotonically: for every right bit `r`, `child.rights[r] => parent.rights[r]`.
4. Delegation depth strictly decreases when spawning a bot: `parent.max_bot_depth > 0` and `child.max_bot_depth < parent.max_bot_depth`.
5. Expiration narrows monotonically: if `parent.expires_at == Some(t_p)`, `child.expires_at` MUST be `Some(t_c)` with `t_c <= t_p`.

A parent may hold more streams than its child. What the child reads never names them: the scope of a capability above its own is cut to the child's streams, and the event that minted such a capability stays out of its log.

In an event header, a set of streams takes the field that one stream always had, joined by commas (`A,B`). A scope of at most one stream therefore keeps its old bytes and hash. Versions up to v0.10 cannot open a log that holds a grant over several streams.

**Token prefix:** the token of a bot whose scope is not `*` and which expires begins with `drip_bot_`, every other one with `drip_` alone. The prefix is a hint for people and secret scanners. No authority follows from it.

### Transitive Live Revocation
Every authorization check resolves the full chain `cap -> parent_cap -> ... -> root`:
- Effective scope = narrowest scope along the chain (verified against current DAG ancestry).
- Effective rights = bitwise intersection of every link's rights.
- Revoking a person's capability or disabling a parent bot **instantaneously invalidates every descendant bot and token** without needing cascading deletes.

---

## 3. Structural Ghosts of Departed Proofs in Blood

In Blood, `linear struct` types have **compiler-sealed construction and destructuring** restricted strictly to their declaring `(package, namespace)`, and linear values **must be consumed exactly once** (`linear_not_consumed`).

`namespace drip.proofs` exports five sealed linear witnesses:

| Linear Proof Type | Minted By | Consumed By | Compile-Time Guarantee |
| --- | --- | --- | --- |
| `AuthProof` | `proofs.authorize(...)` | Every mutating engine op | No mutation can bypass live OCap chain + subtree verification |
| `AcyclicEdgeProof` | `proofs.prove_acyclic(...)` | `engine.add_edge` / `create_node` | No cycle can ever enter the `parent_of` or `blocks` DAG |
| `HeldClaimProof` | `proofs.prove_claim_held(...)` | `engine.renew_claim` / `release_claim` / `complete_node` | Only the current active lease holder can renew, release, or complete |
| `AttenuationProof` | `proofs.prove_attenuation(...)` | `engine.mint_capability` / `spawn_bot` | No principal or bot can ever escalate scope, rights, depth, or TTL |
| `ApprovalProof` | `proofs.prove_approval(...)` | `engine.decide_gate` | Only a live person can decide a gate, and only the version of it they read |

### Gates: decisions only a person makes

A gate is a node labelled `kind=gate`. It awaits a decision once everything it waits for is closed. It is never in the Ready Frontier and cannot be claimed.

- **Deciding.** `Engine.decide_gate` is the only way to close a gate. It consumes an `ApprovalProof`, which is minted only for a principal that is a `Person`. That is a fact about the principal and not a right, so no capability can pass it to a bot. The fold refuses the same things on replay, so no valid log holds a bot's approval.
- **No way around.** A bot cannot close a gate, forge an `approval@1` on one, change its kind, or unlink what waits for it.
- **What waits for it.** While a gate is open, pending or rejected, a bot can neither claim nor close an issue that waits for it: one the gate blocks or is part of, or one that waits for such an issue in turn, as long as every issue in between is open. The refusal is `gate` (409). A lease taken earlier can still be renewed and released. A person may go on without the gate. Like the lease rules, this binds new commands and not the replay of older logs.
- **What was judged.** Every decision names a `subject_seq`: the newest event that changed the gate's title, labels, incoming edges or blocks, not counting `comment@1` and the `approval@1` of a decision. If the gate has moved on, the decision is refused with `gate_changed`.
- **What it is worth.** An approval stands while the subject is unchanged and the approver, and everyone they owe their existence to, is live. Closing the gate unblocks its dependents, but the approval can stop standing afterwards. So whoever acts checks right before: `drip gate KEY --check`, `GET /api/v1/gates/{key}/check` or the MCP tool `drip_gate`.
- **Rejecting** leaves the gate open and blocking. It can be decided again.

The kernel can also spend an approval on a single act (`Engine.use_gate`, event `GateUsed`). No command, route or tool does that yet.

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

### Attachments

A file is stored once in the `media_blobs` table of the same database, under the BLAKE3 digest of its bytes. An ordinary `attachment@1` block names it, so v0.6 adds no event kind.

- **Upload.** `drip attach-file`, `POST /api/v1/nodes/{key}/attachments` (the bytes with `?filename=`, or multipart), or the form on an issue's page. A file may hold 5 MiB and must be a png, jpg, webp, gif, txt, log, md or json whose content agrees with its type. HTML and SVG are refused, since both can hold scripts.
- **The block is the grant.** `GET /blobs/{hash}` serves a file to whoever may read a block that refers to it. Knowing a hash gives nothing, so `attachment@1` can be written only by an upload: the other routes refuse it.
- **Serving.** Same origin, `Content-Security-Policy: default-src 'none'; sandbox`, `nosniff`, and `Cache-Control: private, no-cache` with an `ETag`: a client may keep a copy, but has to ask again before each use, so a redaction ends that copy too. Only images open inline; the rest download.
- **Redaction.** Redacting the last block that refers to a file deletes its bytes in the same transaction. The address then answers 410 to those who could read it, and 404 to everyone else.

---

### Edits that change nothing

An update that leaves the title and every label of an issue as they are appends no event. It is authorized, fenced and checked against `expected_node_seq` like any other first, and against the head of the stored log, so that an engine that is behind never calls an edit unchanged. The answer has `unchanged: true` and the issue's current `updated_seq`. Its idempotency key is filed, so that a late retry cannot undo what came after it.

### Claiming starts the work

The server follows a new claim with an ordinary fenced update that sets `status=in-progress`, when the issue was in `backlog`, in `todo` or had no status. The CLI, MCP, workers and the web all claim through it, so none of them has to. Any other status stays, `in-review` above all. This is policy, so the kernel's claim does not know of it: the claim stands, and the status stays, when the caller lacks the `write` right, when the stream's policy has no `in-progress`, or when a guard refuses the move. Renewing, releasing and a lease running out never change the status.

### Events added in v0.5

`GateDecided` holds the gate, the answer and the `subject_seq`; its comment is a redactable payload, so scrubbing the comment never changes what was decided. `GateUsed` is described above. v0.4 cannot open a log that holds either one. All other events keep their v0.4 bytes and hashes.

### Replay: the world at any event

`?at=` on the graph, an issue's page (`/n/KEY`), the agents page and saved views, and `GET /api/v1/replay?at=`, take a `seq` or an RFC 3339 time and show the workspace just after that event.

- **Time.** The newest event time up to that moment serves as "now". A lease that was live then is drawn as live, with the time it had left then.
- **Proof.** The state is folded from the nearest of at most 32 keyframes and checked against the Merkle root that its event committed to.
- **Redaction.** Text comes from the current blob store. What is redacted today is redacted at every earlier moment.
- **Authority.** The caller is checked against the live state first, and sees of the past only what they may see today. For a scoped caller, an event out of sight answers exactly like one that never happened.
- **Steps.** The bar of a graph or an issue stops only at the events that touched what the page draws. `GET /api/v1/replay/marks` lists them in `steps` for a `stream`, `subtree` or `node`. The `tone` of a mark names the milestone it is (`create`, `claim`, `done`, `gate`, `fail` or `people`), which gives its tick a colour and full height; everyday events have none and stay short and muted. `?at=` still takes any event.
- **Motion.** Going from one moment to another moves the cards that both have, and keeps the zoom, the filters and the critical path. With reduced motion nothing moves. On the timeline the playhead glides from event to event. No step of its axis is more than four times as wide as another, and the axis stays as it is while a replay goes on. `Graph | Timeline` keep the moment and the chosen issue.
- **Idle lanes.** A lane of the timeline folds away while nothing of it is in view or has happened yet. `Show all` keeps every lane open for the rest of the browser session.
- **Read-only.** A replayed page has no forms. The control room shows only the present.

### Pulse: what is happening now

`GET /pulse/stream` (SSE) opens with a snapshot of leases, ready issues, gates and capabilities, then sends one typed frame per visible event, saying what it changed. `GET /api/v1/pulse` returns the snapshot as JSON. Each frame is cut to its reader's scope when it is sent, and the grant is checked again before every write. A reader more than 500 events behind starts over from a snapshot. The live pages run on this stream.

A server holds at most 200 pulse streams and 1000 waits (`GET /api/v1/wait`), and answers 503 past that. One capability gets at most 16 and 32 of them, and 429 past that, so that no single reader keeps the others out. All visitors of `/demo` share one capability.

### Plane B: Chat & Tool Permissions

One binary keeps two planes. Plane A is the event log above: what was decided and done, hash-chained and replayable. Plane B is talk and text: chat messages, permission requests, the latest diff of a thread, and docs. Its rows stand in side tables of the same database and no event mentions them, so the log, its Merkle root and every replay are the same with or without them, and they can be pruned at no cost to any proof.

- **Channels.** `#hq` is always there, every stream has a channel of its name, and anybody who may write there can make more. A channel belongs to one stream or to the whole workspace, and that never changes. Threads have one level: a reply to a reply is refused.
- **Reach.** The capabilities of Plane A decide, resolved again on every request and every pushed event, and each scope reaches strictly less than the one before. `All`: every channel. `Stream(S)`: the channels of S and all in them. `Subtree(K)`: in the channels of K's stream, only threads and permission requests about an issue in K. It gets no list of channels, no page and nothing in the rail. A refusal never tells whether the channel exists.
- **Permissions.** `drip permit`, also as the `PreToolUse` hook of Claude Code, asks and waits. Only a `Person` with `write` on the whole channel decides, once; that the decider is a person is a fact about the principal, so no capability passes it to a bot. The command is shown whole, with characters that hide or reorder text spelled out. `allow_session` is for the caller to remember, since the server asks each time. Whoever asked, or a person who could decide, may take a request back while it waits (`POST /api/v1/permissions/{id}/cancel`), as `drip bridge --hc` does when the answer was given in the terminal. It then ends as `cancelled`, which allows nothing.
- **Into the log.** The one way from Plane B to Plane A is to promote a thread to an issue: an ordinary `CreateNode` with the caller's own authority, and a transcript as its description.
- **Who answers.** Every agent hears every message it may read, so each message names in `route_to` who is to answer: those it mentions, else who has the floor of its thread (the one it was given to, or the holder of the issue it is about), else, if a person wrote it, the Captain of the channel. It is worked out when the message is said and stored with it. It is advice, and gives nobody authority.
- **Docs.** A doc is a page of Markdown with a name, a revision and no status. It belongs to one stream or to the whole workspace, and a thread can be saved as one. Whoever covers that place writes it; a subtree also reads the docs of its stream. `/docs` is the library and `/docs/{slug}` one doc. The public files for agents, such as `/docs/skill.md`, come before it, and no name of a doc holds a dot. Like the chats, docs only show the present.
- **Loops.** After 12 messages in a row without a person, bots have to wait for one, and no bot may call `@here` or `@channel`.
- **Pages.** `/chat`, `/chat/{channel}` and `/s/{stream}/chat`, with `?thread=ID` and `&tab=changes`. `/chat` leads on with `303` to the channel that this browser had open last (the cookie `drip_last_chat`, checked against the caller's reach each time), or to the first one; the others never redirect a reader who is signed in. The script draws nothing itself: after a `chat`, `permission` or `channel` event it asks for the same address again and takes over the rows that changed. The app is exactly as high as the window there and only the messages scroll; while a phone's keyboard is open, the script gives it the height of `visualViewport`. A message is the same Markdown as a block, except that a single newline breaks the line and `#name` links to a channel in the reader's rail.
- **Waiting permissions.** The same card stands wherever a person may be when a worker is held up: in its channel, at the top of `/n/{key}` when the request or its thread is about that issue or its text names the key, and first under "Needs you" in the control room, whose count in the rail includes it. Only a person with write on the whole channel gets the buttons. The control room also lists the newest threads of the channels in the reader's rail.

---

## 5. Baked-In Linear-Like Views & User-Written Views

The kernel stores no hardcoded Kanban enum. Nodes carry open `labels: Map<str, str>` (conventionally `status=backlog|todo|in-progress|in-review|done|cancelled`, `priority=0..4`, plus arbitrary user/agent tags). A new node starts in `todo`; one in `backlog` is parked, and neither it nor anything below it is in the Ready Frontier. Any status is accepted, but only `done` and `cancelled` close a node, so the CLI warns on a status outside that list.

- **Baked-in views:**
  - `board`: dark instrument-panel Linear-style Kanban board
  - `list`: compact scannable issue table with filters & Ready Frontier indicator
  - `dag`: deterministic Sugiyama-layered DAG of HTML cards over laned SVG edges (dashed `parent_of` hierarchy, solid `blocks` arrows, Ready Frontier glow), with an inspector that says why each issue is in its state, lights the critical path, and adds or removes links in place
  - `control`: what needs a person (gates, leases about to end, failed verdicts, and work in review that is labelled `needs-human`), who is working, a quiet list of all other work in review that nobody holds, the open milestones and lone ready issues with a link to the graph of each, plus Ready next and Recently finished, which folds away all but the newest. A digest on top covers the last 1h, 6h, 24h or 7d, or the time since the reader's last visit, which only their browser knows. A person decides a gate in place
  - `agents`: who is working now and the live fleet, with past workers folded away, and the live People & Bots delegation tree showing every capability's scope, depth, rights, and revocation status
  - `log`: live SSE tail of the hash-chained event log + Merkle root audit bar
- **User-written views:** Saved as `ViewSaved` events (`ViewSpec` JSON: `layout`, `group_by`, `columns`, `filter`, `under_node`, `has_schema`, `sort`), rendered identically in the web UI and via `drip view <slug>`.

### High Information Density

Every mark on a page should tell the reader something that is true of this item now. Where a list would repeat a generic word ("DAG", "Graph", "Open") on each row, it shows the thing itself, small: a glyph or sparkline drawn from the live state, after Tufte's word-sized graphics. Density comes from replacing such words and not from adding marks, so a page gets calmer as it says more.

- **Live data only.** A glyph is a picture of the state and never an ornament. If it would look the same on every row, it is an icon and carries nothing.
- **Shape first, then colour.** Structure is told by form and state by the colours the large view uses, so that what is learned in one place reads in the other.
- **Small, and exact in words.** A glyph fits the line it stands in. Past a handful of parts it is a sketch that stays calm, not a map: every mark is a real item, but not every item or link is there. The link around it has the full counts as `aria-label` and `title`, and the glyph itself is `aria-hidden`.
- **The reader's reach holds.** It counts and draws nothing that the reader may not see.

The example to follow is the **miniature DAG glyph** (`packages/web/src/dag_glyph.blood`), 28 by 18 units, which stands for the word "DAG" on the links in the chat's `N working` list, under "Working now" on the agents page and under "Milestones & roots" in the control room:

| Around the root | Drawn as |
| --- | --- |
| one issue | a single dot |
| a chain of `blocks` or of only children | up to five dots in a row, cut around the focus and running on past the edge when longer |
| two to four parts | the root over its parts |
| five or more parts, or parts of parts | a sketch of at most five dots: the root, two below it and one below each, those in focus and at work first |

Amber is being worked on, cyan is ready, red is blocked, muted is done and hollow is open but none of these. A ring marks the issue that the row is about; the control room, where every row is a root, draws none. One look tells the shape of the work, how far it is, and where this worker stands in it.

### Critical path

`drip.analysis` finds the longest chain of open issues joined by `blocks` edges, and for each open issue how many others wait for it, directly or through others. Every edge counts as one: drip keeps no estimates, so this is a chain of issues and not a forecast in days. Closed issues are on no path, and ties go to the key that sorts first, so the same graph always gives the same answer. A `pkg/verify` model compares it with an independent oracle on every acyclic graph of four nodes.

`drip dag --critical`, `drip plan preview` (which needs no server) and the graph's **Critical path** button show it.

### Search

`drip.search` ranks issues with BM25F over key, title, labels and blocks, in pure Blood and without a stored index. An issue whose key the query names comes first. Mentions in blocks together stay below half of one in a title, so that a long log does not outrank the issue about the same thing. The last word of a query also matches the words it starts, at half weight.

A search runs on the caller's own projection. Issues out of reach neither show nor count in any total or score, and redacted text is never read. `drip search`, `drip_query` over MCP, `GET /api/v1/search` and the command palette (Cmd+K or Ctrl+K) all use it; `?at=` searches the workspace as it was.

### Cards

The UI shows `proof@1`, `finding@1`, `decision@1` and `handoff@1` as their author wrote them: a JSON object or array as a collapsible tree with its raw text, and anything else as Markdown. It reads no verdict, severity or count out of prose, where a wrong guess costs trust. Only a schema whose body has a fixed shape gets a card: `attachment@1`, `checkpoint@1` and `verdict@1`, and a body that does not have that shape is shown as text like any other. This is policy in the view. The kernel checks none of it for the four above.

---

## 6. MCP: The Same Authority for Agents

`drip mcp` serves drip as tools over stdin and stdout, acting with one credential like any other command. The compiler limits what its tools can touch: they declare only `http.Call` and `ProfileSink`, so none can run a command or open a file, and the one local change they can make is to save or remove a bot's profile. A new bot's token goes straight into such a profile, and everything the server writes has tokens blotted out. No tool approves a gate. The tools listed depend on the rights of the credential, but that is a convenience: the server authorizes every call. See [docs/MCP.md](docs/MCP.md).
