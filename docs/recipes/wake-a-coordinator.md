# Wake a coordinator and resume after a crash

**You end up with** a coordinator loop that sleeps on `drip inbox --after SEQ --wait` and `drip wait --ready`, saves its cursor (`cursor` and `at`) to disk, crashes while a worker finishes work, restarts from the saved cursor without missing an event, and handles lease expiry without duplicate alerts.

See also: [Recipes](../recipes.md), `drip inbox --help`, `drip wait --help`.

## Prerequisites

- A running drip server, stream `ENG`, a coordinator bot `coord` scoped to `ENG`, a two-step chain (`ENG-2 blocks ENG-3`) under milestone `ENG-1`, and a leaf worker `worker-lex` scoped to `ENG-2`:

```sh
drip stream ENG "Engineering" && drip stream --default ENG
drip spawn coord --stream ENG --rights read,write,claim,spawn_issue,spawn_bot --depth 1 --ttl 8h --save-profile coord
drip --profile coord new "Ship parser" --milestone --stream ENG
drip --profile coord new "Implement lexer" --parent ENG-1
drip --profile coord new "Implement parser" --parent ENG-1
drip --profile coord link ENG-2 ENG-3
drip --profile coord spawn worker-lex --under ENG-2 --rights read,write,claim --depth 0 --ttl 2h --save-profile worker-lex
```

## 1. Take an initial inbox snapshot and persist the cursor

Nothing in `drip inbox` is marked as read on the server; your saved `cursor` (and optional `at`) is the bookmark.

```sh
drip --profile coord inbox ENG
```

Observed output:

```text
ENG-2  [backlog]  (ready)  Implement lexer
next: drip inbox ENG --wait 10m --after 10
```

For scripts, pass `--json` and save `cursor` (and `at` when non-null) to a file such as `.coord-cursor`:

```sh
drip --profile coord inbox ENG --json
```

```json
{"items":[{"node":"ENG-2","title":"Implement lexer","reasons":["ready"],"latest_seq":6,"latest_at":1798338924,"snippet":"","status":"backlog","ready":true,"claimed_by":null}],"cursor":10,"at":null,"total":1}
```

Save `cursor=10`.

## 2. Sleep until a worker mentions or notes an issue

Run `drip inbox` with `--after` and `--wait`. The server holds the connection and returns as soon as an inbox item arrives:

```sh
drip --profile coord inbox ENG --after 10 --wait 5s
```

While `coord` is waiting, `worker-lex` claims `ENG-2` and mentions `@coord`:

```sh
drip --profile worker-lex claim ENG-2 --json   # fence=11
drip --profile worker-lex note ENG-2 "@coord lexer hits ambiguous string escape; need ruling" --fence 11
```

`coord`'s waiting command wakes immediately with exit `0`:

```text
ENG-2  [backlog]  (mention, steering_note)  Implement lexer
    @coord lexer hits ambiguous string escape; need ruling
next: drip inbox ENG --wait 10m --after 12
```

Update the saved cursor to `12` only **after** you handle the batch.

## 3. Crash the coordinator, let the worker finish, and resume

Suppose the coordinator process exits right after saving `cursor=12`. While it is offline, `worker-lex` submits proof, marks `ENG-2` `in-review`, and releases the lease:

```sh
drip --profile worker-lex note ENG-2 proof@1 "unit tests pass: 14/14 (exit 0)" --fence 11
drip --profile worker-lex edit ENG-2 --status in-review --fence 11
drip --profile worker-lex release ENG-2 --fence 11
```

When the coordinator restarts, it passes its saved `--after 12`:

```sh
drip --profile coord inbox ENG --after 12
```

Observed output:

```text
ENG-2  [in-review]  (review)  Implement lexer
next: drip inbox ENG --wait 10m --after 15
```

Because `coord` created `ENG-2` and another principal moved it to `in-review`, the server surfaces `review` immediately with zero missed transitions. Advance the saved cursor to `15`.

## 4. Wake on the Ready Frontier with `drip wait --ready`

When you want to react specifically to newly unblocked work without claiming it, use `drip wait --ready`. Watch the exit codes — `inbox --wait` and `wait --ready` differ on timeout:

```sh
# Empty inbox timeout exits 0
drip --profile coord inbox ENG --after 15 --wait 1s
# nothing new
# next: drip inbox ENG --wait 10m --after 15
# exit 0

# wait --ready timeout exits 5
drip --profile coord wait --ready ENG --under ENG-1 --timeout 1s
# drip: nothing became ready within 1s
# exit 5
```

Now listen with `drip wait --ready` while `coord` claims and closes `ENG-2`:

```sh
drip --profile coord wait --ready ENG --under ENG-1 --timeout 5s
```

In parallel:

```sh
drip --profile coord claim ENG-2 --json   # fence=16
drip --profile coord done ENG-2 --fence 16
```

`drip wait --ready` wakes immediately (exit `0`) with the newly unblocked downstream issue:

```text
ENG-3  [backlog]  [READY]  Implement parser
next: drip claim --ready ENG --under ENG-1
```

## 5. Preserve `--at TIME` when a lease expires

Lease expiry writes no new event to the log, so `cursor` does not advance when a lease runs out. Instead, `drip inbox` emits `--at TIME` (`at` in `--json`).

```sh
# Claim ENG-3 with a 2-second lease and let it expire
drip --profile coord claim ENG-3 --ttl 2s
sleep 3
drip --profile coord inbox ENG --after 15
```

Observed output:

```text
ENG-3  [backlog]  (ready)  Implement parser
next: drip inbox ENG --wait 10m --after 19 --at 1798338933
```

And in `--json`:

```json
{"items":[{"node":"ENG-3","title":"Implement parser","reasons":["ready"],"latest_seq":19,"latest_at":1798338930,"snippet":"","status":"backlog","ready":true,"claimed_by":null}],"cursor":19,"at":1798338933,"total":1}
```

Pass **both** `--after 19 --at 1798338933` on the next call; omitting `--at` will re-report `ENG-3` on every wake until another event advances `cursor`.

## Limits

- **Verified:** All commands, outputs, and exit codes above (`inbox --after --wait` waking on mention/steering note, post-crash resume catching `review` from saved cursor `12`, timeout exit code `0` for `inbox --wait` vs `5` for `wait --ready`, `wait --ready` waking on `done`, and `--at TIME` emitted after a `2s` lease expiry) were executed live against an isolated scratch `drip 0.5.0` server.
- **Not verified:** Multi-minute waits (`--wait 10m`) or server restarts mid-wait (a dropped connection during `--wait` exits `1`; retry with the same saved `--after` and `--at`).
- **Gotchas observed:**
  - `review` items appear in `drip inbox` only for issues **you created** that **someone else** set to `in-review`. If the coordinator did not create the issue, use `drip ls --status in-review` instead.
  - Because `drip inbox` never marks items read, save the new `cursor` (and `at`, if present) only after your handler finishes processing the batch — otherwise a crash mid-handler skips that batch.
  - Keep `--wait` / `--timeout` shorter than any shell or tool execution timeout.
