#!/usr/bin/env bash
# Automated test suite for scripts/drip-work.sh covering --hc mode (claude, codex, agy, omp, cmd),
# legacy non---hc modes, env stripping, BLOOD_CC/BLOOD_JOBS/TMPDIR, Codex worktree pre-trust,
# hc space auto-detection, PATH hygiene, seeding of .blood/, --prompt-file, the empty-description guard, --permit-chat, argument validation, and syntax/shellcheck checks.

set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
script="${repo_root}/scripts/drip-work.sh"

fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT

pass_count=0
fail_count=0

pass() {
  pass_count=$((pass_count + 1))
  printf 'PASS: %s\n' "$1"
}

fail() {
  fail_count=$((fail_count + 1))
  printf 'FAIL: %s\n' "$1" >&2
}

assert_contains() {
  local haystack=$1 needle=$2 label=$3
  if [[ "$haystack" == *"$needle"* ]]; then
    pass "$label"
  else
    fail "$label (expected substring: $needle)"
    printf '  actual output:\n%s\n' "$haystack" >&2
  fi
}

assert_not_contains() {
  local haystack=$1 needle=$2 label=$3
  if [[ "$haystack" != *"$needle"* ]]; then
    pass "$label"
  else
    fail "$label (unexpected substring: $needle)"
    printf '  actual output:\n%s\n' "$haystack" >&2
  fi
}

assert_eq() {
  local actual=$1 expected=$2 label=$3
  if [ "$actual" = "$expected" ]; then
    pass "$label"
  else
    fail "$label (expected '$expected', got '$actual')"
  fi
}

assert_fails() {
  local label=$1
  shift
  local out=""
  if out=$("$@" 2>&1); then
    fail "$label (expected non-zero exit, got 0)"
    printf '  output:\n%s\n' "$out" >&2
  else
    pass "$label"
  fi
}

# 1. Syntax check + optional shellcheck
if bash -n "$script" "${BASH_SOURCE[0]}"; then
  pass "bash -n passes on drip-work.sh and test-drip-work.sh"
else
  fail "bash -n failed"
fi

if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck "$script" "${BASH_SOURCE[0]}"; then
    pass "shellcheck passes on drip-work.sh and test-drip-work.sh"
  else
    fail "shellcheck failed"
  fi
else
  printf 'SKIP: shellcheck not installed\n'
fi

# Set up isolated fixture binaries, mock hc, mock clang, mock drip, and fake HOME.
mock_bin="${fixture}/bin"
fake_home="${fixture}/home"
fake_mise="${fake_home}/.local/share/mise"
fake_node_bin="${fake_mise}/installs/node/22.99.0/bin"
fake_shims="${fake_mise}/shims"
mkdir -p "$mock_bin" "$fake_home/.local/bin" "$fake_home/.blood/bin" "$fake_node_bin" "$fake_shims" "$fixture/work"

cat > "${mock_bin}/drip" <<'MOCK'
#!/usr/bin/env bash
if [ -n "${MOCK_DRIP_LOG:-}" ]; then printf '%s\n' "$*" >> "$MOCK_DRIP_LOG"; fi
case " $* " in
  *" show "*)
    if [ -n "${MOCK_SHOW_FAIL:-}" ]; then
      printf 'drip: no such issue\n' >&2
      exit 3
    fi
    default_doc='{"node":{"key":"DRIP-261"},"blocks":[{"seq":1,"schema":"body@1","redacted":false,"body":"Do it."}]}'
    printf '%s\n' "${MOCK_SHOW_DOC:-$default_doc}"
    ;;
  *) printf 'mock-drip\n' ;;
esac
MOCK

cat > "${mock_bin}/clang" <<'MOCK'
#!/usr/bin/env bash
printf 'mock-clang\n'
MOCK

cat > "${mock_bin}/claude" <<'MOCK'
#!/usr/bin/env bash
printf 'mock-claude\n'
MOCK

cat > "${mock_bin}/agy" <<'MOCK'
#!/usr/bin/env bash
printf 'mock-agy\n'
MOCK

cat > "${fake_node_bin}/codex" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
  printf 'codex 0.0.0-mock\n'
  exit 0
fi
printf 'mock-codex\n'
MOCK

cat > "${mock_bin}/hc" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = "get" ]; then
  printf '{"address":"%s","labels":{"herdr.space":"sp_autodetected_123","where":"drip"}}\n' "${2:-}"
  exit 0
fi
if [ "${1:-}" = "run" ]; then
  if [ -n "${MOCK_HC_ARGS_FILE:-}" ]; then
    printf '%s\n' "$@" > "$MOCK_HC_ARGS_FILE"
  fi
  printf '{"address":"t999","name":"mock","first_message":{"sent":true}}\n'
  exit 0
fi
exit 1
MOCK

chmod +x "${mock_bin}/drip" "${mock_bin}/clang" "${mock_bin}/claude" "${mock_bin}/agy" "${fake_node_bin}/codex" "${mock_bin}/hc"

base_env=(
  env -i
  "HOME=${fake_home}"
  "PATH=${mock_bin}:/usr/bin:/bin"
  "DRIP_BIN=${mock_bin}/drip"
  "HC_BIN=${mock_bin}/hc"
)

# 2. Legacy non---hc dry-run: claude (unattended & interactive), codex, agy, omp, cmd
out=$("${base_env[@]}" bash "$script" DRIP-101 --harness claude --no-permit-chat --dry-run)
assert_contains "$out" "tmpdir: <worktree>/.blood/tmp (created and exported by drip run --worktree)" "legacy claude unattended tmpdir policy"
assert_contains "$out" "run cmd: ${mock_bin}/drip run DRIP-101 --as-bot claude-DRIP-101 --worktree -- claude -p --permission-mode bypassPermissions --no-session-persistence" "legacy claude unattended command"
assert_not_contains "$out" "hc run" "legacy claude does not invoke hc run"

