# Use drip as the record for a pstack or skill-driven workflow

**You end up with** a declarative JSON plan checked offline (`drip plan preview`) and online (`drip new --file plan.json --dry-run`), created idempotently (`--idem`), tracked on the critical path (`drip dag --critical`), worked from the Ready Frontier with fenced `finding@1` + `attach-file` + `proof@1` evidence, located via `drip search`, and closed by a reviewer with `decision@1` and `drip done`.

See also: [Recipes](../recipes.md), `skills/drip-pstack/SKILL.md`, `drip plan preview --help`, `drip attach-file --help`.

## Prerequisites

- A running drip server and default stream `CORE` (`drip stream CORE "Core" && drip stream --default CORE`).
- A JSON plan file `plan.json` mapping playbook phases (repro, fix, docs, verify) to a milestone and `needs` dependencies:

```json
{
  "stream": "CORE",
  "nodes": [
    {"id": "root", "title": "Fix UTF-8 boundary panic in lexer", "milestone": true, "body": "Acceptance: blood test passes on multibyte fuzz corpus; zero panics on truncated UTF-8."},
    {"id": "repro", "title": "Capture minimal failing fuzz input", "parent": "root", "labels": ["priority=1", "phase=repro"]},
    {"id": "fix", "title": "Guard multibyte char boundary in scan_ident", "parent": "root", "needs": ["repro"], "labels": ["priority=1", "phase=fix"]},
    {"id": "docs", "title": "Document UTF-8 error codes in parser notes", "parent": "root", "labels": ["priority=3", "phase=docs"]},
    {"id": "verify", "title": "Run full fuzz suite and interrogate diff", "parent": "root", "needs": ["fix"], "labels": ["priority=1", "phase=verify"]}
  ]
}
```

## 1. Preview the plan and its critical path before writing

`drip plan preview` validates structure, labels, and acyclicity offline (needs no server or token). `drip new --file plan.json --dry-run` also checks any existing issue keys referenced by the plan against the server:

```sh
drip plan preview --file plan.json
drip new --file plan.json --dry-run
```

Observed output (both commands print the same preview when no external keys are referenced):

```text
would create 5 issues and 2 links in CORE; nothing was written
  root    Fix UTF-8 boundary panic in lexer  [kind=milestone]
  repro   Capture minimal failing fuzz input  under root  [priority=1, phase=repro]
  fix     Guard multibyte char boundary in scan_ident  under root  [priority=1, phase=fix]
  docs    Document UTF-8 error codes in parser notes  under root  [priority=3, phase=docs]
  verify  Run full fuzz suite and interrogate diff  under root  [priority=1, phase=verify]
  repro blocks fix
  fix blocks verify

root Fix UTF-8 boundary panic in lexer [backlog] [MILESTONE]
├── repro Capture minimal failing fuzz input [backlog] [P1] [CRITICAL] [READY] (unblocks 2)
├── fix Guard multibyte char boundary in scan_ident [backlog] [P1] [CRITICAL] (blocked by: repro) (unblocks 1)
├── docs Document UTF-8 error codes in parser notes [backlog] [P3] [READY]
└── verify Run full fuzz suite and interrogate diff [backlog] [P1] [CRITICAL] (blocked by: fix)
Ready Frontier (2): repro, docs
Critical path (3): repro -> fix -> verify
(unblocks N) counts the open issues that wait for that one, directly or through others
```

## 2. Create the plan idempotently and inspect `--critical`

Pass `--idem` so a retried command resumes cleanly without duplicating issues:

```sh
drip new --file plan.json --idem pstack-utf8-v1
```

```text
created 5 issues and 2 links in CORE
  root    -> CORE-1  Fix UTF-8 boundary panic in lexer
  repro   -> CORE-2  Capture minimal failing fuzz input
  fix     -> CORE-3  Guard multibyte char boundary in scan_ident
  docs    -> CORE-4  Document UTF-8 error codes in parser notes
  verify  -> CORE-5  Run full fuzz suite and interrogate diff
```

Running the exact same `drip new --file plan.json --idem pstack-utf8-v1` again returns the exact same `CORE-1`..`CORE-5` mapping without creating duplicates.

Check the live critical path at any time with `drip dag --critical`:

```sh
drip dag --critical
```

```text
CORE-1 Fix UTF-8 boundary panic in lexer [backlog] [MILESTONE]
├── CORE-2 Capture minimal failing fuzz input [backlog] [P1] [CRITICAL] [READY] (unblocks 2)
├── CORE-3 Guard multibyte char boundary in scan_ident [backlog] [P1] [CRITICAL] (blocked by: CORE-2) (unblocks 1)
├── CORE-4 Document UTF-8 error codes in parser notes [backlog] [P3] [READY]
└── CORE-5 Run full fuzz suite and interrogate diff [backlog] [P1] [CRITICAL] (blocked by: CORE-3)
Ready Frontier (2): CORE-2, CORE-4
Critical path (3): CORE-2 -> CORE-3 -> CORE-5
(unblocks N) counts the open issues that wait for that one, directly or through others
```

