# Move a drip server to Fly.io

You end up with one always-on Fly machine in `sjc` serving drip over HTTPS, its database on a persistent volume, every event and attachment carried over, and your CLI profiles pointing at it.

The repository root has the two files this uses: [`Dockerfile`](https://github.com/escherize/drip/blob/main/Dockerfile) installs a released binary after checking it against the release's `SHA256SUMS.txt`, and [`fly.toml`](https://github.com/escherize/drip/blob/main/fly.toml) describes the machine.

**Downtime.** `drip backup` copies a running server's database, so you can rehearse all of this with the old server up. The final cutover needs a short write freeze, from stopping the old server (step 4) until the new one answers (step 5). Anything written to the old server after the final backup is lost, because two copies of a log cannot be merged.

## Before you start

- Install [`flyctl`](https://fly.io/docs/flyctl/install/) and run `fly auth login`.
- Use a fresh clone. `fly deploy` can send the directory it runs in to a remote builder, and a working checkout may hold `.drip/drip.db`.
- App names are global on Fly. For a different one, change `app` in `fly.toml` and `APP` below.
- Have your capability token at hand. Tokens live in the database, so the ones you have keep working on the new server. Saved ones are in the file that `drip profile --show` names.

```sh
git clone https://github.com/escherize/drip drip-deploy && cd drip-deploy
export APP=escherize-drip
export SRC_DB=$HOME/.local/share/drip/drip.db   # the old server's --db
```

## 1. Create the app and its volume

```sh
fly apps create "$APP"
fly volumes create drip_data --app "$APP" --region sjc --size 1 --yes
```

Create exactly one volume. SQLite has one writer, so this app never runs a second machine.

## 2. Start a loader machine

A volume can be written only through a machine that mounts it. This temporary one does nothing else, so drip never starts on an empty volume and founds a new workspace there.

```sh
fly machine run --app "$APP" --region sjc --name drip-loader --restart no \
  --volume drip_data:/data debian:trixie-slim sleep infinity
fly machine list --app "$APP"
export LOADER=...   # the ID of drip-loader
```

## 3. Rehearse the backup

With the old server still running:

```sh
drip backup rehearsal.db --db "$SRC_DB"
drip log --verify --db rehearsal.db
```

`drip backup` prints the event count, `head` and `root`; `drip log --verify` replays the copy and must print the same three. Attachments are inside the database, so this one file is everything.

## 4. Freeze writes and upload

Let workers finish first: a lease cannot be renewed while the server is down. Then stop the old server, and keep it stopped:

```sh
systemctl --user stop drip     # or Ctrl-C the 'drip up' you started by hand
export DRIP_NO_AUTO_WAKE=1     # an --on-demand service would otherwise wake on the next command

drip backup final.db --db "$SRC_DB"
drip log --verify --db final.db          # note head and root
sha256sum final.db

fly ssh sftp put final.db /data/drip.db --app "$APP" --machine "$LOADER" --mode 0600
fly ssh console --app "$APP" --machine "$LOADER" -C "chown 10001:10001 /data/drip.db"
fly ssh console --app "$APP" --machine "$LOADER" -C "sha256sum /data/drip.db"
```

The two checksums must match. Do not skip the `chown`: the upload belongs to root, the server runs as uid 10001, and without it drip exits with `/data/drip.db: Error.Connection`.

## 5. Deploy

```sh
fly machine destroy "$LOADER" --app "$APP" --force
fly volumes list --app "$APP"            # one drip_data, attached to nothing
fly deploy --ha=false
fly volumes list --app "$APP"            # the same volume ID, now attached
fly logs --app "$APP" --no-tail
```

`--ha=false` stops Fly from creating a spare machine. The log must say `drip: listening on`. If it says `founded a new workspace`, the machine is on an empty volume: do not use it, and check the volume IDs.

## 6. Verify

```sh
export NEW=https://$APP.fly.dev
read -rs TOKEN                           # paste your token; it is not shown

curl -fsS "$NEW/api/v1/health"           # {"status":"ok","version":"0.13.5"}
curl -sI "http://$APP.fly.dev/"          # a redirect to https://

# The same event count, head and root as in step 4
DRIP_URL=$NEW DRIP_TOKEN=$TOKEN drip log --verify

# A live stream: a snapshot at once, then 'event: ping' after 15 quiet seconds. Ctrl-C ends it.
curl -N -H "Authorization: Bearer $TOKEN" "$NEW/pulse/stream"

# Sign in as a browser does; prints the cookie's name and flags, not its value
curl -s -o /dev/null -D - -H "Origin: $NEW" --data-urlencode "token=$TOKEN" "$NEW/session" |
  grep -i '^set-cookie' | sed -E 's/=[^;]*/=.../'
```

The cookie must be named `__Host-drip_session` and carry `Secure` and `HttpOnly`. A plain `drip_session` means drip did not receive `X-Forwarded-Proto: https`.

Compare `head` and `root` before anyone writes: the first new event changes both.

## 7. Switch clients

A saved token is sent only to the server it was saved for, so save each profile again under the new address:

```sh
printf '%s' "$TOKEN" | drip login --url "$NEW" --profile fly --default
unset TOKEN
drip status
```

Do the same on every machine and for every bot profile. Also replace the old address where it is set by hand: `DRIP_URL`, a repository's `drip.toml`, and MCP server configs. Browsers sign in again at `$NEW/signin`.

Once everyone has moved, remove the old service with `drip up --daemon --uninstall`, which keeps its database. Keep `final.db` too, and delete `rehearsal.db`.

## Roll back

Before anyone has written to the new server, start the old one and run `drip profile OLD_NAME`. After that, bring the new data home first:

```sh
fly ssh console --app "$APP" -C "drip backup /data/rollback.db --db /data/drip.db"
fly ssh sftp get /data/rollback.db rollback.db --app "$APP"
fly scale count 0 --app "$APP" --yes   # removes the machine and keeps the volume
drip log --verify --db rollback.db
```

`fly machine stop` is not enough, because Fly's proxy starts a stopped machine on the next request. Writes between that backup and the scale-down are lost, so ask people to pause. Then run the old server with `--db rollback.db`.

## Run it

- **Upgrade:** change `DRIP_VERSION` in the `Dockerfile`, take a backup as above, then `fly deploy --ha=false`. Each deploy restarts the one machine, so expect a short gap. Tokens and browser sessions survive it.
- **Upgrade without a release:** `scripts/deploy-fly.sh` deploys a Linux x86_64 binary you built, so you need not wait for GitHub to build one. Verify the binary and take a backup first.

  ```sh
  blood build drip.cli.main -o .drip/drip
  scripts/verify-smart.sh --tier 3         # builds and checks the same source
  scripts/deploy-fly.sh --dry-run          # checks the binary and prints the fly command
  scripts/deploy-fly.sh                    # or --bin PATH, --app NAME
  ```

  It sends Fly only the binary, the `Dockerfile` (built with `--target local`) and `fly.toml`, then checks that the server reports the binary's version. Between releases that version is still the last release's, so note the `sha256` it prints.
- **Back up:** Fly snapshots volumes daily and keeps them for 5 days by default. That is no substitute for a `drip backup` copied off Fly.
- **Never** run `fly scale count 2`. A second machine gets its own volume, and so its own separate workspace.
- **GitHub sign-in** is optional: put `DRIP_GITHUB_*` and `DRIP_AUTH_ROOT_TOKEN` in `fly secrets set`. Do not set `DRIP_TRUST_TAILSCALE` here; the port is public.

## What was verified

Run with drip 0.10.5 and rootless podman, on a temporary volume:

- The image builds, the checksum step rejects an altered tarball, and the server runs as uid 10001.
- `/api/v1/health` and `/` answer 200, and `drip status --url` reaches the server.
- Issues survive a restart, and the server stops cleanly on a signal.
- A backup put on a second volume serves the same issue to the same token, with the same `head` and `root`. Without the `chown` it fails as described.
- `/pulse/stream` sends its snapshot and a ping. With `X-Forwarded-Proto: https`, sign-in sets `__Host-drip_session`.

Run with drip 0.13.1 and rootless podman: both targets of the `Dockerfile` build, and the `local` one runs as uid 10001 and answers `/api/v1/health`.

Not run: every `fly` command here, including the one in `scripts/deploy-fly.sh`, and anything that passes through Fly's proxy. They follow Fly's documentation, which does not say outright that a first deploy reuses a volume made beforehand. That is why step 5 compares volume IDs.