out=$("${base_env[@]}" bash "$script" DRIP-102 --harness claude --no-permit-chat --interactive --base main --worktree "${fixture}/wt/DRIP-102" --ttl 20m --cap-ttl 4h --rights read,write,claim --prompt "Custom task" --dry-run)
assert_contains "$out" "--worktree --base main --worktree-dir ${fixture}/wt --ttl 20m --cap-ttl 4h --rights read\\,write\\,claim -- claude " "legacy claude interactive with all flags"
assert_contains "$out" "Custom task" "legacy --prompt appended"
assert_not_contains "$out" "--permission-mode bypassPermissions" "legacy claude interactive omits -p/bypassPermissions"

out=$("${base_env[@]}" bash "$script" DRIP-103 --harness codex --dry-run)
assert_contains "$out" "run cmd: ${mock_bin}/drip run DRIP-103 --as-bot codex-DRIP-103 --worktree -- codex exec --dangerously-bypass-approvals-and-sandbox --skip-git-repo-check" "legacy codex unattended command"

out=$("${base_env[@]}" bash "$script" DRIP-104 --harness agy --interactive --dry-run)
assert_contains "$out" "run cmd: ${mock_bin}/drip run DRIP-104 --as-bot agy-DRIP-104 --worktree -- agy -i" "legacy agy interactive command"

out=$("${base_env[@]}" bash "$script" DRIP-105 --harness agy --dry-run)
assert_contains "$out" "run cmd: ${mock_bin}/drip run DRIP-105 --as-bot agy-DRIP-105 --worktree -- agy -p --dangerously-skip-permissions" "legacy agy unattended command"

out=$("${base_env[@]}" bash "$script" DRIP-106 --harness cmd --cmd "echo hi" --no-worktree --dry-run)
assert_contains "$out" "tmpdir: ${PWD}/.blood/tmp (created and exported by drip-work --no-worktree)" "legacy --no-worktree tmpdir policy"
assert_contains "$out" "run cmd: ${mock_bin}/drip run DRIP-106 --as-bot cmd-DRIP-106 -- env \$'DRIP_TASK_PROMPT=" "legacy --harness cmd command"
assert_contains "$out" "bash -lc echo\\ hi" "legacy --cmd payload preserved"
assert_not_contains "$out" " --worktree " "legacy --no-worktree omits --worktree"

# 3. BLOOD_CC auto-detection & override
out=$("${base_env[@]}" BLOOD_CC=/custom/my-clang bash "$script" DRIP-107 --harness claude --dry-run)
assert_contains "$out" "blood_cc: /custom/my-clang" "BLOOD_CC prefers existing env value"

out=$("${base_env[@]}" bash "$script" DRIP-108 --harness claude --dry-run)
if [ -x /home/linuxbrew/.linuxbrew/opt/llvm/bin/clang ]; then
  assert_contains "$out" "blood_cc: /home/linuxbrew/.linuxbrew/opt/llvm/bin/clang" "BLOOD_CC auto-detects linuxbrew llvm clang when present"
else
  assert_contains "$out" "blood_cc: ${mock_bin}/clang" "BLOOD_CC falls back to clang on PATH"
fi

# 4. --hc mode: claude (env stripping, --permission-mode auto, subscription default, auto space + report)
out=$("${base_env[@]}" HC_TERMINAL_ID=t1vb ANTHROPIC_API_KEY=bad1 ANTHROPIC_AUTH_TOKEN=bad2 CLAUDE_CODE_OAUTH_TOKEN=bad3 ANTHROPIC_WORKER_KEY=bad4 \
  bash "$script" DRIP-261 --harness claude --hc --dry-run)
assert_contains "$out" "blood_jobs: 2" "hc claude defaults BLOOD_JOBS=2"
assert_contains "$out" "hc cmd: ${mock_bin}/hc run --bg --keep --outlive-parent --name drip-261 --json --cwd " "hc claude hc run flags and default lowercase name"
assert_contains "$out" "--label herdr.space=sp_autodetected_123" "hc claude auto-detects herdr.space from HC_TERMINAL_ID"
assert_contains "$out" "--label agent.kind=claude --label drip.issue=DRIP-261" "hc claude labels"
assert_contains "$out" "env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN -u CLAUDE_CODE_OAUTH_TOKEN -u ANTHROPIC_WORKER_KEY" "hc claude strips all 4 Anthropic env vars"
assert_contains "$out" "BLOOD_CC=" "hc claude passes BLOOD_CC in env"
assert_contains "$out" "BLOOD_JOBS=2" "hc claude passes BLOOD_JOBS=2 in env"
assert_contains "$out" "TMPDIR=" "hc claude passes worktree-local TMPDIR in env"
assert_contains "$out" "/.worktrees/DRIP-261/.blood/tmp" "hc claude TMPDIR is worktree-local"
assert_contains "$out" "--permission-mode auto" "hc claude uses --permission-mode auto"
assert_not_contains "$out" "--model " "hc claude defaults to subscription model (no --model flag)"
assert_contains "$out" 'hc send t1vb "drip-261:' "hc claude appends HC_TERMINAL_ID report target to prompt"

# Explicit --model, --hc-name, --hc-space, --hc-parent, --hc-report, --blood-jobs on claude
out=$("${base_env[@]}" bash "$script" DRIP-261 --harness claude --hc --hc-name custom-tab --hc-space sp_explicit --hc-parent t77 --hc-report t88 --blood-jobs 4 --model claude-opus-5-5 --dry-run)
assert_contains "$out" "--name custom-tab" "hc custom --hc-name"
assert_contains "$out" "--parent t77" "hc custom --hc-parent"
assert_contains "$out" "--label herdr.space=sp_explicit" "hc explicit --hc-space overrides auto-detect"
assert_contains "$out" "BLOOD_JOBS=4" "hc explicit --blood-jobs"
assert_contains "$out" "--permission-mode auto --model claude-opus-5-5" "hc claude explicit --model"
assert_contains "$out" 'hc send t88 "custom-tab:' "hc explicit --hc-report"

