#!/usr/bin/env bash
#
# Lets six scripted agents work through a plan of 30 issues over `drip mcp` alone, with a gate that
# only a person can open, and then judges the run by its event log. It does so twice: once in peace,
# and once with a worker killed in mid-lease, a planner revoked while its bots hold leases, and a
# pulse stream that is cut again and again.
#
#   scripts/verify-swarm.sh --bin ./drip       check this binary
#   scripts/verify-swarm.sh                    build one into the temporary directory, and check it
#   scripts/verify-swarm.sh --help             list the options
#
# The judge below (checker.py) shares no code with drip. It reads the log out of the database, with
# its own decoder, its own BLAKE3 and Merkle tree and its own idea of the state after each event.
# Before its word counts, it has to find the fault in logs that were broken on purpose, one per rule.
#
# Like verify-drip.sh it works in a clean room: a temporary HOME and database, an empty environment
# and a port that the kernel picks. It exits 1 at the first thing that is wrong.

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/verify-swarm.sh [OPTIONS]

Run six scripted MCP agents on a 30-issue plan, in peace and in chaos, and check the event logs.

Options:
  --bin PATH    The drip binary (default: build one with 'blood build')
  --logs DIR    Also save the event log of each run into DIR, as JSON lines
  -h, --help    Show this help

Needs bash and python3; without --bin, also blood and clang.
USAGE
}

die() {
  printf 'verify-swarm: %s\n' "$1" >&2
  exit 2
}

