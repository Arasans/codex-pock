#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WIDGET="$HERE/CodexAgentWidget.pock"
HOOK="$HERE/CodexPockHook"

if [[ ! -d "$WIDGET" || ! -f "$HOOK" || ! -f "$HERE/install_widget.py" || ! -f "$HERE/install_hooks.py" ]]; then
  echo "This installer must stay beside its widget, hook, and Python installer files." >&2
  exit 1
fi
/usr/bin/codesign --verify --strict "$WIDGET"
/usr/bin/codesign --verify --strict "$HOOK"

POCK_APP="${POCK_APP:-}"
if [[ -n "$POCK_APP" && ! -f "$POCK_APP/Contents/MacOS/Pock" ]]; then
  echo "POCK_APP does not point to a valid Pock.app: $POCK_APP" >&2
  exit 1
fi
for candidate in "$POCK_APP" "/Applications/Pock.app" "$HOME/Applications/Pock.app" "$HOME/Downloads/Pock.app"; do
  if [[ -n "$candidate" && -f "$candidate/Contents/MacOS/Pock" ]]; then
    POCK_APP="$candidate"
    break
  fi
done
if [[ -z "$POCK_APP" ]]; then
  echo "Pock.app was not found. Install Pock or set POCK_APP to its location, then run this installer again." >&2
  exit 1
fi

/usr/bin/python3 "$HERE/install_widget.py" "$WIDGET" "$POCK_APP"
/usr/bin/python3 "$HERE/install_hooks.py" "$HOOK"
echo "Review and trust CodexPockHook in Codex Settings > Hooks before it runs."
