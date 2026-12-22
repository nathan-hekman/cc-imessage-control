#!/bin/bash
# Run one shell command in a new Terminal.app window by opening a .command file.
#
# Usage: open_in_terminal.sh "<shell command>"
#
# Terminal opens a .command file with no Automation grant. A background service
# cannot send Terminal AppleEvents until a person clicks Allow. The file deletes
# itself, then runs the command in a login shell so PATH matches a window
# opened by hand.
set -euo pipefail

cmd="${1:?usage: open_in_terminal.sh <shell command>}"
dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.cc-remote-launches"
mkdir -p "$dir"
chmod 700 "$dir"
file="$(mktemp "$dir/launch.XXXXXX")"
mv "$file" "$file.command"
file="$file.command"
{
  echo '#!/bin/zsh -l'
  echo 'rm -f -- "$0"'
  printf '%s\n' "$cmd"
} > "$file"
chmod 700 "$file"
/usr/bin/open -a Terminal "$file"