bin=
logs=
while [ $# -gt 0 ]; do
  case "$1" in
    --bin | --logs)
      if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 needs a value"; fi
      if [ "$1" = --bin ]; then bin=$2; else logs=$2; fi
      shift 2
      ;;
    --bin=?*) bin=${1#*=}; shift ;;
    --logs=?*) logs=${1#*=}; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown argument '$1'; see --help" ;;
  esac
done

type -P python3 >/dev/null || die "python3 is not on PATH"

work=$(mktemp -d "${TMPDIR:-/tmp}/verify-swarm.XXXXXX")
driver=

cleanup() {
  local status=$?
  trap - EXIT
  if [ -n "$driver" ]; then
    # It stops its server and its agents itself.
    kill -TERM "$driver" 2>/dev/null || true
    wait "$driver" 2>/dev/null || true
  fi
  rm -rf -- "$work"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

if [ -z "$bin" ]; then
  type -P blood >/dev/null || die "blood is not on PATH; install it or pass --bin PATH"
  printf 'Building drip.cli.main\n'
  bin=$work/drip
  (cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && blood build drip.cli.main -o "$bin")
fi
if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then die "no executable at $bin"; fi
bin=$(cd -- "$(dirname -- "$bin")" && pwd)/$(basename -- "$bin")
if [ -n "$logs" ]; then
  mkdir -p -- "$logs"
  logs=$(cd -- "$logs" && pwd)
fi

# ------------------------------------------------------------------------------------------------
# The judge
# ------------------------------------------------------------------------------------------------

cat >"$work/checker.py" <<'PY'
"""Judges a drip event log by what is in it. Shares no code with drip.

A log is a list of rows (seq, header, hash, root), as the `events` table holds them. A header is a
list of fields, each written `LENGTH:BYTES;`.
"""

import functools
import sqlite3
import struct

# ---------------------------------------------------------------------------- BLAKE3, from its paper

IV = (0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A, 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19)
PERMUTATION = (2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8)
MIXES = ((0, 4, 8, 12), (1, 5, 9, 13), (2, 6, 10, 14), (3, 7, 11, 15),
         (0, 5, 10, 15), (1, 6, 11, 12), (2, 7, 8, 13), (3, 4, 9, 14))
CHUNK_START, CHUNK_END, PARENT, ROOT = 1, 2, 4, 8
MASK = 0xFFFFFFFF


def compress(chaining, block, counter, length, flags):
    v = [*chaining, *IV[:4], counter & MASK, counter >> 32, length, flags]
    m = struct.unpack("<16I", block)
    for turn in range(7):
        for i, (a, b, c, d) in enumerate(MIXES):
            for word, right, left in ((m[2 * i], 16, 12), (m[2 * i + 1], 8, 7)):
                v[a] = (v[a] + v[b] + word) & MASK
                x = v[d] ^ v[a]
                v[d] = (x >> right | x << (32 - right)) & MASK
                v[c] = (v[c] + v[d]) & MASK
                x = v[b] ^ v[c]
                v[b] = (x >> left | x << (32 - left)) & MASK
        m = [m[i] for i in PERMUTATION]
    return tuple(v[i] ^ v[i + 8] for i in range(8))


def subtree(data, first_chunk, root):
    """The chaining value of `data`, which starts at chunk number `first_chunk`."""
    if len(data) > 1024:
        left = 1024
        while left * 2 < len(data):
            left *= 2
        pair = subtree(data[:left], first_chunk, 0) + subtree(data[left:], first_chunk + left // 1024, 0)
        return compress(IV, struct.pack("<16I", *pair), 0, 64, PARENT | root)
    value, blocks = IV, [data[i:i + 64] for i in range(0, len(data), 64)] or [b""]
    for i, block in enumerate(blocks):
        flags = (CHUNK_START if i == 0 else 0) | (CHUNK_END | root if i == len(blocks) - 1 else 0)
        value = compress(value, block.ljust(64, b"\0"), first_chunk, len(block), flags)
    return value


@functools.lru_cache(maxsize=None)
def blake3(data):
    return struct.pack("<8I", *subtree(data, 0, ROOT))


# Published vectors: the input is the bytes 0, 1, .. 250, 0, 1, ..
for size, digest in ((0, "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"),
                     (1, "2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213"),
                     (1024, "42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7"),
                     (1025, "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444")):
    if blake3(bytes(i % 251 for i in range(size))).hex() != digest:
        raise SystemExit(f"checker: its own BLAKE3 is wrong for {size} bytes")


class Merkle:
    """The root over a growing list of leaves, RFC 6962 style: peaks of full subtrees, joined."""

    def __init__(self):
        self.peaks = []

    def push(self, leaf):
        node, size = blake3(b"\0" + leaf), 1
        while self.peaks and self.peaks[-1][1] == size:
            node, size = blake3(b"\1" + self.peaks.pop()[0] + node), size * 2
        self.peaks.append((node, size))
        root = node
        for peak, _ in reversed(self.peaks[:-1]):
            root = blake3(b"\1" + peak + root)
        return root


# ----------------------------------------------------------------------------------- reading a log


def split(header):
    data, at, fields = header.encode(), 0, []
    while at < len(data):
        colon = data.index(b":", at)
        end = colon + 1 + int(data[at:colon])
        if data[end:end + 1] != b";":
            raise ValueError("a field does not end where it says")
        fields.append(data[colon + 1:end].decode())
        at = end + 1
    return fields


def join(fields):
    return "".join(f"{len(f.encode())}:{f};" for f in fields)


def export(database):
    """The rows of a database that nobody writes to any more."""
    with sqlite3.connect(f"file:{database}?mode=ro", uri=True) as db:
        rows = db.execute("SELECT seq, header, event_hash, merkle_root FROM events ORDER BY seq").fetchall()
    return [{"seq": int(seq), "header": header, "hash": digest, "root": root} for seq, header, digest, root in rows]


class Event:
    """One decoded header. What is particular to its kind becomes an attribute."""

    def __init__(self, header):
        fields = iter(split(header))
        text = lambda: next(fields)
        number = lambda: int(next(fields))
        maybe = lambda read: read() if text() == "some" else None
        labels = lambda: [(text(), text()) for _ in range(number())]
        if text() != "drip.event.v1":
            raise ValueError("not a drip event")
        self.seq, self.at, self.actor, self.cap, self.kind = number(), number(), text(), maybe(text), text()
        kind = self.kind
        self.node = None
        if kind == "StreamCreated":
            self.stream = text()
        elif kind == "PrincipalCreated":
            self.principal, self.person = text(), text() == "person"
            self.owner, self.creator, self.depth = (None, None, 0) if self.person else (text(), text(), number())
        elif kind == "PrincipalRevoked":
            self.principal = text()
        elif kind == "CapabilityMinted":
            self.minted, self.holder, self.parent = text(), text(), maybe(text)
            self.scope = (maybe(text), maybe(text))
            self.rights, self.max_depth, self.expires, self.token = number(), number(), maybe(number), text()
        elif kind == "CapabilityRevoked":
            self.revoked = text()
        elif kind == "NodeCreated":
            self.node, self.parent, self.set, self.clear = text(), maybe(text), labels(), []
        elif kind == "NodeUpdated":
            self.node, self.set, self.clear = text(), labels(), [text() for _ in range(number())]
            text()
        elif kind in ("EdgeAdded", "EdgeRemoved"):
            self.source, self.node, self.edge = text(), text(), text()
        elif kind == "BlockAppended":
            self.node, self.schema = text(), text()
        elif kind == "ClaimAcquired":
            self.node, self.holder, self.claim_cap, self.lease, self.expires = text(), text(), text(), number(), number()
        elif kind == "ClaimRenewed":
            self.node, self.holder, self.lease, self.expires = text(), text(), number(), number()
        elif kind == "ClaimReleased":
            self.node, self.holder, self.lease = text(), text(), number()
        elif kind == "GateDecided":
            self.node, self.approved, self.subject = text(), text() == "approved", number()
        elif kind in ("GateUsed", "PayloadRedacted", "ViewSaved", "ViewDeleted"):
            text()
            if kind == "GateUsed":
                text()
        else:
            raise ValueError(f"unknown kind of event {kind}")
        self.payload, self.previous = text(), text()
        if next(fields, None) is not None:
            raise ValueError("a header has more fields than its kind")


def chain_faults(rows):
    """What is wrong with the numbering, the hashes, the links between them and the roots."""
    previous, merkle, faults = bytes(32).hex(), Merkle(), []
    for i, row in enumerate(rows):
        fields = split(row["header"])
        digest = blake3(row["header"].encode())
        root = merkle.push(digest).hex()
        if row["seq"] != i or fields[1] != str(i):
            faults.append(("chain", f"event {i} is numbered {row['seq']} and {fields[1]}"))
        elif fields[-1] != previous:
            faults.append(("chain", f"event {i} does not follow from the one before it"))
        elif digest.hex() != row["hash"]:
            faults.append(("chain", f"event {i} does not have its hash"))
        elif root != row["root"]:
            faults.append(("chain", f"event {i} does not have its root"))
        else:
            previous = digest.hex()
            continue
        # One break makes all that follows it wrong too.
        break
    return faults


def seal(headers):
    """Rows for `headers`, numbered and hashed afresh, so that only what they say can be wrong."""
    previous, merkle, rows = bytes(32).hex(), Merkle(), []
    for i, fields in enumerate(headers):
        header = join([fields[0], str(i), *fields[2:-1], previous])
        digest = blake3(header.encode())
        previous = digest.hex()
        rows.append({"seq": i, "header": header, "hash": previous, "root": merkle.push(digest).hex()})
    return rows


# ----------------------------------------------------------------------------- the state it amounts to

CLOSED = ("done", "cancelled")


class World:
    """What is so after the events folded so far."""

    def __init__(self):
        self.now, self.streams = 0, set()
        self.labels, self.parent, self.children, self.blockers, self.blocking = {}, {}, {}, {}, {}
        self.leases, self.caps, self.people = {}, {}, {}
        self.dead_caps, self.dead_people = set(), set()

    def fold(self, e):
        self.now = max(self.now, e.at)
        if e.kind == "StreamCreated":
            self.streams.add(e.stream)
        elif e.kind == "PrincipalCreated":
            self.people[e.principal] = e
        elif e.kind == "PrincipalRevoked":
            self.dead_people.add(e.principal)
        elif e.kind == "CapabilityMinted":
            self.caps[e.minted] = e
        elif e.kind == "CapabilityRevoked":
            self.dead_caps.add(e.revoked)
        elif e.kind in ("NodeCreated", "NodeUpdated"):
            if e.kind == "NodeCreated":
                self.labels[e.node] = {}
                if e.parent is not None:
                    self.link(e.parent, e.node, "parent_of")
            self.labels[e.node].update(e.set)
            for key in e.clear:
                self.labels[e.node].pop(key, None)
        elif e.kind == "EdgeAdded":
            self.link(e.source, e.node, e.edge)
        elif e.kind == "EdgeRemoved":
            if e.edge == "blocks":
                self.blockers[e.node].discard(e.source)
                self.blocking[e.source].discard(e.node)
            else:
                self.parent.pop(e.node, None)
                self.children[e.source].discard(e.node)
        elif e.kind == "ClaimAcquired":
            self.leases[e.node] = {"holder": e.holder, "cap": e.claim_cap, "lease": e.lease, "fence": e.seq, "expires_at": e.expires}
        elif e.kind == "ClaimRenewed" and e.node in self.leases:
            self.leases[e.node]["expires_at"] = e.expires
        elif e.kind == "ClaimReleased":
            self.leases.pop(e.node, None)

    def link(self, source, target, kind):
        if kind == "blocks":
            self.blockers.setdefault(target, set()).add(source)
            self.blocking.setdefault(source, set()).add(target)
        else:
            self.parent[target] = source
            self.children.setdefault(source, set()).add(target)

    def status(self, node):
        return self.labels[node].get("status", "backlog")

    def closed(self, node):
        return self.status(node) in CLOSED

    def is_gate(self, node):
        return self.labels[node].get("kind") == "gate"

    def waits_for(self, node):
        """The open issues that hold `node` up."""
        near = self.blockers.get(node, set()) | self.children.get(node, set())
        return sorted(n for n in near if not self.closed(n))

    def chain(self, cap):
        """The capability and all it was granted from, or nothing if a link is missing."""
        found = []
        while cap is not None:
            if cap not in self.caps:
                return []
            found.append(self.caps[cap])
            cap = self.caps[cap].parent
        return found

    def person_dead(self, principal):
        while principal is not None:
            p = self.people.get(principal)
            if p is None or principal in self.dead_people or p.owner in self.dead_people:
                return True
            principal = p.creator
        return False

    def cap_dead(self, cap):
        chain = self.chain(cap)
        return not chain or any(c.minted in self.dead_caps or self.person_dead(c.holder) for c in chain)

    def live_lease(self, node, now):
        lease = self.leases.get(node)
        return lease if lease and now < lease["expires_at"] and not self.cap_dead(lease["cap"]) else None

    def ready(self, node):
        return (not self.closed(node) and self.status(node) not in ("in-review", "in_review") and not self.is_gate(node)
                and not self.live_lease(node, self.now) and not self.waits_for(node) and not self.parked(node))

    def parked(self, node):
        """Whether `node`, or an issue it is below, is in backlog."""
        while node is not None:
            if self.status(node) == "backlog":
                return True
            node = self.parent.get(node)
        return False


# -------------------------------------------------------------------------------------- the rules


def downstream(events, gate):
    """All that waits for `gate`, directly or not, by every link the log ever made."""
    next_to = {}
    for e in events:
        if e.kind == "EdgeAdded" and e.edge == "blocks":
            next_to.setdefault(e.source, set()).add(e.node)
    found, todo = set(), [gate]
    while todo:
        for node in next_to.get(todo.pop(), ()):
            if node not in found:
                found.add(node)
                todo.append(node)
    return found


def judge(rows, issues, gate):
    """Every breach of a rule, as (rule, what happened). `issues` are the keys of the plan.

    chain      events are numbered, linked and hashed, and each has the Merkle root of the log so far
    authority  nobody acts through a capability that is not theirs, has been revoked or has run out
    lease      no issue has two live leases, and a lease number is never used again
    holder     only who holds the lease renews it, releases it or closes the issue
    order      an issue is claimed and closed only when all it waits for is closed
    gate       nothing downstream of the gate is closed before a person approved it
    proof      whoever closes an issue has put a proof on it under the same lease
    once       no issue is closed twice
    finished   in the end every issue of the plan, and the gate, is done
    """
    faults = chain_faults(rows)
    events = [Event(row["header"]) for row in rows]
    behind_gate = downstream(events, gate)
    plan, world = set(issues), World()
    approved, done, proofs, last_lease = False, {}, {}, 0

    def fault(rule, e, what):
        faults.append((rule, f"event {e.seq}: {what}"))

    for e in events:
        if e.cap is not None:
            chain = world.chain(e.cap)
            if not chain or chain[0].holder != e.actor:
                fault("authority", e, f"{e.actor} acts through {e.cap}, which is not theirs")
            elif world.cap_dead(e.cap):
                fault("authority", e, f"{e.actor} acts through {e.cap}, which was revoked")
            elif any(c.expires is not None and c.expires <= e.at for c in chain):
                fault("authority", e, f"{e.actor} acts through {e.cap}, which has run out")

        lease = world.live_lease(e.node, e.at) if e.node else None
        holds = lease is not None and lease["holder"] == e.actor
        if e.kind == "ClaimAcquired":
            if lease:
                fault("lease", e, f"{e.node} is leased to {e.holder} while {lease['holder']} holds it")
            if e.lease <= last_lease and last_lease:
                fault("lease", e, f"lease number {e.lease} is used again")
            last_lease = max(last_lease, e.lease)
            if e.node in plan and world.waits_for(e.node):
                fault("order", e, f"{e.node} is claimed while it waits for {world.waits_for(e.node)}")
            if lease:
                continue
        elif e.kind in ("ClaimRenewed", "ClaimReleased"):
            if not holds or lease["lease"] != e.lease or e.holder != e.actor:
                fault("holder", e, f"{e.actor} has no such lease on {e.node}")
        elif e.kind == "BlockAppended" and e.schema == "proof@1" and lease:
            proofs.setdefault(e.node, set()).add((e.actor, lease["lease"]))
        elif e.kind == "GateDecided" and e.node == gate:
            who = world.people.get(e.actor)
            if who is None or not who.person:
                fault("gate", e, f"{e.actor}, who is no person, decides {gate}")
            else:
                approved = e.approved
        elif e.kind == "NodeUpdated" and dict(e.set).get("status") in CLOSED:
            waits = world.waits_for(e.node)
            if waits:
                fault("order", e, f"{e.node} is closed while it waits for {waits}")
            if e.node == gate and not approved:
                fault("gate", e, f"{gate} is closed though nobody approved it")
            if e.node in behind_gate and not approved:
                fault("gate", e, f"{e.node} is closed before a person approved {gate}")
            if e.node in done:
                fault("once", e, f"{e.node} is closed again, after event {done[e.node]}")
            elif e.node in plan:
                if not holds:
                    fault("holder", e, f"{e.actor} closes {e.node} without its lease")
                elif (e.actor, lease["lease"]) not in proofs.get(e.node, ()):
                    fault("proof", e, f"{e.node} is closed without a proof")
            done.setdefault(e.node, e.seq)
        world.fold(e)

    for node in [*issues, gate]:
        if world.labels.get(node, {}).get("status") != "done":
            faults.append(("finished", f"{node} is not done"))
    return faults


def replay_faults(rows, replays, stream):
    """Where what `/api/v1/replay` said of each event (by its number) is not what the log amounts to."""
    faults, world, merkle = [], World(), Merkle()

    def differ(seq, what, got, want):
        if got != want:
            faults.append(("replay", f"event {seq}: {what} is {got}, not {want}"))

    for row in rows:
        e = Event(row["header"])
        world.fold(e)
        root = merkle.push(blake3(row["header"].encode())).hex()
        past = replays.get(e.seq)
        if past is None:
            faults.append(("replay", f"event {e.seq} was not replayed"))
            continue
        differ(e.seq, "seq", past["seq"], e.seq)
        differ(e.seq, "root", past["root"], root)
        differ(e.seq, "root_ok", past["root_ok"], True)
        differ(e.seq, "the time", past["at"], world.now)
        live = {n: lease for n in world.leases if (lease := world.live_lease(n, world.now))}
        differ(e.seq, "claims", {c["node"]: {k: c[k] for k in ("holder", "cap", "lease", "fence", "expires_at")} for c in past["claims"]}, live)
        differ(e.seq, "people and bots", {a["principal"]: a["is_bot"] for a in past["agents"]},
               {p: not who.person for p, who in world.people.items()})
        # A capability that merely ran out is left out of the answer, and none did in these runs.
        differ(e.seq, "live capabilities", sorted(c["cap"] for a in past["agents"] for c in a["caps"] if c["live"]),
               sorted(c for c in world.caps if not world.cap_dead(c)))
        if stream not in world.streams:
            continue
        mine = {n for n in world.labels if n.rpartition("-")[0] == stream}
        differ(e.seq, "ready", sorted(past["dag"]["ready"]), sorted(n for n in mine if world.ready(n)))
        got = {n["key"]: (n["status"], n["labels"], n["parent"], sorted(n["blocked_by"]), sorted(n["children"]),
                          n["ready"], n["claim"] and n["claim"]["fence"]) for n in past["dag"]["nodes"]}
        want = {n: (world.status(n), world.labels[n], world.parent.get(n), sorted(world.blockers.get(n, ())),
                    sorted(world.children.get(n, ())), world.ready(n), live[n]["fence"] if n in live else None) for n in mine}
        for node in sorted(got.keys() | want.keys()):
            differ(e.seq, node, got.get(node), want.get(node))
    return faults
PY

# ------------------------------------------------------------------------------------------------
# The swarm
# ------------------------------------------------------------------------------------------------

cat >"$work/swarm.py" <<'PY'
"""Runs the swarm and has its log judged: swarm.py BIN WORK LOGS (LOGS may be empty)."""

import copy
import http.client
import itertools
import json
import os
import pathlib
import random
import re
import signal
import subprocess
import sys
import threading
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request

sys.dont_write_bytecode = True
import checker

BIN, WORK, LOGS = sys.argv[1], pathlib.Path(sys.argv[2]), sys.argv[3]
MODERN = "2026-07-28"
ERAS = [MODERN, "2025-11-25", MODERN, "2025-06-18", MODERN, "2025-03-26"]
WORKERS = len(ERAS)
# Until a run is given up, in seconds.
PATIENCE = 90
# On each issue of the plan. The one they are all part of is ready too in the end, but not for a worker.
PLANNED = "plan=swarm"
# How long the lease of the worker that gets killed lasts, in seconds.
SHORT_LEASE = 6

passed = 0


class Wrong(Exception):
    """A check that failed."""


def hide(text):
    return re.sub(r"drip_(?:bot_)?[0-9a-f]{16,}", "drip_(hidden)", str(text))


def section(title):
    print(f"\n{title}", flush=True)


def ok(name):
    global passed
    passed += 1
    print(f"  ok    {name}", flush=True)


def check(name, truth, detail=""):
    if not truth:
        raise Wrong(f"{name}: {detail}" if detail != "" else name)
    ok(name)


def until(what, truth, seconds=20):
    """Waits for `truth()` and returns it."""
    end = time.monotonic() + seconds
    while not (found := truth()):
        if time.monotonic() > end:
            raise Wrong(f"{what}: not after {seconds} s")
        time.sleep(0.05)
    return found


# ------------------------------------------------------------------------------------ the clean room


class Server:
    """A workspace of its own: a HOME, a database, a running `drip up`, and its founder."""

    def __init__(self, name):
        self.room = WORK / name
        for part in ("home", "tmp", "data"):
            (self.room / part).mkdir(parents=True)
        self.database = self.room / "data/drip.db"
        self.log = self.room / "up.log"
        self.url = None
        with open(self.log, "wb") as log:
            self.process = subprocess.Popen(
                [BIN, "up", "--host", "127.0.0.1", "--port", "0", "--db", self.database, "--founder-handle", "founder"],
                env=self.environment(), stdin=subprocess.DEVNULL, stdout=log, stderr=log)
        try:
            found = until("drip up listens", lambda: self.process.poll() is not None or re.search(
                r"^drip: listening on (http://127\.0\.0\.1:(\d+))$", self.log.read_text(), re.M))
            if found is True:
                raise Wrong("drip up: it exited")
            if found[2] == "4747":
                raise Wrong("drip up: took port 4747")
        except BaseException:
            self.kill()
            raise
        self.url, self.port = found[1], int(found[2])
        self.root = re.search(r"drip_[0-9a-f]{64}", self.log.read_text())[0]

    def environment(self, **more):
        """Nothing is inherited: no DRIP_* variable, no XDG directory, not even PATH."""
        env = {"HOME": str(self.room / "home"), "TMPDIR": str(self.room / "tmp"), "USER": "founder", **more}
        if self.url:
            env["DRIP_URL"] = self.url
        return env

    def drip(self, *arguments):
        """What the founder's command answers, as JSON."""
        done = subprocess.run([BIN, *arguments, "--json"], env=self.environment(DRIP_TOKEN=self.root),
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=20)
        if done.returncode:
            raise Wrong(f"drip {arguments[0]}: exit {done.returncode}: {done.stderr}")
        return json.loads(done.stdout)

    def ask(self, method, path, body=None, token=None):
        """The status and the answer of the HTTP API, to the founder unless `token` is given."""
        request = urllib.request.Request(
            f"{self.url}/api/v1{path}", method=method, data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": f"Bearer {token or self.root}", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request, timeout=20) as answer:
                return answer.status, json.load(answer)
        except urllib.error.HTTPError as e:
            return e.code, json.load(e)

    def get(self, path):
        status, answer = self.ask("GET", path)
        if status != 200:
            raise Wrong(f"GET {path}: {status} {answer}")
        return answer

    def stop(self):
        self.process.send_signal(signal.SIGTERM)
        return self.process.wait(15)

    def kill(self):
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait()


class Refused(Exception):
    """A tool that answered with isError."""


class Client:
    """One agent's `drip mcp`, spoken to over its stdin and stdout as MCP clients do."""

    every = []

    def __init__(self, server, name, version, profile=None, token=None):
        self.name, self.version, self.ids, self.busy = name, version, itertools.count(1), threading.Lock()
        identity = ["--profile", profile] if profile else []
        self.process = subprocess.Popen(
            [BIN, "mcp", *identity], env=server.environment(**({"DRIP_TOKEN": token} if token else {})),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, encoding="utf-8")
        Client.every.append(self)
        about = {"name": name, "version": "1"}
        if version == MODERN:
            prefix = "io.modelcontextprotocol/"
            self.meta = {"_meta": {prefix + "protocolVersion": version, prefix + "clientInfo": about, prefix + "clientCapabilities": {}}}
        else:
            self.meta = {}
            agreed = self.request("initialize", {"protocolVersion": version, "capabilities": {}, "clientInfo": about})
            if agreed["protocolVersion"] != version:
                raise Wrong(f"{name}: asked for MCP {version}, got {agreed['protocolVersion']}")
            self.send({"method": "notifications/initialized"})

    def send(self, message):
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
        self.process.stdin.flush()

    def request(self, method, params):
        with self.busy:
            number = next(self.ids)
            self.send({"id": number, "method": method, "params": {**params, **self.meta}})
            line = self.process.stdout.readline()
        if not line:
            raise Wrong(f"{self.name}: drip mcp ended")
        answer = json.loads(line)
        if answer.get("id") != number or "result" not in answer:
            raise Wrong(f"{self.name}: {method}: {line}")
        return answer["result"]

    def call(self, tool, **arguments):
        result = self.request("tools/call", {"name": tool, "arguments": arguments})
        if result["isError"]:
            raise Refused(result["content"][0]["text"])
        return result["structuredContent"]

    def refused(self, tool, **arguments):
        """The code of the refusal that this call must meet."""
        try:
            answer = self.call(tool, **arguments)
        except Refused as e:
            return json.loads(str(e))["code"]
        raise Wrong(f"{self.name}: {tool} was not refused: {answer}")

    def kill(self):
        """As when its machine dies: it gets to tell nobody."""
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait()

    def close(self):
        """As an MCP client does: it closes stdin, and the server ends by itself."""
        self.process.stdin.close()
        return self.process.wait(10)


class Pulse(threading.Thread):
    """Follows /pulse/stream. `cut` drops the connection; it then comes back for what it missed."""

    def __init__(self, server):
        super().__init__(daemon=True)
        self.server, self.seqs, self.frames, self.snapshots, self.cuts = server, [], [], 0, 0
        self.start_after, self.ended, self.socket, self.error = None, False, None, None
        self.allowed = threading.Event()
        self.allowed.set()
        self.start()
        until("the pulse stream opens", lambda: self.snapshots or self.error)

    def run(self):
        while not self.ended:
            self.allowed.wait()
            try:
                self.listen()
            except (OSError, http.client.HTTPException, ValueError):
                # Cut: it goes on from the last event it has.
                continue
            except Exception as e:
                self.error = e
                return

    def listen(self):
        connection = http.client.HTTPConnection("127.0.0.1", self.server.port, timeout=30)
        headers = {"Authorization": f"Bearer {self.server.root}"}
        last = self.seqs[-1] if self.seqs else self.start_after
        if last is not None:
            headers["Last-Event-ID"] = str(last)
        try:
            connection.connect()
            self.socket = connection.sock
            connection.request("GET", "/pulse/stream", headers=headers)
            answer = connection.getresponse()
            if answer.status != 200:
                raise Wrong(f"/pulse/stream: {answer.status}")
            frame = {}
            while line := answer.readline():
                line = line.decode().rstrip("\r\n")
                if line:
                    name, _, value = line.partition(":")
                    frame[name] = value.strip()
                    continue
                self.take(frame)
                frame = {}
        finally:
            connection.close()

    def take(self, frame):
        if frame.get("event") == "snapshot":
            self.snapshots += 1
            if self.start_after is None:
                self.start_after = json.loads(frame["data"])["cursor"]
        elif frame.get("event") == "pulse":
            if frame.get("id"):
                self.seqs.append(int(frame["id"]))
            self.frames.append(json.loads(frame["data"]))

    def cut(self, node):
        """Drops the connection, and lets a note on `node` pass before it is back."""
        before = self.snapshots
        self.cuts += 1
        self.allowed.clear()
        self.socket.shutdown(2)
        missed = self.server.drip("note", node, f"Said while the pulse was cut ({self.cuts})")["seq"]
        if missed in self.seqs:
            raise Wrong("the pulse stream was not cut")
        self.allowed.set()
        until("the cut pulse stream comes back", lambda: self.snapshots > before or self.error)

    def finish(self, last):
        """Stops once event `last` has come."""
        until(f"the pulse brings event {last}", lambda: self.error or (self.seqs and self.seqs[-1] >= last))
        self.ended = True
        self.socket.shutdown(2)
        self.join(10)
        if self.error:
            raise self.error


# -------------------------------------------------------------------------------------------- the plan


def make_plan(planner, root):
    """Creates 30 issues below `root`, and a gate. Returns their keys, the gate and what it holds up.

    A front of 6 and a second row of 6 lead to one release, which waits for a person. Behind it come 8
    more. A side line of 9, in 3 chains, has nothing to do with the gate.
    """
    issues = []

    def issue(title, needs=()):
        given = {"title": title, "body": f"Done when {title} is done.", "parent": root, "labels": [PLANNED],
                 "idem": f"plan-{len(issues)}"}
        if needs:
            given["needs"] = list(needs)
        issues.append(planner.call("drip_create", **given)["created"][0]["key"])
        return issues[-1]

    front = [issue(f"front {i}") for i in range(6)]
    second = [issue(f"second {i}", {front[i], front[(i + 1) % 6]}) for i in range(6)]
    release = issue("release", second)
    after = [issue(f"after {i}", [release]) for i in range(4)]
    after += [issue(f"wrap up {i}", {after[i], after[(i + 1) % 4]}) for i in range(4)]
    for i in range(3):
        last = issue(f"side {i}.0")
        for j in (1, 2):
            last = issue(f"side {i}.{j}", [last])
    gate = planner.call("drip_create", title="Release it?", body="All that comes before it is done.", labels=["kind=gate"], parent=root,
                        blocks=[release], idem="gate")["created"][0]["key"]
    return issues, gate, {release, *after}


class Swarm:
    """What the agents of one run share."""

    def __init__(self, server, root):
        self.server, self.root = server, root
        self.over, self.errors, self.completed, self.threads = threading.Event(), [], {}, []
        # Every handoff@1 a worker found on an issue it took over: {issue: (worker, text)}.
        self.handoffs = {}

    def spawn(self, planner, name, version):
        """A worker as the planner's answer describes it: the MCP entry with the saved profile."""
        bot = planner.call("drip_spawn", action="spawn", handle=name, under=self.root, idem=f"spawn-{name}")
        client = Client(self.server, name, version, profile=bot["mcp"]["args"][-1])
        client.bot = bot
        return client

    def start(self, action, *arguments):
        def guarded():
            try:
                action(*arguments)
            except Exception as e:
                if not isinstance(e, Wrong):
                    traceback.print_exc()
                self.errors.append(e)
        thread = threading.Thread(target=guarded, daemon=True)
        self.threads.append(thread)
        thread.start()

    def take(self, client, **more):
        """The next ready issue, or nothing."""
        got = client.call("drip_claim", action="claim_ready", under=self.root, labels=[PLANNED], wait_seconds=1, idem=f"take-{client.name}-{next(client.ids)}", **more)
        return got if got["held"] else None

    def work(self, client):
        """What a worker does until the run is over: claim, read, note, prove, complete."""
        chance = random.Random(client.name)
        while not self.over.is_set():
            got = self.take(client, ttl=60)
            if not got:
                continue
            node, fence = got["key"], got["fence"]
            seen = client.call("drip_query", mode="show", key=node)
            for block in seen["notes"]:
                if block["schema"] == "handoff@1":
                    self.handoffs[node] = (client.name, block["body"])
            time.sleep(chance.uniform(0.01, 0.08))
            if chance.random() < 0.3:
                client.call("drip_claim", action="renew", key=node, fence=fence, ttl=60)
            client.call("drip_note", key=node, schema="finding@1", body=f"{client.name} looked into it", fence=fence)
            client.call("drip_note", key=node, schema="proof@1", body=f"Done by {client.name}: true, exit 0", fence=fence)
            client.call("drip_edit", key=node, status="done", fence=fence, idem=f"done-{node}")
            self.completed.setdefault(client.name, []).append(node)

    def nodes(self):
        if self.errors:
            raise self.errors[0]
        return {n["key"]: n for n in self.server.get(f"/streams/{self.root.rpartition('-')[0]}/nodes")}

    def until_done(self, issues):
        until(f"{len(issues)} issues are done", lambda: all(n["status"] == "done" for k, n in self.nodes().items() if k in issues), PATIENCE)

    def end(self):
        self.over.set()
        for thread in self.threads:
            thread.join(30)
            if thread.is_alive():
                raise Wrong("a worker did not stop")
        if self.errors:
            raise self.errors[0]


def open_gate(swarm, planner, worker, issues, gate, held):
    """Sees that the gate holds, tries to get past it as a bot, and approves it as a person."""
    server = swarm.server
    swarm.until_done(set(issues) - held)
    # Long enough for any worker that could go on to do so: each asks again within a second.
    time.sleep(1.5)
    nodes = swarm.nodes()
    check(f"{len(issues) - len(held)} issues get done, and the {len(held)} behind the gate wait",
          all(nodes[k]["status"] == "todo" and not nodes[k]["claim"] for k in held))
    check("the planner sees that nobody approved", planner.call("drip_gate", action="check", key=gate)["standing"] == "gate_pending")
    waiting = [g for g in server.get("/gates") if g["key"] == gate]
    check("the gate awaits a person", len(waiting) == 1 and waiting[0]["awaiting"], waiting)
    verdict = {"approve": True, "subject_seq": waiting[0]["subject_seq"], "comment": "Go"}
    bot = server.drip("spawn", "impostor", "--under", swarm.root)
    status, answer = server.ask("POST", f"/gates/{gate}/decide", verdict, token=bot["token"])
    check("a bot cannot approve it", status == 403, f"{status} {answer}")
    worker.refused("drip_claim", action="claim", key=gate)
    ok("nor claim it over MCP")
    status, answer = server.ask("POST", f"/gates/{gate}/decide", verdict)
    check("the founder approves it", status == 200, f"{status} {answer}")
    check("the planner sees the approval", planner.call("drip_gate", action="check", key=gate)["approved"])
    return answer["seq"]


def judged(server, swarm_name, issues, gate, stream):
    """Replays every event, stops the server, and has the log judged. Returns its rows and the replays."""
    length = server.get("/verify-log")["len"]
    replays = {}
    for seq in range(length):
        status, answer = server.ask("GET", f"/replay?at={seq}&stream={stream}")
        if status == 404:
            # The stream was not there yet.
            status, answer = server.ask("GET", f"/replay?at={seq}")
        if status != 200:
            raise Wrong(f"/replay?at={seq}: {status} {answer}")
        replays[seq] = answer
    verified = server.get("/verify-log")
    check("drip up exits 0 on SIGTERM", server.stop() == 0)

    rows = checker.export(server.database)
    if LOGS:
        with open(pathlib.Path(LOGS) / f"{swarm_name}.jsonl", "w") as out:
            out.writelines(json.dumps(row) + "\n" for row in rows)
    check(f"the log holds the {length} events that were replayed", len(rows) == length == verified["len"], len(rows))
    faults = checker.judge(rows, issues, gate)
    check("the log breaks no rule", not faults, "\n".join(f"{rule}: {what}" for rule, what in faults))
    check(f"its root is the one the server gives: {rows[-1]['root']}", rows[-1]["root"] == verified["root"], verified)
    faults = checker.replay_faults(rows, replays, stream)
    check(f"all {length} replays have the root and the state that the log amounts to", not faults,
          "\n".join(what for _, what in faults[:10]))
    return rows, replays


# -------------------------------------------------------------------------------------------- the runs


def found(name, stream):
    """A workspace with a stream and the issue the whole plan is part of."""
    server = Server(name)
    try:
        server.drip("stream", stream, "Swarm")
        return server, server.drip("new", "Ship it", "--stream", stream)["node"]
    except BaseException:
        server.kill()
        raise


def spawn_planner(server, root, name, version):
    bot = server.drip("spawn", name, "--under", root, "--depth", "1", "--rights", "read,write,claim,spawn_issue,spawn_bot")
    client = Client(server, name, version, token=bot["token"])
    client.bot = bot
    return client


def peace():
    section(f"1. {WORKERS} agents, 30 issues, one gate")
    server, root = found("peace", "SWARM")
    try:
        pulse = Pulse(server)
        planner = spawn_planner(server, root, "planner", MODERN)
        issues, gate, held = make_plan(planner, root)
        check("a planner lays out 30 issues and a gate over MCP", len(set(issues)) == 30, issues)
        swarm = Swarm(server, root)
        workers = [swarm.spawn(planner, f"worker-{i}", version) for i, version in enumerate(ERAS)]
        ok(f"it spawns {WORKERS} workers, which speak MCP {', '.join(sorted(set(ERAS)))}")
        for worker in workers:
            swarm.start(swarm.work, worker)
        open_gate(swarm, planner, workers[0], issues, gate, held)
        swarm.until_done(issues)
        swarm.end()
        check("every issue was completed by one worker, once", sorted(sum(swarm.completed.values(), [])) == sorted(issues), swarm.completed)
        check("every worker did some of them", len(swarm.completed) == WORKERS, {k: len(v) for k, v in swarm.completed.items()})
        for worker in workers:
            ended = planner.call("drip_spawn", action="revoke", cap=worker.bot["cap"])
            if ended["profiles_removed"] != [worker.bot["profile"]]:
                raise Wrong(f"revoking {worker.name}: {ended}")
        ok("the planner revokes them all, and their profiles are gone")
        check("every drip mcp exits 0 when its client leaves", all(c.close() == 0 for c in [planner, *workers]))
        last = server.get("/verify-log")["len"] - 1
        pulse.finish(last)
        check("the pulse brought every event once, in order", pulse.seqs == list(range(pulse.start_after + 1, last + 1)), pulse.seqs)
        return judged(server, "peace", issues, gate, "SWARM"), issues, gate
    finally:
        server.kill()


def chaos():
    section("2. The same with a killed worker, a revoked planner and a cut pulse")
    server, root = found("chaos", "CHAOS")
    try:
        pulse = Pulse(server)
        planner = spawn_planner(server, root, "planner", "2025-11-25")
        doomed_planner = spawn_planner(server, root, "doomed-planner", MODERN)
        issues, gate, held = make_plan(planner, root)
        swarm = Swarm(server, root)
        victim, *steady = [swarm.spawn(planner, f"steady-{i}", version) for i, version in enumerate(ERAS[:4])]
        children = [swarm.spawn(doomed_planner, f"doomed-{i}", version) for i, version in enumerate(ERAS[4:])]

        # Each of the doomed takes an issue first, so that what they leave behind is known.
        lost = swarm.take(victim, ttl=SHORT_LEASE)
        victim.call("drip_note", key=lost["key"], schema="handoff@1", body="Half done; the rest is left.", fence=lost["fence"])
        orphaned = {}
        for child in children:
            got = swarm.take(child, ttl=600)
            child.call("drip_note", key=got["key"], schema="handoff@1", body=f"{child.name} was here.", fence=got["fence"])
            orphaned[got["key"]] = (child, got["fence"])

        for worker in steady:
            swarm.start(swarm.work, worker)
        victim.kill()
        ok(f"a worker is killed with kill -9 while it holds {lost['key']}")
        nodes = swarm.nodes()
        check("its lease is still there", nodes[lost["key"]]["claim"] and nodes[lost["key"]]["claim"]["fence"] == lost["fence"])
        until("the swarm is at work", lambda: swarm.nodes() and swarm.completed)
        pulse.cut(root)

        check("the bots of the other planner hold leases", all(swarm.nodes()[n]["claim"] for n in orphaned))
        revoked = server.drip("revoke", doomed_planner.bot["cap"])["seq"]
        for node, (child, fence) in orphaned.items():
            child.refused("drip_edit", key=node, status="done", fence=fence)
            child.refused("drip_claim", action="renew", key=node, fence=fence)
            child.refused("drip_query", mode="status")
        doomed_planner.refused("drip_query", mode="status")
        ok("once that planner is revoked, it and its bots can do nothing, though they hold the fences")
        pulse.cut(root)

        # The dead worker comes back after its lease ran out, with the fence it remembers.
        until(f"the lease on {lost['key']} runs out and another worker finishes it",
              lambda: swarm.nodes()[lost["key"]]["status"] == "done", SHORT_LEASE + 20)
        zombie = Client(server, "zombie", victim.version, profile=victim.bot["profile"])
        zombie.refused("drip_edit", key=lost["key"], status="done", fence=lost["fence"])
        ok("the killed worker comes back with its old fence, and is refused")
        zombie.close()
        until("the orphaned issues are finished", lambda: all(swarm.nodes()[n]["status"] == "done" for n in orphaned))

        open_gate(swarm, planner, steady[0], issues, gate, held)
        pulse.cut(root)
        swarm.until_done(issues)
        swarm.end()
        check(f"the {len(steady)} workers that are left finish the plan", sorted(sum(swarm.completed.values(), [])) == sorted(issues), swarm.completed)
        want = {lost["key"]: "Half done; the rest is left.", **{n: f"{c.name} was here." for n, (c, _) in orphaned.items()}}
        got = {n: swarm.handoffs.get(n, (None, None))[1] for n in want}
        check("whoever took over an interrupted issue saw its handoff@1", got == want, got)
        for client in [planner, doomed_planner, *steady, *children]:
            client.close()

        last = server.get("/verify-log")["len"] - 1
        pulse.finish(last)
        check(f"the pulse was cut {pulse.cuts} times, and still brought every event once, in order",
              pulse.seqs == list(range(pulse.start_after + 1, last + 1)), pulse.seqs)
        beat = next(f["cap"] for f in pulse.frames if f["seq"] == revoked)
        check("the pulse told who died with the planner, and which issues that freed",
              set(beat["died"]) == {c.bot["cap"] for c in [doomed_planner, *children]} and set(beat["freed"]) == set(orphaned), beat)

        rows, replays = judged(server, "chaos", issues, gate, "CHAOS")
        events = [checker.Event(row["header"]) for row in rows]
        first, again = [e for e in events if e.kind == "ClaimAcquired" and e.node == lost["key"]]
        renewed = [e for e in events if e.kind in ("ClaimRenewed", "ClaimReleased") and e.node == lost["key"] and e.seq < again.seq]
        check("the log says that the killed worker's issue was taken over only after its lease ran out",
              again.at >= first.expires and again.holder != first.holder and not renewed, f"{first.expires} {again.at}")
        for node in orphaned:
            first, again = [e for e in events if e.kind == "ClaimAcquired" and e.node == node]
            check(f"and that {node} was taken over after the revocation, long before its lease ran out",
                  revoked < again.seq and again.at < first.expires, f"{revoked} {again.seq}")
        return (rows, replays), issues, gate, {c.bot["principal"]: c.bot["cap"] for c in children}
    finally:
        server.kill()


# ------------------------------------------------------------------------------- judging the judge


def broken_logs(rows, replays, issues, gate, stream, dead):
    """Breaks the log of a good run in one way after another. The judge must name the rule each time.

    Those that `seal` numbered and hashed afresh are sound as a chain: only what they say is wrong.
    """
    headers = [checker.split(row["header"]) for row in rows]
    events = [checker.Event(row["header"]) for row in rows]

    def where(truth):
        found = [e.seq for e in events if truth(e)]
        if not found:
            raise Wrong("the log lacks an event that a test of the checker needs")
        return found

    def is_done(e):
        return e.kind == "NodeUpdated" and dict(e.set).get("status") == "done"

    # Header fields: domain, seq, at, actor, "some", cap, kind, then those of the kind.
    ACTOR, CAP, KIND = 3, 5, 6
    closes = [e for e in events if is_done(e) and e.node in issues]
    final, early = closes[-1], closes[0]
    behind = checker.downstream(events, gate)
    first_behind = next(e for e in closes if e.node in behind)
    decided = where(lambda e: e.kind == "GateDecided" and e.node == gate)[0]
    claim = where(lambda e: e.kind == "ClaimAcquired" and e.node == final.node)[-1]
    # Completing an issue ends its lease.
    release = where(lambda e: e.kind == "ClaimReleased" and e.node == final.node)[-1]
    other = next(e for e in events if e.kind == "ClaimAcquired" and e.holder != final.actor and e.holder not in dead)
    now, bot, bot_cap = headers[final.seq][2], *next(iter(dead.items()))

    def without(*seqs):
        return checker.seal(h for i, h in enumerate(headers) if i not in seqs)

    def with_after(seq, *more):
        return checker.seal(headers[:seq + 1] + list(more) + headers[seq + 1:])

    def changed(seq, **fields):
        new = list(headers[seq])
        for name, value in fields.items():
            new[{"actor": ACTOR, "cap": CAP}[name]] = value
        return checker.seal(headers[:seq] + [new] + headers[seq + 1:])

    def tampered(seq, key, value):
        out = copy.deepcopy(rows)
        out[seq][key] = value
        return out

    def by_other(seq, lease=None):
        """Event `seq` as if somebody else had done it, for a claim with another lease number."""
        new = list(headers[seq])
        new[ACTOR], new[CAP] = other.actor, other.cap
        if lease is not None:
            new[KIND + 2:KIND + 5] = [other.actor, other.cap, str(lease)]
        return new

    most = max(e.lease for e in events if e.kind == "ClaimAcquired")
    # The founder makes the first issue that was done wait for the last one.
    link = [*headers[early.seq][:ACTOR], headers[decided][ACTOR], "some", headers[decided][CAP],
            "EdgeAdded", final.node, early.node, "blocks", *headers[release][-2:]]
    middle = len(rows) // 2
    good = checker.judge(rows, issues, gate) + checker.replay_faults(rows, replays, stream)
    check("the judge has nothing against the log as it is", not good, good[:3])
    check("nor against it sealed afresh", checker.seal(headers) == rows)

    def note(*start):
        return [*start, "BlockAppended", final.node, "comment@1", *headers[final.seq][-2:]]

    unlink = [*link[:KIND], "EdgeRemoved", *link[KIND + 1:]]
    early_claim = where(lambda e: e.kind == "ClaimAcquired" and e.node == early.node)[-1]
    finding = next(e for e in events if e.kind == "BlockAppended" and e.schema == "finding@1" and e.cap != other.cap)
    proofs = where(lambda e: e.kind == "BlockAppended" and e.schema == "proof@1" and e.node == final.node)
    twice = by_other(claim, most + 1)
    twice[KIND + 5] = str(int(now) + 60)

    # The rule, what was done to the log, what the judge has to say, and the log.
    logs = [
        ("chain", "a header changed after the fact", "does not have its hash",
         tampered(middle, "header", rows[middle]["header"].replace(events[middle].actor, bot))),
        ("chain", "a hash that is not the header's", "does not have its hash", tampered(middle, "hash", rows[middle - 1]["hash"])),
        ("chain", "a Merkle root of another moment", "does not have its root", tampered(middle, "root", rows[middle - 1]["root"])),
        ("chain", "a link to another event", "does not follow from",
         tampered(middle, "header", checker.join([*headers[middle][:-1], rows[middle - 2]["hash"]]))),
        ("chain", "an event left out", "is numbered", rows[:middle] + rows[middle + 1:]),
        ("once", "an issue done twice", "is closed again", with_after(release, twice, by_other(final.seq))),
        ("finished", "an issue that is never done", f"{final.node} is not done", without(final.seq)),
        ("proof", "an issue done without proof", "without a proof", without(*proofs)),
        ("lease", "a second lease on an issue that is held", "holds it", with_after(claim, by_other(claim, most + 1))),
        ("lease", "a lease number used again", "is used again", with_after(release, by_other(claim, events[claim].lease))),
        ("holder", "an issue done by who does not hold it", "without its lease", changed(final.seq, actor=other.actor, cap=other.cap)),
        ("holder", "a lease released by who does not hold it", "has no such lease", changed(release, actor=other.actor, cap=other.cap)),
        ("order", "an issue done before what it waits for", "is closed while it waits", with_after(early.seq - 1, link)),
        ("order", "an issue claimed before what it waits for is done", "is claimed while it waits",
         checker.seal(headers[:early_claim] + [link, headers[early_claim], unlink] + headers[early_claim + 1:])),
        ("gate", "a gate closed without approval", f"{gate} is closed though nobody approved", without(decided)),
        ("gate", "work behind the gate done before the approval", f"{first_behind.node} is closed before a person approved", checker.seal(
            headers[:decided] + headers[decided + 1:first_behind.seq + 1] + [headers[decided]] + headers[first_behind.seq + 1:])),
        ("gate", "an approval by a bot", "who is no person", changed(decided, actor=other.actor, cap=other.cap)),
        ("authority", "a bot that writes after its planner was revoked", "which was revoked",
         with_after(final.seq - 1, note(*headers[final.seq][:ACTOR], bot, "some", bot_cap))),
        ("authority", "a bot that writes after its time", "which has run out",
         checker.seal([*headers, note(*headers[final.seq][:2], str(int(now) + 86400), other.actor, "some", other.cap)])),
        ("authority", "a capability used by who does not hold it", "which is not theirs", changed(finding.seq, cap=other.cap)),
    ]
    for rule, what, complaint, log in logs:
        faults = checker.judge(log, issues, gate)
        check(f"it finds {what}: {rule}", any(r == rule and complaint in told for r, told in faults), faults[:5] or "it found nothing")
        # A log that was sealed afresh is sound as a chain, or finding fault with it would prove nothing.
        if rule != "chain" and any(r == "chain" for r, _ in faults):
            raise Wrong(f"the log with {what} is broken as a chain")

    def replay_with(change):
        out = {**replays, middle: copy.deepcopy(replays[middle])}
        change(out)
        return out

    def other_status(out):
        out[middle]["dag"]["nodes"][1]["status"] = "cancelled"

    for what, bad in [
        ("a replay that is missing", replay_with(lambda out: out.pop(middle))),
        ("a replay with the root of another moment", replay_with(lambda out: out[middle].update(root=rows[middle - 1]["root"]))),
        ("a replay that admits its root is wrong", replay_with(lambda out: out[middle].update(root_ok=False))),
        ("a replay with another status", replay_with(other_status)),
        ("a replay with another ready issue", replay_with(lambda out: out[middle]["dag"]["ready"].append(gate))),
        ("a replay that forgets the leases", replay_with(lambda out: out[middle].update(claims=[]))),
        ("a replay that forgets a bot", replay_with(lambda out: out[middle]["agents"].pop())),
    ]:
        faults = checker.replay_faults(rows, bad, stream)
        check(f"it finds {what}", faults and all(what.startswith(f"event {middle}") for _, what in faults), faults[:3])


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        (rows, _), *_ = peace()
        (chaos_rows, replays), issues, gate, dead = chaos()
        section("3. Can the judge be fooled?")
        broken_logs(chaos_rows, replays, issues, gate, "CHAOS", dead)
    except (Wrong, Refused, subprocess.TimeoutExpired) as e:
        print(f"  FAIL  {hide(e)[:4000]}", file=sys.stderr)
        for log in sorted(WORK.glob("*/up.log")):
            print(f"\nServer log, {log.parent.name}:\n{hide(log.read_text())[-2000:]}", file=sys.stderr)
        return 1
    finally:
        for client in Client.every:
            client.kill()
    for name, log in (("peace", rows), ("chaos", chaos_rows)):
        print(f"\n{name}: {len(log)} events, root {log[-1]['root']}", end="")
    print(f"\n\nAll {passed} checks passed.")
    return 0


sys.exit(main())
PY

# In the background, so that a signal to this script is not left waiting for it.
python3 -B "$work/swarm.py" "$bin" "$work" "$logs" &
driver=$!
status=0
wait "$driver" || status=$?
driver=
exit "$status"
