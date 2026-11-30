#!/bin/bash
# Refresh the editable CLI forks when their pinned integration revisions change.
# Preserve tracked local edits, other branches and divergent history.
set -euo pipefail

SRC_ROOT="${DOTFILES_SRC_ROOT:-$HOME/src}"
MYCLI_REVISION=408c436e87079800f0c222fec465aae39f9ddcca
PGCLI_REVISION=bddaac111c9d8a4b0c8879a0678977b494f46272

if ! command -v uv >/dev/null 2>&1; then
  echo '[WARN] SQL clients: uv is missing; rerun this script after installing Brewfile packages.'
  exit 0
fi

# The warmup below looks the tool up on PATH, but ~/.local/bin is not on PATH while chezmoi applies
# (it made every warmup fail with 127 and uv print a PATH warning).
if uv_bin="$(uv tool dir --bin 2>/dev/null)" && [ -n "$uv_bin" ]; then export PATH="$uv_bin:$PATH"; fi
# --python 3.14: sqlglotc (a mycli dependency) has prebuilt wheels only up to 3.14. Without it uv can pick
# brew's python@3.15 and fall back to a source build (mypyc, minutes) that fails. Raise it once wheels exist.

update_client() {
  local tool=$1 branch=$2 revision=$3
  shift 3
  local repo="https://github.com/ggiho/$tool.git"
  local dir="$SRC_ROOT/github.com/ggiho/$tool"
  if [ ! -d "$dir" ]; then
    mkdir -p "$(dirname "$dir")"
    if ! git clone --branch "$branch" "$repo" "$dir"; then
      echo "[WARN] $tool: clone failed; keeping existing installation"
      return 0
    fi
  fi
  if [ "$(git -C "$dir" branch --show-current)" != "$branch" ] ||
     ! git -C "$dir" diff --quiet || ! git -C "$dir" diff --cached --quiet; then
    echo "[WARN] $tool: different branch or local edits; update manually in $dir"
    return 0
  fi
  if ! git -C "$dir" fetch --quiet "$repo" "$branch"; then
    echo "[WARN] $tool: fetch failed; keeping existing installation"
    return 0
  fi
  if ! git -C "$dir" merge-base --is-ancestor "$revision" HEAD; then
    if ! git -C "$dir" merge-base --is-ancestor HEAD "$revision"; then
      echo "[WARN] $tool: divergent history; update manually in $dir"
      return 0
    fi
    git -C "$dir" merge --ff-only "$revision" || return 0
  fi
  if uv tool install --editable "$dir" --force --compile-bytecode --python 3.14 "$@"; then
    # Load Python/native modules during setup, without opening a DB connection.
    "$tool" --version >/dev/null 2>&1 ||
      echo "[WARN] $tool: startup warmup failed; check the installation manually"
  else
    echo "[WARN] $tool: editable installation failed; retry manually"
  fi
}

update_client pgcli feature/atuin-history "$PGCLI_REVISION" \
  --with 'psycopg>=3.3.5' --with 'psycopg-binary>=3.3.5' --with 'catppuccin[pygments]'
update_client mycli feature/table-aliases-and-paste-hygiene "$MYCLI_REVISION" \
  --with 'mycli[all]' --with 'catppuccin[pygments]'
