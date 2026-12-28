---
name: drip-pstack
description: Run tommy-ca/pstack playbooks against a drip DAG and bind worker results and review verdicts to evidence.
---

# Run pstack on drip

Start with the installed `tommy-ca/pstack` host profile and invoke `/poteto-mode` through that host. Select the matching playbook and carry its steps into the run. Use the playbook to decide how to work and drip to persist the work graph, claims, and evidence.

| pstack artifact | drip representation |
| --- | --- |
| Goal and acceptance checks | Root node |
| Independently verifiable unit | Child issue with scope, expected outcome, and check |
| Prerequisite artifact | `blocks` edge from producer to consumer |
| Playbook choice or scope change | `decision@1` on the affected node |
| Probe or delivery result | `proof@1` pinned to the tested revision |
| Screenshot, log or trace | `drip attach-file` on the node it is evidence for |
| Confirmed review finding | `finding@1` with reproduction and affected paths |
| Review verdict | `decision@1` linking the evidence and disposition |

Use [coordinator dispatch](../drip-coordinator/SKILL.md) for ready units. Draw a playbook's plan with `drip plan preview --file PLAN` before you create it: the critical path is what parallel lanes cannot shorten. Use swarm when the playbook calls for parallel lanes. Give each lane a bounded subtree, a pinned revision, and an isolated write surface. Read-only reviewer lanes need only the authority their assignment uses.

## Kickoff template

```text
Goal and root: <outcome>, <root ID>
Playbook and step: <installed playbook>, <current step>
Unit: DRIP-42
Base and allowed paths: <revision>, <paths or read-only>
Prerequisite evidence: <node and block IDs>
Acceptance: <command or scenario>, <expected result>
Return: PASS, ISSUES, or BLOCKED with evidence and tested revision
Handoff: post blocks, label in-review when ready, release the claim
```

For a writing lane, always back every active unit with a real scoped bot lease (never flip `in-progress` under a human profile without a lease):

```sh
drip run DRIP-42 --as-bot worker-42 -- <agent-command>
```

Or provision the scoped identity directly (`drip spawn worker-42 --under DRIP-42 --rights read,write,claim --depth 0 --ttl 2h --env`) and hold/release its lease around any sandboxed subagent that cannot reach the drip server directly. Keep credentials out of kickoff text. The [worker loop](../drip-worker/SKILL.md) governs the lease and handoff.

## Review verdicts

Apply pstack's prove-it-works principle at each unit boundary. For a behavioral claim, demand the command, exit status, observed versus expected behavior, and artifact identity. A swarm lane reports `PASS`, `ISSUES`, or `BLOCKED`; keep missing or blocked evidence explicit.

For interrogate, freeze the candidate revision and scope reviewer access to the evidence they need. The lead reruns proposed reproductions at that revision and records confirmed findings with the disposition. Start each `finding@1` with its severity (`P1: ...`), and search first (`drip search`) so that a known one is not filed twice. Keep reviewer coverage gaps visible. Route fixes through new or reopened units and rerun affected checks on the updated revision. Accept the root only when the playbook's final gate has evidence.
