#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FORCE_OVERWRITE=0
INSTALL_APP=1
INSTALL_SKILL=1

for arg in "$@"; do
  case "$arg" in
    --force) FORCE_OVERWRITE=1 ;;
    --no-app) INSTALL_APP=0 ;;
    --no-skill) INSTALL_SKILL=0 ;;
    -h|--help)
      echo "Usage: ./scripts/install.sh [--force] [--no-app] [--no-skill]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

"$REPO_ROOT/scripts/build-app.sh"

BIN_DIR="$(cd "$REPO_ROOT" && swift build -c release --show-bin-path)"
mkdir -p "$HOME/.local/bin"

echo "Installing csub CLI to $HOME/.local/bin/csub..."
cp "$BIN_DIR/csub" "$HOME/.local/bin/csub.tmp.$$"
chmod 755 "$HOME/.local/bin/csub.tmp.$$"
mv "$HOME/.local/bin/csub.tmp.$$" "$HOME/.local/bin/csub"

echo "Installing claude PATH shim..."
"$HOME/.local/bin/csub" shim install

if [ "$INSTALL_APP" -eq 1 ]; then
  TARGET_APP="/Applications/S8.app"
  if [ -e "$TARGET_APP" ] && [ "$FORCE_OVERWRITE" -ne 1 ]; then
    echo "Existing $TARGET_APP found. Re-run with --force to replace it, or copy dist/S8.app manually."
  else
    echo "Installing S8.app to $TARGET_APP..."
    rm -rf "$TARGET_APP"
    cp -R "$REPO_ROOT/dist/S8.app" "$TARGET_APP"
    # The app was called CSubBar, then briefly Baton (2026-11-25). An old copy (same bundle id) goes
    # to the Trash, so Launch Services and the login item find one app; S8 re-registers the login item.
    for OLD_NAME in CSubBar Baton; do
      OLD_APP="/Applications/$OLD_NAME.app"
      if [ -d "$OLD_APP" ] && [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$OLD_APP/Contents/Info.plist" 2>/dev/null)" = "com.csub.CSubBar" ]; then
        pkill -x "$OLD_NAME" 2>/dev/null || true
        TRASHED="$HOME/.Trash/$OLD_NAME.app"
        [ -e "$TRASHED" ] && TRASHED="$HOME/.Trash/$OLD_NAME $(date +%Y-%m-%d-%H%M%S).app"
        mv "$OLD_APP" "$TRASHED"
        echo "Moved the old $OLD_NAME.app to the Trash (the app is now called S8)."
      fi
    done
  fi
fi

if [ "$INSTALL_SKILL" -eq 1 ]; then
  SKILL_DEST="$HOME/.claude/skills/claude-sub-switcher"
  mkdir -p "$SKILL_DEST"
  cp "$REPO_ROOT/skill/claude-sub-switcher/SKILL.md" "$SKILL_DEST/SKILL.md"
  echo "Installed Claude Code agent skill to $SKILL_DEST/SKILL.md"
  # /handoff for Claude Code and $handoff for Codex.
  for HANDOFF_DEST in "$HOME/.claude/skills/handoff" "$HOME/.codex/skills/handoff"; do
    [ -d "$(dirname "$HANDOFF_DEST")" ] || continue
    mkdir -p "$HANDOFF_DEST"
    cp "$REPO_ROOT/skill/handoff/SKILL.md" "$HANDOFF_DEST/SKILL.md"
    echo "Installed handoff skill to $HANDOFF_DEST/SKILL.md"
  done
fi

echo ""
echo "Installation complete. Run 'csub setup' once to connect Terminal and T3 Code, then 'csub doctor' to check."
