#!/usr/bin/env bash
#
# Regenerate all embedded Blood sources and static GitHub Pages exports once at integration/merge time:
#   1. packages/cli/src/skills_embed.blood     <- skills/*/SKILL.md (preserving install_skills)
#   2. packages/web/src/agent_docs_embed.blood <- docs/{skill.md,llms-full.txt,SETUP.md,MCP.md,recipes.md,recipes/*.md}
#   3. docs/index.html (+ favicon.svg, .nojekyll, site exports) via `drip site export`
#
# Usage:
#   scripts/sync-embeds.sh [--bin PATH]

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/sync-embeds.sh [OPTIONS]

Regenerate embedded skills, embedded agent docs, and static GitHub Pages site exports.

Options:
  --bin PATH    Use an existing compiled drip binary for `site export` instead of rebuilding
  --blood PATH  Path to the blood compiler (default: $BLOOD_BIN, `blood` on PATH, or ~/.blood/bin/blood)
  -h, --help    Show this help
USAGE
}

die() {
  printf 'sync-embeds: %s\n' "$1" >&2
  exit "${2:-2}"
}

drip_bin=
blood_bin=${BLOOD_BIN:-}

while [ $# -gt 0 ]; do
  case "$1" in
    --bin)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--bin needs a path"
      drip_bin=$2; shift 2 ;;
    --bin=?*) drip_bin=${1#*=}; shift ;;
    --blood)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--blood needs a path"
      blood_bin=$2; shift 2 ;;
    --blood=?*) blood_bin=${1#*=}; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown argument '$1'; see --help" ;;
  esac
done

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_dir/.." && pwd)

# Resolve relative --bin / --blood paths against the caller's cwd before switching to repo_root.
if [ -n "$drip_bin" ] && [[ "$drip_bin" == */* ]] && [[ "$drip_bin" != /* ]]; then
  drip_bin="$PWD/$drip_bin"
fi
if [ -n "$blood_bin" ] && [[ "$blood_bin" == */* ]] && [[ "$blood_bin" != /* ]]; then
  blood_bin="$PWD/$blood_bin"
fi

cd "$repo_root"

command -v python3 >/dev/null 2>&1 || die "python3 is required" 1

mkdir -p "$repo_root/.blood/tmp"
export TMPDIR="$repo_root/.blood/tmp"

tmp_dir=$(mktemp -d "$repo_root/.blood/tmp/sync-embeds.XXXXXX")
cleanup() {
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

# Steps 1 & 2: Regenerate packages/cli/src/skills_embed.blood and packages/web/src/agent_docs_embed.blood.
python3 - "$repo_root" <<'PY'
import glob
import os
import re
import sys

repo = sys.argv[1]


def raw_str(text: str) -> str:
    n = 1
    while ('"' + '#' * n) in text:
        n += 1
    hashes = '#' * n
    return f'r{hashes}"{text}"{hashes}'


def read_text(path: str) -> str:
    with open(path, "r", encoding="utf-8", newline="") as f:
        return f.read()


def write_if_changed(path: str, content: str) -> bool:
    if os.path.exists(path):
        with open(path, "r", encoding="utf-8", newline="") as f:
            if f.read() == content:
                return False
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(content)
    return True


def extract_trailing(existing: str, marker: str, default_tail: str) -> str:
    idx = existing.find(marker)
    if idx != -1:
        return existing[idx:]
    return default_tail


# 1. packages/cli/src/skills_embed.blood
skills_embed_path = os.path.join(repo, "packages", "cli", "src", "skills_embed.blood")
existing_skills = read_text(skills_embed_path) if os.path.exists(skills_embed_path) else ""

default_skill_order = [
    "drip",
    "drip-coordinator",
    "drip-worker",
    "drip-pstack",
    "drip-views",
    "drip-verify",
]

m_names = re.search(
    r'pub fn skill_names\(\) -> Vec<str> \{\s*\[([^\]]*)\]\s*\}',
    existing_skills,
    re.S,
)
existing_order = re.findall(r'"([^"]+)"', m_names.group(1)) if m_names else default_skill_order

discovered_skills = sorted(
    os.path.basename(os.path.dirname(p))
    for p in glob.glob(os.path.join(repo, "skills", "*", "SKILL.md"))
)
discovered_set = set(discovered_skills)
skill_order = [s for s in existing_order if s in discovered_set]
for s in discovered_skills:
    if s not in skill_order:
        skill_order.append(s)

default_skills_tail = """/// Install in catalog order and return the paths written.
pub fn install_skills(dest_dir: str) -> Vec<str> needs { std.sys.Fs } fails { std.sys.IoError } {
    let paths: Vec<str> = []
    for name in skill_names() {
        let .Some(content) = skill_content(name) else { continue }
        let dir = std.path.join(dest_dir, name)
        std.sys.Fs.make_dir_all(dir)?
        let path = std.path.join(dir, "SKILL.md")
        std.sys.write_text(path, content)?
        paths.push(path)
    }
    paths
}
"""
skills_tail = extract_trailing(
    existing_skills,
    "/// Install in catalog order",
    default_skills_tail,
)
if not skills_tail.endswith("\n"):
    skills_tail += "\n"

skill_names_lit = ", ".join(f'"{name}"' for name in skill_order)
skill_arms = []
for name in skill_order:
    src_path = os.path.join(repo, "skills", name, "SKILL.md")
    body = read_text(src_path)
    skill_arms.append(f'        "{name}" => .Some({raw_str(body)}),')

skills_out = (
    "namespace drip.cli\n"
    "\n"
    "pub fn skill_names() -> Vec<str> {\n"
    f"    [{skill_names_lit}]\n"
    "}\n"
    "\n"
    "// Keep each literal byte-identical to skills/<name>/SKILL.md, including its final newline.\n"
    "pub fn skill_content(name: str) -> Option<str> {\n"
    "    match name {\n"
    + "\n".join(skill_arms)
    + "\n"
    "        _ => .None,\n"
    "    }\n"
    "}\n"
    "\n"
    + skills_tail
)

skills_changed = write_if_changed(skills_embed_path, skills_out)
print(
    f"sync-embeds: packages/cli/src/skills_embed.blood "
    f"({'updated' if skills_changed else 'up to date'}, {len(skill_order)} skills)"
)

# 2. packages/web/src/agent_docs_embed.blood
docs_embed_path = os.path.join(repo, "packages", "web", "src", "agent_docs_embed.blood")
existing_docs = read_text(docs_embed_path) if os.path.exists(docs_embed_path) else ""

base_docs = [
    "skill.md",
    "llms-full.txt",
    "SETUP.md",
    "MCP.md",
    "recipes.md",
]
for rel in base_docs:
    full = os.path.join(repo, "docs", rel)
    if not os.path.isfile(full):
        sys.exit(f"sync-embeds: missing required doc {full}")

m_paths = re.search(
    r'pub fn agent_doc_paths\(\) -> Vec<str> \{\s*\[([^\]]*)\]\s*\}',
    existing_docs,
    re.S,
)
existing_doc_paths = re.findall(r'"([^"]+)"', m_paths.group(1)) if m_paths else []

discovered_recipes = sorted(
    f"recipes/{os.path.basename(p)}"
    for p in glob.glob(os.path.join(repo, "docs", "recipes", "*.md"))
)
discovered_recipe_set = set(discovered_recipes)

recipe_order = [
    p for p in existing_doc_paths if p.startswith("recipes/") and p in discovered_recipe_set
]
for r in discovered_recipes:
    if r not in recipe_order:
        recipe_order.append(r)

doc_paths = base_docs + recipe_order

default_docs_tail = """/// Look up one allowlisted recipe doc by its exact filename (e.g. `"wake-a-coordinator.md"`).
pub fn recipe_doc(file: str) -> Option<AgentDoc> {
    if file.is_empty() || file.contains("/") || file.contains("\\\\") || file.contains("..") { return .None }
    agent_doc("recipes/${file}")
}

/// All embedded agent docs in deterministic export order.
pub fn all_agent_docs() -> Vec<AgentDoc> {
    let out: Vec<AgentDoc> = []
    for path in agent_doc_paths() {
        if agent_doc(path) is .Some(doc) { out.push(doc) }
    }
    out
}
"""
docs_tail = extract_trailing(
    existing_docs,
    "/// Look up one allowlisted recipe doc",
    default_docs_tail,
)
if not docs_tail.endswith("\n"):
    docs_tail += "\n"

path_lines = "\n".join(f'        "{rel}",' for rel in doc_paths)
doc_arms = []
for rel in doc_paths:
    src_path = os.path.join(repo, "docs", *rel.split("/"))
    body = read_text(src_path)
    ctype = "TEXT_TYPE" if rel.endswith(".txt") else "MARKDOWN_TYPE"
    doc_arms.append(
        f'        "{rel}" => .Some(AgentDoc {{ rel_path: "{rel}", content_type: {ctype}, content: {raw_str(body)} }}),'
    )

docs_out = (
    "/// Embedded public agent documentation served by `drip up` and exported by `drip site export`.\n"
    "/// Keep each literal byte-identical to `docs/<rel_path>`, including its final newline.\n"
    "namespace drip.web\n"
    "\n"
    'priv const MARKDOWN_TYPE: str = "text/markdown; charset=utf-8"\n'
    'priv const TEXT_TYPE: str = "text/plain; charset=utf-8"\n'
    "\n"
    "/// One embedded public agent documentation file.\n"
    "@derive(Eq)\n"
    "pub struct AgentDoc {\n"
    '    /// Path relative to the site root, using `/` (e.g. `"skill.md"` or `"recipes/wake-a-coordinator.md"`).\n'
    "    pub rel_path: str\n"
    "    /// MIME content type with UTF-8 charset.\n"
    "    pub content_type: str\n"
    "    /// Exact UTF-8 contents of `docs/<rel_path>`.\n"
    "    pub content: str\n"
    "}\n"
    "\n"
    "/// Relative paths of all embedded agent docs in deterministic export order.\n"
    "pub fn agent_doc_paths() -> Vec<str> {\n"
    "    [\n"
    + path_lines
    + "\n"
    "    ]\n"
    "}\n"
    "\n"
    "/// Returns the embedded doc for `rel_path` (relative to the site root, without a leading `/`).\n"
    "pub fn agent_doc(rel_path: str) -> Option<AgentDoc> {\n"
    "    match rel_path {\n"
    + "\n".join(doc_arms)
    + "\n"
    "        _ => .None,\n"
    "    }\n"
    "}\n"
    "\n"
    + docs_tail
)

docs_changed = write_if_changed(docs_embed_path, docs_out)
print(
    f"sync-embeds: packages/web/src/agent_docs_embed.blood "
    f"({'updated' if docs_changed else 'up to date'}, {len(doc_paths)} docs)"
)
PY

# Step 3: Export static GitHub Pages site (`docs/index.html`, `docs/favicon.svg`, `docs/.nojekyll`, ...).
if [ -n "$drip_bin" ]; then
  if [[ "$drip_bin" == */* ]]; then
    [ -x "$drip_bin" ] || die "drip binary '$drip_bin' is not executable" 1
  else
    command -v "$drip_bin" >/dev/null 2>&1 || die "drip binary '$drip_bin' not found on PATH" 1
  fi
  export_dir="$tmp_dir/site-export"
  "$drip_bin" site export "$export_dir" >/dev/null
  # Copy static site assets without letting a prebuilt binary overwrite source docs in docs/.
  for asset in index.html favicon.svg .nojekyll; do
    if [ -f "$export_dir/$asset" ]; then
      cp "$export_dir/$asset" "$repo_root/docs/$asset"
    fi
  done
  printf 'sync-embeds: exported static site assets into docs/ using %s\n' "$drip_bin"
else
  if [ -z "$blood_bin" ]; then
    if command -v blood >/dev/null 2>&1; then
      blood_bin=$(command -v blood)
    elif [ -x "$HOME/.blood/bin/blood" ]; then
      blood_bin="$HOME/.blood/bin/blood"
    else
      die "blood compiler not found (set --blood, BLOOD_BIN, or pass --bin PATH)" 1
    fi
  fi
  built_bin="$tmp_dir/drip"
  printf 'sync-embeds: building drip binary via %s...\n' "$blood_bin"
  "$blood_bin" build drip.cli.main -o "$built_bin"
  "$built_bin" site export docs >/dev/null
  printf 'sync-embeds: exported static site into docs/ using rebuilt binary\n'
fi