# 4b. --hc mode: messages from drip reach the worker in its tab (drip run --on-message)
assert_contains "$out" " --on-message " "hc passes --on-message to drip run"
assert_contains "$out" "HC_BIN=${mock_bin}/hc" "hc passes the resolved hc binary to the message command"
# shellcheck disable=SC2016
assert_contains "$out" 'drip note "$DRIP_NODE" comment@1 -' "hc prompt tells the worker how to reply to a person"
legacy_out=$("${base_env[@]}" bash "$script" DRIP-261 --harness claude --dry-run)
assert_not_contains "$legacy_out" "--on-message" "without --hc no message command is passed"

# Run the message command just as drip run does, and look at the one argument hc gets.
msg_args_file="${fixture}/hc-msg-args"
cat > "${fixture}/hc-run-args" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = "run" ]; then
  while [ $# -gt 0 ] && [ "$1" != "--on-message" ]; do shift; done
  printf '%s' "${2:-}" > "$MSG_CMD_FILE"
else
  printf '%s\0' "$@" > "$MSG_ARGS_FILE"
fi
MOCK
chmod +x "${fixture}/hc-run-args"
mkdir -p "${fixture}/msg-work"
(
  cd -- "${fixture}/msg-work"
  "${base_env[@]}" HC_BIN="${fixture}/hc-run-args" MSG_CMD_FILE="${fixture}/msg-cmd" \
    bash "$script" DRIP-261 --harness claude --hc --no-worktree --hc-space sp_test >/dev/null
)
run_message() {
  env -i "PATH=/usr/bin:/bin" "HC_BIN=${fixture}/hc-run-args" "MSG_ARGS_FILE=${msg_args_file}" "$@" \
    DRIP_NODE=DRIP-261 DRIP_MESSAGE_SEQ=77 DRIP_MESSAGE_AUTHOR='Ada (@ada)' DRIP_MESSAGE_SCHEMA=comment@1 \
    DRIP_MESSAGE_TEXT="$hostile" /bin/sh -c "$(cat "${fixture}/msg-cmd")"
}
hostile="stop \$(touch ${fixture}/pwned) \`touch ${fixture}/pwned\` '\"; touch ${fixture}/pwned"$'\r\n-- ✓ 100%s \\n\x03\x1b[201~\x7f'
run_message HC_TERMINAL_ID=t42
mapfile -d '' -t msg_args < "$msg_args_file"
assert_eq "${#msg_args[@]}" "3" "the message is a single argument to hc send"
assert_eq "${msg_args[0]} ${msg_args[1]}" "send t42" "the message goes to the worker's own tab"
want_text="stop \$(touch ${fixture}/pwned) \`touch ${fixture}/pwned\` '\"; touch ${fixture}/pwned"$'\n-- ✓ 100%s \\n[201~'
assert_eq "${msg_args[2]}" "[drip] Message from Ada (@ada) on DRIP-261 (comment@1, seq 77):"$'\n\n'"$want_text" "the message arrives as written, without control characters"
if [ -e "${fixture}/pwned" ]; then fail "a shell ran the message text"; else pass "no shell runs the message text"; fi
assert_fails "the message command fails without a tab to send to" run_message

# 5. --hc mode: codex (default gpt-6.2-sol, all spawn sandbox flags, dry-run must NOT touch config.toml)
common_git_dir=$(git -C "$repo_root" rev-parse --git-common-dir)
if [[ "$common_git_dir" != /* ]]; then
  common_git_dir=$(cd -- "${repo_root}/${common_git_dir}" && pwd -P)
else
  common_git_dir=$(cd -- "$common_git_dir" && pwd -P)
fi
main_repo_root=${common_git_dir%/.git}

out=$("${base_env[@]}" HC_TERMINAL_ID=t1vb bash "$script" DRIP-261 --harness codex --hc --dry-run)
assert_contains "$out" "--label agent.kind=codex --label drip.issue=DRIP-261" "hc codex labels"
assert_contains "$out" "--no-daemon -m gpt-6.2-sol -s workspace-write -c sandbox_workspace_write.network_access=true" "hc codex sandbox and default model flags"
assert_contains "$out" "--add-dir ${common_git_dir} --add-dir ${common_git_dir}/worktrees/DRIP-261 --add-dir ${main_repo_root}/.blood --add-dir ${fake_home}/.blood --add-dir ${fake_home}/.cache --add-dir /tmp -a on-request --dangerously-bypass-hook-trust" "hc codex --add-dir and approval flags"
assert_not_contains "$out" "-u ANTHROPIC_API_KEY" "hc codex does not strip Anthropic keys"
assert_contains "$out" "codex_trust: " "hc codex dry-run reports planned trust"
if [ ! -e "${fake_home}/.codex/config.toml" ]; then
  pass "hc codex --dry-run does not modify ~/.codex/config.toml"
else
  fail "hc codex --dry-run unexpectedly created ~/.codex/config.toml"
fi

# Codex custom model override
out=$("${base_env[@]}" bash "$script" DRIP-261 --harness codex --hc --model gpt-6.3-astra --dry-run)
assert_contains "$out" "--no-daemon -m gpt-6.3-astra " "hc codex --model override"

# 6. --hc mode: agy (default gemini-4-neon-high, --mode auto -i <prompt>, PATH hygiene)
out=$("${base_env[@]}" HC_TERMINAL_ID=t1vb bash "$script" DRIP-261 --harness agy --hc --dry-run)
assert_contains "$out" "--label agent.kind=agy --label drip.issue=DRIP-261" "hc agy labels"
assert_contains "$out" "${mock_bin}/agy --model gemini-4-neon-high --mode auto -i " "hc agy default model and interactive flags"
assert_contains "$out" "PATH=" "hc agy sets PATH in env"
assert_contains "$out" "${fake_home}/.blood/bin" "PATH includes ~/.blood/bin"
assert_contains "$out" "${fake_home}/.local/bin" "PATH includes ~/.local/bin"
assert_contains "$out" "${fake_node_bin}" "PATH includes mise node bin"
assert_contains "$out" "${fake_shims}" "PATH includes mise shims"
if [ -d /home/linuxbrew/.linuxbrew/opt/llvm/bin ]; then
  assert_contains "$out" "/home/linuxbrew/.linuxbrew/opt/llvm/bin" "PATH includes linuxbrew llvm bin"
fi
if [ -d /home/linuxbrew/.linuxbrew/bin ]; then
  assert_contains "$out" "/home/linuxbrew/.linuxbrew/bin" "PATH includes linuxbrew bin"
fi
if [ -d "${main_repo_root}/.drip" ]; then
  assert_contains "$out" "${main_repo_root}/.drip" "PATH includes <repo>/.drip"
fi

# AGY custom model override + no HC_TERMINAL_ID (no empty herdr.space label)
out=$("${base_env[@]}" bash "$script" DRIP-261 --harness agy --hc --model gemini-4-neon-xhigh --dry-run)
assert_contains "$out" "--model gemini-4-neon-xhigh --mode auto -i " "hc agy --model override"
assert_not_contains "$out" "herdr.space=" "hc omits herdr.space label when HC_TERMINAL_ID and --hc-space are unset"

# Existing custom-named worktree (e.g. lowercase .worktrees/drip-261) passed via --worktree
custom_wt="${fixture}/custom-wt/drip-261"
mkdir -p "$custom_wt"
printf 'gitdir: %s\n' "${common_git_dir}" > "${custom_wt}/.git"
custom_wt_canon=$(cd -- "$custom_wt" && pwd -P)
out=$("${base_env[@]}" bash "$script" DRIP-261 --harness agy --hc --worktree "$custom_wt" --dry-run)
assert_contains "$out" "--cwd ${custom_wt_canon} " "hc existing custom worktree sets --cwd directly"
assert_contains "$out" "TMPDIR=${custom_wt_canon}/.blood/tmp" "hc existing custom worktree sets worktree-local TMPDIR"
assert_contains "$out" "DRIP_WORKTREE=${custom_wt_canon}" "hc existing custom worktree exports DRIP_WORKTREE"
assert_not_contains "$out" " --worktree " "hc existing custom worktree does not pass --worktree to drip run"

# 7. Non-dry-run --hc execution tests (using isolated temp dir + mock hc):
#    - verifies worktree-local TMPDIR is actually created
#    - verifies codex pre-trust writes canonical path once (idempotent) to ~/.codex/config.toml
#    - verifies claude env stripping actually unsets all 4 Anthropic vars when executed
work_canon=$(cd -- "${fixture}/work" && pwd -P)
hc_args_file="${fixture}/hc-args.txt"

(
  cd -- "$work_canon"
  "${base_env[@]}" MOCK_HC_ARGS_FILE="$hc_args_file" HC_TERMINAL_ID=t1vb \
    bash "$script" DRIP-261 --harness codex --hc --no-worktree >/dev/null
)
worker_args=$(cat "$hc_args_file")
assert_contains "$worker_args" $'run\nDRIP-261\n--as-bot\ncodex-DRIP-261\n--on-message\n' "drip run acquires its own lease for automatic release on exit"
# shellcheck disable=SC2016
assert_contains "$worker_args" '4. Move the issue to review with `drip edit "$DRIP_NODE" --status in-review --fence "$DRIP_FENCE"`, then immediately run `drip release "$DRIP_NODE" --fence "$DRIP_FENCE"` before notifying HQ' "worker releases the fenced lease immediately after review handoff"
if [ -d "${work_canon}/.blood/tmp" ]; then
  pass "hc codex live launch creates worktree-local TMPDIR (${work_canon}/.blood/tmp)"
else
  fail "hc codex live launch did not create ${work_canon}/.blood/tmp"
fi
codex_cfg="${fake_home}/.codex/config.toml"
if [ -f "$codex_cfg" ] && grep -qF "[projects.\"${work_canon}\"]" "$codex_cfg" && grep -qF 'trust_level = "trusted"' "$codex_cfg"; then
  pass "hc codex live launch pre-trusts canonical worktree path in ~/.codex/config.toml"
else
  fail "hc codex live launch did not pre-trust ${work_canon} in ${codex_cfg}"
fi

# Re-run to ensure idempotent trust entry (no duplicate)
(
  cd -- "$work_canon"
  "${base_env[@]}" MOCK_HC_ARGS_FILE="$hc_args_file" HC_TERMINAL_ID=t1vb \
    bash "$script" DRIP-261 --harness codex --hc --no-worktree >/dev/null
)
trust_count=$(grep -cF "[projects.\"${work_canon}\"]" "$codex_cfg" || true)
assert_eq "$trust_count" "1" "hc codex pre-trust is idempotent (no duplicate entry)"

# 7b. Codex may write the git directory of its own worktree, which its sandbox protects unless it is named.
#     The launcher runs from a throwaway repository where git cannot call that directory DRIP-261.
git_repo="$(cd -- "$fixture" && pwd -P)/gitrepo"
mkdir -p "${git_repo}/scripts"
cp "$script" "${git_repo}/scripts/"
git -C "$git_repo" init -q
git -C "$git_repo" config user.name t
git -C "$git_repo" config user.email t@example.com
git -C "$git_repo" commit -q --allow-empty -m start
git -C "$git_repo" worktree add -q --detach "${git_repo}/elsewhere/DRIP-261"
"${base_env[@]}" MOCK_HC_ARGS_FILE="$hc_args_file" \
  bash "${git_repo}/scripts/drip-work.sh" DRIP-261 --harness codex --hc >/dev/null 2>&1
git_wt="${git_repo}/.worktrees/DRIP-261"
git_wt_dir=$(git -C "$git_wt" rev-parse --absolute-git-dir)
assert_not_contains "${git_wt_dir}/" "/worktrees/DRIP-261/" "the fixture's worktree got another name from git"
mapfile -t codex_dirs < <(grep -A1 -x -e '--add-dir' "$hc_args_file" | grep -v -x -e '--add-dir' -e '--')
assert_eq "${codex_dirs[*]:0:2}" "${git_repo}/.git ${git_wt_dir}" "hc codex may write the shared .git and the worktree's own git directory"

# 7c. A new worktree starts with a clone of the repository's .blood/, without its tmp/. `cp` is a mock
#     that writes down its arguments, so both outcomes are tested on any disk: with MOCK_CP_CLONES=1 it
#     copies where a clone is demanded, with 0 it refuses as cp does where files cannot be cloned.
seed_bin="${fixture}/seed-bin"
mkdir -p "$seed_bin" "${git_repo}/.blood/pkgs/abc" "${git_repo}/.blood/tmp"
printf 'artifact\n' > "${git_repo}/.blood/pkgs/abc/lib.blood"
chmod 444 "${git_repo}/.blood/pkgs/abc/lib.blood"
printf 'dot\n' > "${git_repo}/.blood/.stamp"
printf 'scratch\n' > "${git_repo}/.blood/tmp/scratch"
printf '.blood/\n.worktrees/\nelsewhere/\nscripts/\n' > "${git_repo}/.git/info/exclude"
cat > "${seed_bin}/cp" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_CP_LOG"
args=()
for a in "$@"; do
  case "$a" in
    --reflink=always) [ "$MOCK_CP_CLONES" = 1 ] || { printf 'cp: failed to clone\n' >&2; exit 1; } ;;
    --reflink=*) ;;
    *) args+=("$a") ;;
  esac
done
exec /usr/bin/env -i PATH=/usr/bin:/bin cp "${args[@]}"
MOCK
printf '#!/bin/sh\necho Linux\n' > "${seed_bin}/uname"
chmod +x "${seed_bin}/cp" "${seed_bin}/uname"
# seed_launch KEY CLONES: launches a worker on KEY; sets seed_wt and seed_log.
seed_launch() {
  seed_wt="${git_repo}/.worktrees/$1"
  seed_log="${fixture}/cp-$1.log"
  : > "$seed_log"
  "${base_env[@]}" "PATH=${seed_bin}:${mock_bin}:/usr/bin:/bin" "MOCK_CP_LOG=${seed_log}" "MOCK_CP_CLONES=$2" \
    bash "${git_repo}/scripts/drip-work.sh" "$1" --harness claude --no-permit-chat --hc --allow-empty-body >/dev/null 2>&1
}
seed_launch DRIP-301 1
assert_eq "$(cat "${seed_wt}/.blood/pkgs/abc/lib.blood" 2>&1)" "artifact" "a new worktree gets the repository's .blood/ artifacts"
assert_eq "$(cat "${seed_wt}/.blood/.stamp" 2>&1)" "dot" "seeding takes dotfiles too"
assert_eq "$(ls -A "${seed_wt}/.blood/tmp")" "" "seeding leaves out .blood/tmp and cleans up after itself"
assert_contains "$(cat "$seed_log")" "-a --reflink=auto ${git_repo}/.blood/pkgs" "seeding asks for clones"
assert_eq "$(git -C "$seed_wt" status --porcelain)" "" "a seeded worktree is clean"
printf 'mine\n' > "${seed_wt}/.blood/.stamp"
assert_eq "$(cat "${git_repo}/.blood/.stamp")" "dot" "a write in the worktree leaves the repository's cache alone"
seed_launch DRIP-301 1
assert_eq "$(cat "${seed_wt}/.blood/.stamp")$(cat "$seed_log")" "mine" "a worktree that exists is not seeded again"

seed_launch DRIP-302 0
assert_eq "$(ls -A "${seed_wt}/.blood")" "tmp" "where files cannot be cloned nothing is copied"
assert_eq "$(ls -A "${seed_wt}/.blood/tmp")" "" "and nothing is left behind"
assert_eq "$(grep -c . "$seed_log")" "1" "only the probe ran"
mv "${git_repo}/.blood" "${git_repo}/.blood-away"
seed_launch DRIP-303 1
assert_eq "$(ls -A "${seed_wt}/.blood")$(cat "$seed_log")" "tmp" "a repository without .blood/ seeds nothing"
mv "${git_repo}/.blood-away" "${git_repo}/.blood"

# The same with the real cp, where this disk can clone files.
if [ "$(uname -s)" = Linux ] && cp --reflink=always "$script" "${fixture}/clone" 2>/dev/null; then
  "${base_env[@]}" bash "${git_repo}/scripts/drip-work.sh" DRIP-304 --harness claude --no-permit-chat --hc --allow-empty-body >/dev/null 2>&1
  assert_eq "$(cd -- "${git_repo}/.worktrees/DRIP-304/.blood" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" "./.stamp ./pkgs/abc/lib.blood " "a real clone has the artifacts and no scratch files"
else
  printf 'SKIP: this disk cannot clone files; the real cp was not tried\n'
fi

# With a real codex, commit in its sandbox with those directories. TMPDIR and /tmp are always writable
# there and would hide a missing one, so both are left out. This needs no login.
codex_sandbox=(env -C "$git_wt" "CODEX_HOME=${fixture}/codex-home" codex sandbox -c 'sandbox_mode="workspace-write"'
  -c sandbox_workspace_write.exclude_slash_tmp=true -c sandbox_workspace_write.exclude_tmpdir_env_var=true
  -c "sandbox_workspace_write.writable_roots=[\"${codex_dirs[0]}\",\"${codex_dirs[1]}\"]" --)
mkdir -p "${fixture}/codex-home"
if "${codex_sandbox[@]}" true >/dev/null 2>&1; then
  if out=$("${codex_sandbox[@]}" sh -c 'echo x > new.txt && git status && git add new.txt && git diff --cached && git commit -m sandboxed' 2>&1) &&
    [ "$(git -C "$git_wt" log -1 --format=%s)" = sandboxed ]; then
    pass "git add and git commit work in codex's own sandbox"
  else
    fail "git add and git commit in codex's own sandbox"
    printf '%s\n' "$out" >&2
  fi
  if "${codex_sandbox[@]}" touch "${git_repo}/outside" 2>/dev/null; then
    fail "codex's sandbox let a write out of the worktree"
  else
    pass "codex's sandbox still keeps the rest of the repository read-only"
  fi
else
  printf 'SKIP: no codex whose sandbox runs here\n'
fi

# Verify claude live env stripping actually removes Anthropic keys
claude_env_check="${fixture}/claude-env.txt"
cat > "${fixture}/bin/hc-exec-env" <<'MOCK'
#!/usr/bin/env bash
# Skip hc run args until '--', then run the env command but replace drip with printenv check.
while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
shift # drop '--'
env_cmd=()
while [ $# -gt 0 ]; do
  if [ "$1" = "${DRIP_BIN}" ]; then
    break
  fi
  env_cmd+=("$1")
  shift
done
"${env_cmd[@]}" bash -c 'printf "API=%s\nAUTH=%s\nOAUTH=%s\nWORKER=%s\nJOBS=%s\nTMP=%s\nCC=%s\n" "${ANTHROPIC_API_KEY:-}" "${ANTHROPIC_AUTH_TOKEN:-}" "${CLAUDE_CODE_OAUTH_TOKEN:-}" "${ANTHROPIC_WORKER_KEY:-}" "${BLOOD_JOBS:-}" "${TMPDIR:-}" "${BLOOD_CC:-}"' > "$CLAUDE_ENV_CHECK"
MOCK
chmod +x "${fixture}/bin/hc-exec-env"

(
  cd -- "$work_canon"
  "${base_env[@]}" HC_BIN="${fixture}/bin/hc-exec-env" CLAUDE_ENV_CHECK="$claude_env_check" \
    ANTHROPIC_API_KEY=leak1 ANTHROPIC_AUTH_TOKEN=leak2 CLAUDE_CODE_OAUTH_TOKEN=leak3 ANTHROPIC_WORKER_KEY=leak4 \
    BLOOD_CC=/custom/clang \
    bash "$script" DRIP-261 --harness claude --hc --no-worktree --hc-space sp_test >/dev/null
)
env_result=$(cat "$claude_env_check")
assert_contains "$env_result" $'API=\nAUTH=\nOAUTH=\nWORKER=' "hc claude env execution strips all 4 Anthropic vars"
assert_contains "$env_result" "JOBS=2" "hc claude env execution exports BLOOD_JOBS=2"
assert_contains "$env_result" "TMP=${work_canon}/.blood/tmp" "hc claude env execution exports worktree-local TMPDIR"
assert_contains "$env_result" "CC=/custom/clang" "hc claude env execution exports BLOOD_CC"

# 8. --prompt-file: the file reaches the harness byte for byte
prompt_file="${fixture}/brief.md"
cat > "$prompt_file" <<'BRIEF'
## Goal

- Keep `$HOME`, "double" and 'single' quotes, $(touch pwned) and a literal \n as they are.

Last line!
BRIEF
guard_dir="${fixture}/guard"
mkdir -p "$guard_dir"
prompt_args="${fixture}/prompt-args.txt"
(
  cd -- "$guard_dir"
  "${base_env[@]}" MOCK_HC_ARGS_FILE="$prompt_args" \
    bash "$script" DRIP-261 --harness claude --hc --no-worktree --prompt-file "$prompt_file" >/dev/null
)
assert_contains "$(cat "$prompt_args")" $'Additional instructions:\n'"$(cat "$prompt_file")" "--prompt-file passes its text to the harness unchanged"
if [ -e "${guard_dir}/pwned" ]; then fail "--prompt-file ran a command from the file"; else pass "--prompt-file runs nothing from the file"; fi
out=$("${base_env[@]}" bash "$script" DRIP-261 --harness claude "--prompt-file=${prompt_file}" --dry-run)
assert_contains "$out" "Last line!" "--prompt-file=PATH works without --hc"
assert_fails "rejects --prompt with --prompt-file" "${base_env[@]}" bash "$script" DRIP-261 --harness claude --prompt hi --prompt-file "$prompt_file" --dry-run
assert_fails "rejects a missing --prompt-file" "${base_env[@]}" bash "$script" DRIP-261 --harness claude --prompt-file "${fixture}/none.md" --dry-run
printf ' \n\n' > "${fixture}/blank.md"
assert_fails "rejects a blank --prompt-file" "${base_env[@]}" bash "$script" DRIP-261 --harness claude --prompt-file "${fixture}/blank.md" --dry-run

# 9. Issues without a description are refused before anything is created.
# guard_run [VAR=VALUE]... CMD... runs a real launch against the mocks; sets guard_status and guard_out.
guard_run() {
  rm -rf "$guard_dir" "${fixture}/guard-args.txt" "${fixture}/drip-log.txt"
  mkdir -p "$guard_dir"
  guard_status=0
  guard_out=$(cd -- "$guard_dir" && "${base_env[@]}" MOCK_HC_ARGS_FILE="${fixture}/guard-args.txt" MOCK_DRIP_LOG="${fixture}/drip-log.txt" "$@" 2>&1) || guard_status=$?
}
assert_not_launched() {
  assert_eq "$guard_status" "2" "$1 exits 2"
  if [ -e "${fixture}/guard-args.txt" ] || [ -e "${guard_dir}/.blood" ]; then
    fail "$1 launched or left files behind"
  else
    pass "$1 launches nothing and creates nothing"
  fi
}
hc_launch=(bash "$script" DRIP-261 --harness claude --hc --no-worktree)
no_body='{"node":{"key":"DRIP-261"},"blocks":[{"seq":1,"schema":"comment@1","redacted":false,"body":"see \"schema\":\"body@1\""}]}'

guard_run "MOCK_SHOW_DOC=${no_body}" "${hc_launch[@]}"
assert_not_launched "--hc on an issue with only a comment"
assert_contains "$guard_out" "DRIP-261 has no description (body@1)" "the refusal names the issue and what is missing"
assert_contains "$guard_out" "drip note DRIP-261 body@1 - < body.md" "the refusal says how to add a description"
guard_run 'MOCK_SHOW_DOC={"blocks":[]}' "${hc_launch[@]}"
assert_not_launched "--hc on an issue without blocks"
guard_run 'MOCK_SHOW_DOC={"blocks":[{"schema":"body@1","redacted":false,"body":" \n "}]}' "${hc_launch[@]}"
assert_not_launched "--hc on a blank description"
guard_run 'MOCK_SHOW_DOC={"blocks":[{"schema":"body@1","redacted":true,"body":null}]}' "${hc_launch[@]}"
assert_not_launched "--hc on a redacted description"
guard_run MOCK_SHOW_FAIL=1 "${hc_launch[@]}"
assert_not_launched "--hc on an issue that cannot be read"
assert_contains "$guard_out" "cannot read DRIP-261" "an unreadable issue is not called blank"
guard_run MOCK_SHOW_DOC=garbage "${hc_launch[@]}"
assert_not_launched "--hc on an unreadable answer"
assert_contains "$guard_out" "cannot tell whether DRIP-261 has a description" "an unreadable answer is not called blank"
guard_run "MOCK_SHOW_DOC=${no_body}" bash "$script" DRIP-261 --harness claude --no-worktree
assert_not_launched "a launch without --hc on a blank issue"

guard_run "MOCK_SHOW_DOC=${no_body}" "${hc_launch[@]}" --allow-empty-body
assert_eq "$guard_status" "0" "--allow-empty-body launches a blank issue"
if [ -e "${fixture}/guard-args.txt" ] && [ ! -e "${fixture}/drip-log.txt" ]; then
  pass "--allow-empty-body reaches hc run without reading the issue"
else
  fail "--allow-empty-body did not reach hc run, or read the issue"
fi
guard_run "MOCK_SHOW_DOC=${no_body}" "${hc_launch[@]}" --dry-run
assert_eq "$guard_status" "0" "--dry-run skips the description check"
if [ -e "${fixture}/drip-log.txt" ]; then fail "--dry-run called drip"; else pass "--dry-run does not call drip"; fi
guard_run "${hc_launch[@]}" --profile bot-drip-hq --url http://127.0.0.1:1
assert_eq "$guard_status" "0" "--hc launches an issue that has a description"
assert_eq "$(cat "${fixture}/drip-log.txt")" "--url http://127.0.0.1:1 --profile bot-drip-hq show DRIP-261 --json" "the check reads the issue with the caller's --url and --profile"

# 9b. --permit-chat: on for claude only, and what it does inside drip run
out=$("${base_env[@]}" bash "$script" DRIP-261 --harness claude --hc --dry-run)
wired=" -- bash ${script} __permit-chat DRIP-261 ${mock_bin}/drip "
assert_contains "$out" "${wired}${mock_bin}/claude --permission-mode auto " "--hc claude asks in drip chat unless told not to"
out=$("${base_env[@]}" bash "$script" DRIP-261 --harness claude --permit-chat --dry-run)
assert_contains "$out" "${wired}claude -p --permission-mode bypassPermissions" "--permit-chat leaves the permission mode alone"
out=$("${base_env[@]}" bash "$script" DRIP-261 --harness claude --hc --no-permit-chat --dry-run)
assert_contains "$out" " -- ${mock_bin}/claude --permission-mode auto " "--no-permit-chat starts claude directly"
out=$("${base_env[@]}" bash "$script" DRIP-261 --harness codex --hc --dry-run)
assert_not_contains "$out" "__permit-chat" "codex is not wired to drip chat"
assert_fails "rejects --permit-chat with another harness" "${base_env[@]}" bash "$script" DRIP-261 --harness codex --permit-chat --dry-run

# A drip that runs the worker's command as `drip run` does, and keeps what the chat commands got.
chat_bin="${fixture}/chat bin"
mkdir -p "$chat_bin"
cat > "${chat_bin}/drip" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = run ]; then
  while [ "$1" != "--" ]; do shift; done
  shift
  if [ -z "${MOCK_NO_TOKEN:-}" ]; then export DRIP_TOKEN=drip_mock DRIP_URL=http://127.0.0.1:1; fi
  "$@" &
  echo "$!" > "$CHAT_LOG.pid"
  wait "$!"
  exit
fi
printf '%s\n' "$*" >> "$CHAT_LOG"
case "$1 $2" in
  "chat say")
    if [ -n "${MOCK_SAY_FAIL:-}" ]; then echo "drip: no such route" >&2; exit 3; fi
    printf '{"id":42,"channel":"drip","thread_id":null,"author_id":"p_1"}\n' ;;
  "chat diff") cat > "$CHAT_LOG.diff" ;;
esac
MOCK
cat > "${chat_bin}/claude" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$CHAT_LOG.claude-pid"
printf '%s\0' "$@" > "$CHAT_LOG.args"
printf '%s' "${DRIP_THREAD_ID:-}" > "$CHAT_LOG.thread"
exit 7
MOCK
chmod +x "${chat_bin}/drip" "${chat_bin}/claude"
chat_work="${fixture}/chat \"work\""
mkdir -p "$chat_work"
git -C "$chat_work" init -q
git -C "$chat_work" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m start
chat_log="${fixture}/chat.log"
chat_settings="${chat_work}/.blood/tmp/drip-claude-hooks.json"
# chat_run [VAR=VALUE]... : a launch without --hc; sets chat_status, chat_out and chat_args.
chat_run() {
  rm -rf "${chat_work}/.blood" "$chat_log" "$chat_log".*
  chat_status=0
  chat_out=$(cd -- "$chat_work" && "${base_env[@]}" "PATH=${chat_bin}:/usr/bin:/bin" "DRIP_BIN=${chat_bin}/drip" "CHAT_LOG=${chat_log}" "$@" \
    bash "$script" DRIP-261 --harness claude --interactive --no-worktree --allow-empty-body 2>&1) || chat_status=$?
  mapfile -d '' -t chat_args < "${chat_log}.args"
}
# setting EVENT FIELD prints a field of the one hook for EVENT, or of its matcher.
setting() {
  python3 -c 'import json,sys
entry = json.load(open(sys.argv[1]))["hooks"].get(sys.argv[2], [{"hooks": [{}]}])[0]
print({**entry, **entry["hooks"][0]}.get(sys.argv[3], ""))' "$chat_settings" "$1" "$2"
}

chat_run
assert_eq "$chat_status" "7" "--permit-chat keeps claude's exit status"
assert_eq "$(cat "${chat_log}.claude-pid")" "$(cat "${chat_log}.pid")" "claude replaces the wrapper, so signals from drip run reach it"
assert_eq "$(cat "$chat_log")" "chat say drip Started claude worker on DRIP-261 --issue DRIP-261 --json" "the worker starts a thread linked to its issue"
assert_eq "${chat_args[0]} ${chat_args[1]}" "--settings ${chat_settings}" "claude gets the generated settings"
assert_contains "${chat_args[2]}" "You are working on drip issue DRIP-261." "claude still gets its prompt"
assert_eq "$(cat "${chat_log}.thread")" "42" "claude gets DRIP_THREAD_ID"
assert_eq "$(setting PermissionRequest timeout)" "330" "the hook outlives the 300 s wait"
# shellcheck disable=SC2016
assert_eq "$(setting PermissionRequest matcher)" '^(?!(AskUserQuestion|ExitPlanMode)$)' "questions and plans stay in the terminal"
assert_not_contains "$(cat "$chat_settings")" "PreToolUse" "no hook runs on every tool call"
# permissions LIST prints the rules of permissions.LIST, joined with commas.
permissions() {
  python3 -c 'import json,sys; print(",".join(json.load(open(sys.argv[1]))["permissions"][sys.argv[2]]))' "$chat_settings" "$1"
}
assert_eq "$(permissions allow)" "Bash(git status*),Bash(git diff*),Bash(git log*),Bash(git show*),Bash(git add *),Bash(git commit *),Bash(git branch*),Bash(git rev-parse*)" "claude may run routine local git, and nothing else, without asking"
assert_contains "$(permissions ask)" "Bash(git branch -D*)" "forced branch changes still ask"
: > "$chat_log"
env "CHAT_LOG=${chat_log}" sh -c "$(setting PermissionRequest command)"
assert_eq "$(cat "$chat_log")" "permit --hook --channel drip --issue DRIP-261 --timeout 300 --thread 42" "the hook command survives JSON and the shell, and asks in the thread"
: > "$chat_log"
env "CHAT_LOG=${chat_log}" sh -c "$(setting SessionEnd command)"
assert_eq "$(cat "$chat_log")" "" "without changes no diff is posted"
printf 'committed\n' > "${chat_work}/a.txt"
git -C "$chat_work" add a.txt
git -C "$chat_work" -c user.name=t -c user.email=t@example.com commit -q -m change
env "CHAT_LOG=${chat_log}" sh -c "$(setting SessionEnd command)"
assert_eq "$(cat "$chat_log")" "chat diff 42 --file -" "the end of a session posts a diff to the thread"
assert_contains "$(cat "${chat_log}.diff")" "+committed" "the diff has what the worker committed"

chat_run MOCK_SAY_FAIL=1
assert_eq "$chat_status" "7" "claude starts although the thread could not"
assert_contains "$chat_out" "could not start a thread in #drip" "a thread that could not start is reported"
assert_not_contains "$(cat "$chat_settings")" "--thread" "without a thread the hook names none"
assert_eq "$(setting SessionEnd command)" "" "without a thread there is no diff to post"
chat_run MOCK_NO_TOKEN=1
assert_eq "$chat_status" "7" "claude starts without a token"
assert_not_contains "${chat_args[*]}" "--settings" "without a token nothing is wired"
if [ -e "$chat_log" ]; then fail "without a token drip chat was called"; else pass "without a token nothing is posted"; fi

# 10. Validation / error cases
assert_fails "rejects --hc-space without --hc" "${base_env[@]}" bash "$script" DRIP-261 --harness claude --hc-space sp1 --dry-run
assert_fails "rejects --hc-name without --hc" "${base_env[@]}" bash "$script" DRIP-261 --harness claude --hc-name foo --dry-run
assert_fails "rejects --hc-report without --hc" "${base_env[@]}" bash "$script" DRIP-261 --harness claude --hc-report t1 --dry-run
assert_fails "rejects invalid --hc-name" "${base_env[@]}" bash "$script" DRIP-261 --harness claude --hc --hc-name "Bad Name!" --dry-run
assert_fails "rejects non-numeric --blood-jobs" "${base_env[@]}" bash "$script" DRIP-261 --harness claude --hc --blood-jobs 0 --dry-run
assert_fails "rejects --model with --harness cmd" "${base_env[@]}" bash "$script" DRIP-261 --harness cmd --cmd true --model foo --dry-run
assert_fails "rejects --base with --no-worktree" "${base_env[@]}" bash "$script" DRIP-261 --harness claude --no-worktree --base main --dry-run

printf '\nSummary: %d passed, %d failed\n' "$pass_count" "$fail_count"
[ "$fail_count" -eq 0 ]