## 3. Worker claims a unit and attaches structured evidence

Mint a leaf worker for `CORE-2`, claim it from the Ready Frontier, record `finding@1`, attach a log artifact (`attach-file`), record `proof@1`, move it to `in-review`, and release:

```sh
drip spawn w-repro --under CORE-2 --rights read,write,claim --depth 0 --ttl 2h --save-profile w-repro
drip --profile w-repro claim --ready --under CORE-2 --json
# fence=13

printf 'test_truncated_utf8: FAIL panic at src/lexer.blood:142 (byte index 3 is not a char boundary)\n' > repro.log

drip --profile w-repro note CORE-2 finding@1 \
  "Path: src/lexer.blood:142 (rev a1b2c3d). scan_ident slices raw byte offset without checking UTF-8 continuation byte. Repro attached in repro.log." \
  --fence 13

drip --profile w-repro attach-file CORE-2 repro.log --fence 13
# attached repro.log to CORE-2 seq=15
# http://127.0.0.1:14845/blobs/6296a3ff8a62ec1423bcf4d88a9fab40bf68077bb919d3b7149878738244057e

drip --profile w-repro note CORE-2 proof@1 \
  "rev=a1b2c3d cmd='blood test lexer_utf8' expected=error_token observed=panic_at_142 exit=101 evidence=repro.log" \
  --fence 13

drip --profile w-repro edit CORE-2 --status in-review --fence 13
drip --profile w-repro release CORE-2 --fence 13
```

## 4. Reviewer searches findings, verifies evidence, and closes the unit

Later workers or reviewers can locate findings across the graph with `drip search` before opening files:

```sh
drip search "scan_ident"
```

```text
CORE-3  [backlog]  Guard multibyte char boundary in scan_ident  (title)
CORE-2  [in-review]  Capture minimal failing fuzz input  (finding@1)
    Path: src/lexer.blood:142 (rev a1b2c3d). scan_ident slices raw byte offset without checking UTF-8 continuation byte. Repro attached in…
```

Inspect `CORE-2` (`drip show CORE-2`), verify the attached `repro.log` and `proof@1`, then claim, record `decision@1`, and close:

```sh
drip claim CORE-2 --json   # e.g. fence=19
drip note CORE-2 decision@1 "PASS: minimal repro confirmed at rev a1b2c3d. Closing CORE-2 to unblock CORE-3 (fix)." --fence 19
drip done CORE-2 --fence 19
drip dag --critical
```

Observed output:

```text
CORE-1 Fix UTF-8 boundary panic in lexer [backlog] [MILESTONE]
├── CORE-2 Capture minimal failing fuzz input [done] [P1]
├── CORE-3 Guard multibyte char boundary in scan_ident [backlog] [P1] [CRITICAL] [READY] (unblocks 1)
├── CORE-4 Document UTF-8 error codes in parser notes [backlog] [P3] [READY]
└── CORE-5 Run full fuzz suite and interrogate diff [backlog] [P1] [CRITICAL] (blocked by: CORE-3)
Ready Frontier (2): CORE-3, CORE-4
Critical path (2): CORE-3 -> CORE-5
(unblocks N) counts the open issues that wait for that one, directly or through others
```

`CORE-3` is now `[READY]` on the critical path, and `CORE-2`'s `finding@1` + `repro.log` remain permanently attached for the fix worker.

## Limits

- **Verified:** All commands and outputs above (`plan preview`, `new --file --dry-run`, idempotent `new --file --idem` retry, `dag --critical`, `claim --ready`, fenced `finding@1` / `attach-file` / `proof@1`, `search` across titles and `finding@1` bodies, `show`, reviewer `decision@1` + `done`, and updated critical path) were executed live against an isolated scratch `drip 0.5.0` server.
- **Not verified:** Invoking a live `pstack` `/poteto-mode` or `/interrogate` session, downloading the `/blobs/<hash>` URL via HTTP, or redacting an attached file via `drip log --redact HASH`.
- **Gotchas observed:**
  - Schema tags (`finding@1`, `proof@1`, `decision@1`) are open conventions — the server accepts any `name@version` and does not validate body fields. Enforce required fields (revision, command, exit status, evidence) in reviewer checks and skills.
  - `drip attach-file` only accepts `.png`, `.jpg`, `.webp`, `.gif`, `.txt`, `.log`, `.md`, or `.json` files up to 5 MiB, and checks that file bytes match the extension.
  - Re-running `drip new --file plan.json --idem KEY` prints `created N issues...` again on stdout even when replayed (use `--json` if you need to inspect `replayed`).
