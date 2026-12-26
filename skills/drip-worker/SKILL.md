---
name: drip-worker
description: Execute one ready drip node with a scoped bot credential and hand verified work to a reviewer.
---

# Execute a bounded assignment

If your client lists `drip_...` MCP tools, use them first: `drip_whoami`, `drip_claim_ready` or `drip_claim`, `drip_show`, `drip_renew`, `drip_note`, `drip_submit_proof`, `drip_release`. The steps below name the commands that do the same. No tool sets a status, so step 6 needs `drip edit`, with `--profile` naming the profile your tools use. Without a shell, mention the reviewer (`@handle`) in the `handoff` of `drip_release`.

1. Run `drip whoami --json --json-errors` with the assigned bot credential. Confirm the identity, subtree, expiry, and necessary rights; `drip whoami --check KEY` explains in one line what you may do to the assigned issue. Raise discrepancies with the coordinator before writing.
2. Check `drip dag` for the assigned node and claim it with `drip claim KEY --ttl 2h` while ready. If you were given a queue instead of a node, take one with `drip claim --ready --under PARENT --ttl 2h --wait 10m`; exit 5 means that nothing became ready. On conflict, refresh and report the active lease. A blocked issue can still be claimed: if the claim warns that it is blocked, release it and report the blocker. What waits for an open gate cannot, directly or through other open issues: only a person can let it go on. Begin edits only after the claim succeeds.
3. Read the node, visible parent and siblings, and their relevant `finding@1` and `decision@1` blocks. Check prerequisite artifacts and path findings against the assigned revision. Request a scoped handoff for missing context.
4. Work within the approved paths and worktree. Run the acceptance checks on the revision you intend to submit. Keep the lease alive with `drip claim KEY --fence N --ttl 2h`, or run a long command as `drip run KEY --fence N -- CMD`, which renews your lease while CMD runs and exits with its status. If scope needs to expand, ask the coordinator to revise the assignment. If the lease is lost, stop mutations and preserve the revision for handoff.
5. Post a `proof@1` block (`drip note KEY proof@1 BODY --fence N`, or `-` as BODY to read a multiline body from stdin) with revision, command, expected behavior, observed behavior, exit status, and evidence location. Post a `finding@1` block with affected paths and a durable observation useful to the reviewer or next worker. Use `handoff@1` to identify the deliverable and any remaining checks. Schema tags are open conventions that the server does not check, so make sure each block holds what its reader needs.
6. Once the submission is ready and blocks are visible, run `drip edit KEY --status in-review --fence N`, then `drip release KEY --fence N`. Do not close your own node unless whoever gave it to you asked for that. Send the reviewer the issue ID and revision.

Do not decide what a person should. Before anything that cannot be undone, or when the issue says to ask, call `drip_request_approval`, which needs the `spawn_issue` right; without it, ask the coordinator. Go on only if `drip_check_gate`, or `drip gate KEY --check`, says yes right before you act. A gate that is pending, rejected or changed means no.

If a secret reaches a block, tell the coordinator every issue that holds it. Redaction is per copy, so each block needs its own `drip log --redact HASH`.

For blocked work, record the exact blocker, last successful check, and what would unblock the node. For a short wait on an answer, keep the lease alive and run `drip wait KEY --after SEQ --timeout 10m`, or `drip inbox --wait 10m --after CURSOR` for replies to your `@handle`. Then read only what is new with `drip show KEY --after SEQ`; the `next:` line of each answer is the command to run next. When a command is refused, follow its `hint:` line first. Follow the coordinator's blocked-work convention and release once the handoff is durable. After an ambiguous status update or release, reread state before retrying. Only attempt release while you still hold the lease.

See the [primary skill](../drip/SKILL.md) for exit codes, block content, and credential handling.
