#!/usr/bin/env bash
# install.sh — link (or copy) agent skills and rules from this repo into local config dirs.
# Compatible with macOS Bash 3.2 and Linux Bash 4+/5+.
#
# Usage: ./install.sh [--copy] [--only agy|claude|codex|all]

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE="link"
ONLY="all"

usage() {
  echo "Usage: $(basename "$0") [--copy] [--only agy|claude|codex|all]" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --copy) MODE="copy"; shift ;;
    --only)
      [ "$#" -ge 2 ] || usage
      ONLY="$2"; shift 2
      case "$ONLY" in
        agy|claude|codex|all) ;;
        *) echo "!! invalid --only value: $ONLY" >&2; usage ;;
      esac
      ;;
    -h|--help) usage ;;
    *) echo "!! unknown argument: $1" >&2; usage ;;
  esac
done

should_skip() {
  local base
  base="$(basename "$1")"
  case "$base" in
    .gitkeep|.DS_Store|scorecard.jsonl|*.bak|*.bak-*|*.bak.*|*.swp|*~) return 0 ;;
    *) return 1 ;;
  esac
}

install_file() {
  local src="$1"
  local dst="$2"
  local dst_dir
  dst_dir="$(dirname "$dst")"

  mkdir -p "$dst_dir"

  if [ "$MODE" = "copy" ]; then
    [ -L "$dst" ] && rm -f "$dst"
    cp -p "$src" "$dst"
    echo "[copy] $dst"
    return 0
  fi

  if [ -L "$dst" ]; then
    local cur
    cur="$(readlink "$dst" || true)"
    if [ "$cur" = "$src" ]; then
      echo "[ok]   $dst -> $src"
      return 0
    fi
    ln -sfn "$src" "$dst"
    echo "[link] $dst -> $src"
    return 0
  fi

  if [ -e "$dst" ]; then
    if ! cmp -s "$src" "$dst"; then
      local backup="${dst}.bak.$(date +%Y%m%d_%H%M%S)"
      mv "$dst" "$backup"
      echo "[bak]  $dst -> $backup"
    fi
  fi

  ln -sfn "$src" "$dst"
  echo "[link] $dst -> $src"
}

# Install each file under src_root into real directories under dst_root.
# Using real directories + file symlinks keeps directory scanners happy and
# keeps machine-local files (like scorecard.jsonl) outside the git repo.
install_tree() {
  local src_root="$1"
  local dst_root="$2"
  [ -d "$src_root" ] || return 0

  # If a skill directory itself was previously symlinked, replace it with a real dir
  # so we don't write links back into the symlink target.
  local skill_dir skill_name dst_skill
  for skill_dir in "$src_root"/*; do
    [ -d "$skill_dir" ] || continue
    skill_name="$(basename "$skill_dir")"
    dst_skill="$dst_root/$skill_name"
    if [ -L "$dst_skill" ]; then
      rm -f "$dst_skill"
    fi
  done

  local src rel dst
  while IFS= read -r src; do
    [ -n "$src" ] || continue
    should_skip "$src" && continue
    rel="${src#$src_root/}"
    dst="$dst_root/$rel"
    install_file "$src" "$dst"
  done < <(find "$src_root" -type f | sort)
}

ensure_global_gitignore() {
  local ignore_file="$HOME/.config/git/ignore"
  mkdir -p "$(dirname "$ignore_file")"
  touch "$ignore_file"
  if ! grep -qxF '.council_runs/' "$ignore_file" 2>/dev/null; then
    printf '\n.council_runs/\n' >> "$ignore_file"
    echo "[git]  added .council_runs/ to $ignore_file"
  else
    echo "[ok]   .council_runs/ already in $ignore_file"
  fi
}

check_council_deps() {
  local check_path="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
  local missing="" bin
  echo ""
  echo "==> Checking council peer CLIs (using fanout.sh PATH):"
  for bin in python3 claude codex grok; do
    local found
    found="$(PATH="$check_path" command -v "$bin" 2>/dev/null || true)"
    if [ -n "$found" ]; then
      echo "    [ok]      $bin -> $found"
    else
      echo "    [missing] $bin"
      missing="$missing $bin"
    fi
  done
  if [ -n "$missing" ]; then
    echo "    Note: missing tools above won't block install, but council skips/fails absent peers."
    echo "    If installed elsewhere (e.g. nvm/npm-global), symlink them into ~/.local/bin."
  fi
}

installed_any=0

if [ "$ONLY" = "all" ] || [ "$ONLY" = "agy" ]; then
  if [ -d "$REPO_DIR/agy/skills" ]; then
    echo "==> Installing agy skills -> $HOME/.gemini/config/skills"
    install_tree "$REPO_DIR/shared/skills" "$HOME/.gemini/config/skills"
    install_tree "$REPO_DIR/agy/skills" "$HOME/.gemini/config/skills"
    installed_any=1
  fi
fi

if [ "$ONLY" = "all" ] || [ "$ONLY" = "claude" ]; then
  if [ -d "$REPO_DIR/claude/skills" ]; then
    echo "==> Installing claude skills -> $HOME/.claude/skills"
    install_tree "$REPO_DIR/shared/skills" "$HOME/.claude/skills"
    install_tree "$REPO_DIR/claude/skills" "$HOME/.claude/skills"
    installed_any=1
  fi
fi

if [ "$ONLY" = "all" ] || [ "$ONLY" = "codex" ]; then
  if [ -d "$REPO_DIR/codex/skills" ]; then
    echo "==> Installing codex skills -> $HOME/.codex/skills"
    install_tree "$REPO_DIR/shared/skills" "$HOME/.codex/skills"
    install_tree "$REPO_DIR/codex/skills" "$HOME/.codex/skills"
    installed_any=1
  fi
  if [ -d "$REPO_DIR/codex/rules" ]; then
    echo "==> Installing codex rules -> $HOME/.codex/rules"
    install_tree "$REPO_DIR/codex/rules" "$HOME/.codex/rules"
    installed_any=1
  fi
fi

if [ "$installed_any" -eq 0 ]; then
  echo "!! Nothing matched --only $ONLY in $REPO_DIR" >&2
  exit 1
fi

if [ -d "$REPO_DIR/agy/skills/council" ] || [ -d "$REPO_DIR/claude/skills/council" ]; then
  ensure_global_gitignore
  check_council_deps
fi

echo ""
echo "==> Done."
