#!/bin/bash
# skill-router.sh — "skill <phrase>" iMessage entry point for cc-imessage-control.
#
# Companion to claude-router.sh, but resolves the inbound phrase to a SLASH
# COMMAND (not a project dir). Opens a new Terminal.app window cwd'd at the
# owning plugin's project dir, running `claude --remote-control <slug>
# "/<command>"` so the new session shows up in the iOS Claude app instantly
# and is doing real work on open.
#
# Called by:
#   - macOS: Shortcuts "Run Shell Script" action when an incoming iMessage
#     starts with "skill". Either:
#       (a) directly, with $1 = the message body, OR
#       (b) via claude-router.sh's keyword dispatcher (claude-router.sh
#           detects the "skill" prefix and exec's this script).
#   - Linux: bin/cc_imessage_listen.py HTTP listener (same dispatch path).
#
# Why a separate script: claude-router.sh resolves to a PROJECT
# (build_project_list.sh / infer_project.sh) and starts a generic Claude
# session there. This router resolves to a SLASH COMMAND from an installed
# plugin's commands/ directory and bakes the slash-command invocation
# into the launch line.
#
# Compatibility: written for /bin/bash 3.2 (macOS default — Shortcuts uses
# this shell). No associative arrays.
#
# Flags:
#   --dry-run   Resolve and print the launch command; do NOT open Terminal
#               and do NOT send confirmation. For offline testing.
#
# Extending: edit CMD_NAMES + CMD_DIRS + alias_to_cmd() below to add commands
# from OTHER plugins (or to give a scrape-collection skill a nicer project dir
# or alias). You do NOT need to hand-wire scrape-collection skills anymore —
# every skill + slash command in the scrape-collection plugin is auto-registered
# at startup by register_scrape_collection_skills() (see below), so a brand-new
# skill such as `collection-advisor` is reachable over iMessage the moment its
# file exists. Hand-wired CMD_NAMES entries still win for dir/alias overrides.

set -uo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
LOG_DIR="${CC_REMOTE_LOG_DIR:-${CC_IMESSAGE_LOG_DIR:-$CLAUDE_DIR/.cc-remote-logs}}"
mkdir -p "$LOG_DIR" 2>/dev/null || LOG_DIR="$PROJECT_DIR/logs" && mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/skill-router.log"

# Non-interactive shells (Shortcuts on macOS, systemd on Linux) don't load
# the user's .zshrc/.bashrc. Make `claude` findable.
export PATH="$HOME/.local/bin:$HOME/.claude/local:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG_FILE"
}

# Load config (same precedence as claude-router.sh).
load_env() {
  local f="$1"
  [ -f "$f" ] || return 1
  set -a
  # shellcheck disable=SC1090
  source "$f"
  set +a
  return 0
}
if [ -n "${CC_REMOTE_ENV:-}" ] && load_env "$CC_REMOTE_ENV"; then :
elif [ -n "${CC_IMESSAGE_ENV:-}" ] && load_env "$CC_IMESSAGE_ENV"; then :
elif load_env "$CLAUDE_DIR/.cc-remote-env"; then :
elif load_env "$CLAUDE_DIR/.cc-imessage-env"; then :
elif load_env "$PROJECT_DIR/.env"; then :
fi

PREFIX="${REPLY_PREFIX:-${IMESSAGE_PREFIX:-[cc-rc]}}"
SEND="$PROJECT_DIR/bin/imessage_send.sh"
PLATFORM="$(uname)"

# Model + reasoning effort for every remote-spawned session. The current
# Opus at "medium" effort with permission prompts skipped by default. The alias
# `opus` is deliberate — a pinned id (this was `claude-opus-4-8`) keeps
# spawning last year's model long after the alias has moved on, and matches
# what claude-router.sh already defaults to. Override by setting
# CC_LAUNCH_FLAGS in ~/.claude/.cc-remote-env. These flags are word-split
# into the launch command string below — they MUST be baked into the
# command, not exported, because the new Terminal/tmux shell does not
# inherit this process's env.
CC_LAUNCH_FLAGS="${CC_LAUNCH_FLAGS:-"--model opus --effort medium --dangerously-skip-permissions"}"

# reply <msg> — send an iMessage back on macOS; no-op elsewhere.
#
# When invoked from the launchd HTTP listener (CC_REMOTE_FROM_LISTENER=1),
# we skip the iMessage reply entirely. macOS TCC blocks AppleEvents
# (osascript -> Messages.app) from a launchd-spawned process, so the call
# hangs for ~60s and then silently fails — burning latency for no user
# benefit. Pushover delivers the same confirmation reliably from any
# context, so it is the canonical reply channel when running headless.
reply() {
  if [ "$PLATFORM" != "Darwin" ] || [ ! -x "$SEND" ]; then
    log "reply (skipped, non-Darwin or no sender): $1"
    return 0
  fi
  if [ "${CC_REMOTE_FROM_LISTENER:-0}" = "1" ]; then
    log "reply (launchd context, skipped — pushover handles it): $1"
    return 0
  fi
  "$SEND" "$1" >>"$LOG_FILE" 2>&1 || true
}

# pushover_notify <title> <message> [priority] [deep_link]
#   Send a Pushover ping IF a Pushover helper is configured. Set
#   CC_PUSHOVER_HELPER in ~/.claude/.cc-remote-env to the absolute path
#   of a script that accepts --title/--message/--priority/--url/--url-title.
#   Used for failure + success surfaces so the user sees something on
#   their phone even when iMessage reply is silent or filtered.
#   `deep_link` defaults to claude://code/ — tap opens the iOS Claude
#   Code tab. Pass an empty string to suppress the tap target.
#   Silent no-op if CC_PUSHOVER_HELPER is unset or the file is missing.
pushover_notify() {
  local title="$1" message="$2" priority="${3:-0}" deep_link="${4:-claude://code/}"
  local helper="${CC_PUSHOVER_HELPER:-}"
  if [ -f "$helper" ]; then
    if [ -n "$deep_link" ]; then
      python3 "$helper" --title "$title" --message "$message" --priority "$priority" --url "$deep_link" --url-title "Open Claude iOS" >>"$LOG_FILE" 2>&1 || true
    else
      python3 "$helper" --title "$title" --message "$message" --priority "$priority" >>"$LOG_FILE" 2>&1 || true
    fi
  fi
}

# -------------------------------------------------------------------- registry
#
# CMD_NAMES + CMD_DIRS: parallel arrays mapping each slash command Nathan
# has wired up here to the directory `claude` should cwd to when it fires.
#
# To add a new command from another plugin:
#   1. Append its canonical kebab-case name to CMD_NAMES.
#   2. Append the matching project dir (where you want `claude` to cwd) to
#      CMD_DIRS at the same index.
#   3. Add aliases in alias_to_cmd() below.

CMD_NAMES=(
  "update-financials"
  "daily-collection-summary"
  "morning-deals-headline"
  "cy-vault-ship"
  "heb-curbside-order"
)
CMD_DIRS=(
  "$HOME/Documents/scrape-collection"
  "$HOME/Documents/scrape-collection"
  "$HOME/Documents/scrape-collection"
  "$HOME/Documents/scrape-collection"
  "$HOME/Documents/Other Projects/heb-shopping-skill"
)

# ---------------------------------------------------- dynamic skill discovery
#
# Auto-register EVERY skill and slash command in the scrape-collection plugin
# so newly-created skills reach iMessage the instant their file lands — no
# edit to this router required. This is what makes "skill collection advisor"
# work the moment ~/Documents/scrape-collection/skills/collection-advisor/
# exists, without touching CMD_NAMES.
#
# Sources, unioned + deduped:
#   - commands/<slug>.md         (real slash commands)
#   - skills/<slug>/SKILL.md     (skills exposed as /<slug>; _-prefixed
#                                 support dirs like _shared are skipped)
# Anything already hand-wired above is left alone so its custom dir/alias wins.
# Override the scanned plugin dir with CC_SCRAPE_COLLECTION_DIR.
SC_DIR="${CC_SCRAPE_COLLECTION_DIR:-$HOME/Documents/scrape-collection}"

_already_registered() {
  local needle="$1" c
  for c in "${CMD_NAMES[@]}"; do
    [ "$c" = "$needle" ] && return 0
  done
  return 1
}

register_scrape_collection_skills() {
  [ -d "$SC_DIR" ] || return 0
  local f d b slug
  if [ -d "$SC_DIR/commands" ]; then
    for f in "$SC_DIR/commands"/*.md; do
      [ -f "$f" ] || continue
      b="$(basename "$f")"; slug="${b%.md}"
      _already_registered "$slug" && continue
      CMD_NAMES+=("$slug"); CMD_DIRS+=("$SC_DIR")
    done
  fi
  if [ -d "$SC_DIR/skills" ]; then
    for d in "$SC_DIR/skills"/*/; do
      [ -d "$d" ] || continue
      b="$(basename "$d")"
      case "$b" in _*) continue ;; esac
      [ -f "$d/SKILL.md" ] || continue
      _already_registered "$b" && continue
      CMD_NAMES+=("$b"); CMD_DIRS+=("$SC_DIR")
    done
  fi
}
register_scrape_collection_skills

# Pure-function alias map. Returns canonical command name or empty string.
alias_to_cmd() {
  case "$1" in
    "financials"|"update financials"|"update fin"|"fin"|"do financials"|"run financials")
      echo "update-financials" ;;
    "collection"|"daily"|"daily collection"|"daily summary"|"collection summary"|"daily collection summary"|"review collection"|"review my collection")
      echo "daily-collection-summary" ;;
    "morning"|"morning deals"|"morning report"|"morning headline"|"deals headline"|"morning deals headline")
      echo "morning-deals-headline" ;;
    "cy"|"vault"|"cy vault"|"cy ship"|"vault ship"|"cy vault ship"|"courtyard"|"courtyard ship"|"courtyard vault"|"ship cy")
      echo "cy-vault-ship" ;;
    "heb"|"heb order"|"heb curbside"|"curbside"|"curbside order"|"groceries"|"grocery"|"grocery order"|"grocery shopping"|"weekly groceries"|"shopping"|"heb shopping"|"order groceries")
      echo "heb-curbside-order" ;;
    *)
      echo "" ;;
  esac
}

cmd_index() {
  local needle="$1"
  local i=0
  for cmd in "${CMD_NAMES[@]}"; do
    if [ "$cmd" = "$needle" ]; then
      echo "$i"
      return 0
    fi
    i=$((i + 1))
  done
  echo "-1"
}

# -------------------------------------------------------------------- input
# --list: print every registered skill name (one per line) and exit. Used by
# claude-router.sh's `list` command to build the iOS Shortcut tap-menu. Runs
# AFTER register_scrape_collection_skills(), so brand-new skills are included.
if [ "${1:-}" = "--list" ]; then
  printf '%s\n' "${CMD_NAMES[@]}"
  exit 0
fi

# --match: silent resolver used by claude-router.sh's `pick` verb to decide
# "is this phrase a skill?". Prints the resolved skill name + exit 0 on a hit,
# or exit 1 with NO output and NO iMessage/Pushover side effects on a miss.
MATCH_ONLY=0
if [ "${1:-}" = "--match" ]; then
  MATCH_ONLY=1
  shift
fi

DRY_RUN=0
if [ "${1:-}" = "--dry-run" ]; then
  DRY_RUN=1
  shift
fi

raw_input="${1:-}"
# Fall back to stdin if the caller piped input.
if [ -z "$raw_input" ] && [ ! -t 0 ]; then
  raw_input="$(cat)"
fi
log "Received: '$raw_input' (dry_run=$DRY_RUN)"

if [ -z "$raw_input" ]; then
  log "ERROR: no input"
  reply "skill router: no input from Shortcut."
  exit 1
fi

# Master kill-switch. `/cc-imessage-control off` creates this file; `on`
# removes it. Skip processing when present. (Skip the check in dry-run
# so testing still resolves matches.)
DISABLE_FLAG="$CLAUDE_DIR/.cc-remote-disabled"
if [ "$DRY_RUN" -eq 0 ] && [ "$MATCH_ONLY" -eq 0 ] && [ -f "$DISABLE_FLAG" ]; then
  log "ignored: cc-imessage-control is OFF (flag at $DISABLE_FLAG)"
  reply "cc-imessage-control is OFF — run /cc-imessage-control on to re-enable"
  pushover_notify "cc-imessage-control OFF — text ignored" "Got: '$raw_input'. Run /cc-imessage-control on to re-enable." 0
  exit 0
fi

# Loop avoidance: ignore replies that came from us.
case "$raw_input" in
  "$PREFIX"*)
    log "ignored: matches reply prefix"
    exit 0
    ;;
esac

# Strip leading "skill" keyword (case-insensitive), tolerating punctuation.
phrase="$(echo "$raw_input" | sed -E 's/^[[:space:]]*[Ss][Kk][Ii][Ll][Ll][[:space:],:.-]+//')"
phrase_norm="$(echo "$phrase" | tr '[:upper:]' '[:lower:]' | tr -s ' ' | sed -E 's/^ +//; s/ +$//')"
log "Phrase after strip: '$phrase_norm'"

# ------------------------------------------------------- machine routing
# Same symmetric routing claude-router.sh does for projects, applied to
# skills. Without this, "skill cy vault ship n8bot" ran on whichever Mac
# received the message and the machine token was swallowed into the skill
# phrase, so it never even matched (found 2026-08-05).
#
# The token set is deliberately identical to claude-router.sh's, minus the
# model/effort words — skill launches take their flags from CC_LAUNCH_FLAGS.
# A skill name that legitimately contains one of these words would be
# misread, which is why the list stays closed and short.
_self_host=$(printf '%s' "${CC_MACHINE_PREFIX:-$(hostname -s)}" | tr '[:upper:]' '[:lower:]')
_target="${CC_DEFAULT_HOST:-n8server}"
_skill_phrase=""

# Join two-word machine names first ("n8 farm"); see claude-router.sh.
phrase_norm=$(printf '%s' "$phrase_norm" \
  | sed -E "s/(^| )(n8|nate|nate['’]?s)[ -]+(farm|bot)/\1n8\3/g")

for _word in $phrase_norm; do
  case "$_word" in
    n8server|n8s|prod|production) _target="n8server" ;;
    n8bot|bot|andi|andrea)        _target="n8bot" ;;
    n8farm|farm)                  _target="n8farm" ;;
    *) _skill_phrase="$_skill_phrase $_word" ;;
  esac
done

_skill_phrase=$(printf '%s' "$_skill_phrase" | sed -E 's/  +/ /g; s/^ +//; s/ +$//')
[ -n "$_skill_phrase" ] && phrase_norm="$_skill_phrase"
log "machine token: target=$_target self=$_self_host skill='$phrase_norm'"

# Forward to the peer Mac's HTTP listener when the target isn't this one.
# --match and --dry-run are side-effect-free probes, so they resolve locally
# and never forward. The forwarded phrase re-states the target so the remote
# pins to itself instead of bouncing the launch back (loop guard).
if [ "$_target" != "$_self_host" ] && [ "$MATCH_ONLY" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
  case "$_target" in
    n8server) _fwd_url="${CC_N8SERVER_URL:-}" ;;
    n8bot)    _fwd_url="${CC_N8BOT_URL:-}" ;;
    n8farm)   _fwd_url="${CC_N8FARM_URL:-}" ;;
    *)        _fwd_url="" ;;
  esac
  if [ -z "$_fwd_url" ]; then
    _url_var="CC_$(printf '%s' "$_target" | tr '[:lower:]' '[:upper:]')_URL"
    log "ERROR: no forward URL for $_target (set $_url_var in ~/.claude/.cc-remote-env)"
    reply "Can't reach $_target — no listener URL configured ($_url_var)."
    pushover_notify "Skill router: $_target not configured" "Set $_url_var in ~/.claude/.cc-remote-env to forward skills to $_target." 0
    exit 0
  fi
  _fwd_phrase="skill $phrase_norm $_target"
  log "routing to $_target via $_fwd_url: '$_fwd_phrase'"
  _http_code=$(curl -sf -o /dev/null -w '%{http_code}' -X POST "$_fwd_url/trigger" \
    -H "Authorization: Bearer ${CC_REMOTE_SECRET:-}" \
    --data "$_fwd_phrase" --max-time 12 2>>"$LOG_FILE")
  if [ "$_http_code" = "202" ]; then
    log "forwarded to $_target OK (http $_http_code)"
    reply "Routing to $_target: $_fwd_phrase"
    pushover_notify "Skill -> $_target" "$_fwd_phrase on $_target" 0 "claude://code/"
  else
    log "ERROR: forward to $_target failed (HTTP $_http_code)"
    reply "ERROR: forward to $_target failed (HTTP $_http_code)"
    pushover_notify "Skill router: $_target forward failed" "HTTP $_http_code forwarding '$_fwd_phrase' to $_target" 0
  fi
  exit 0
fi

if [ -z "$phrase_norm" ]; then
  [ "$MATCH_ONLY" -eq 1 ] && exit 1
  available="$(printf '%s, ' "${CMD_NAMES[@]}" | sed 's/, $//')"
  reply "skill router: nothing followed 'skill'. Try: $available"
  exit 1
fi

# -------------------------------------------------------------------- match
match=""

alias_hit="$(alias_to_cmd "$phrase_norm")"
if [ -n "$alias_hit" ]; then
  match="$alias_hit"
  log "Alias hit: '$phrase_norm' -> '$match'"
fi

if [ -z "$match" ]; then
  for cmd in "${CMD_NAMES[@]}"; do
    cmd_words="$(echo "$cmd" | tr '-' ' ')"
    if [ "$phrase_norm" = "$cmd" ] || [ "$phrase_norm" = "$cmd_words" ]; then
      match="$cmd"
      log "Exact-name hit: '$phrase_norm' -> '$match'"
      break
    fi
  done
fi

if [ -z "$match" ]; then
  best_score=0
  best_cmd=""
  for cmd in "${CMD_NAMES[@]}"; do
    cmd_words="$(echo "$cmd" | tr '-' ' ')"
    score=0
    for word in $phrase_norm; do
      if [ ${#word} -lt 3 ]; then continue; fi
      if echo " $cmd_words " | grep -qi " $word "; then
        score=$((score + 1))
      fi
    done
    if [ "$score" -gt "$best_score" ]; then
      best_score=$score
      best_cmd=$cmd
    fi
  done
  if [ -n "$best_cmd" ] && [ "$best_score" -gt 0 ]; then
    match="$best_cmd"
    log "Fuzzy hit (score=$best_score): '$phrase_norm' -> '$match'"
  fi
fi

if [ -z "$match" ]; then
  [ "$MATCH_ONLY" -eq 1 ] && exit 1
  log "ERROR: no command matched '$phrase_norm'"
  available="$(printf '%s, ' "${CMD_NAMES[@]}" | sed 's/, $//')"
  reply "skill router: no command matched '$phrase'. Available: $available"
  pushover_notify "skill router: no match" "Got 'skill $phrase'. Tried these: $available" 0
  exit 1
fi

# --match probe: resolved to a real skill — report it and stop (no launch).
if [ "$MATCH_ONLY" -eq 1 ]; then
  echo "$match"
  exit 0
fi

# -------------------------------------------------------------------- launch
idx="$(cmd_index "$match")"
project_dir="${CMD_DIRS[$idx]}"

if [ ! -d "$project_dir" ]; then
  log "ERROR: project dir missing for $match: $project_dir"
  reply "skill router: project dir not found for /$match — $project_dir"
  pushover_notify "skill router: project dir missing" "/$match needs $project_dir but it doesn't exist." 0
  exit 1
fi

_machine="${CC_MACHINE_PREFIX:-$(hostname -s)}"
slug="${_machine}-${match}-$(date +%Y%m%d-%H%M%S)"
launch_cmd="cd \"$project_dir\" && claude $CC_LAUNCH_FLAGS --remote-control \"$slug\" \"/$match\""

if [ "$DRY_RUN" -eq 1 ]; then
  log "DRY-RUN: would launch: $launch_cmd"
  echo "would-launch: $launch_cmd"
  exit 0
fi

log "Launching: $launch_cmd"

# See claude-router.sh: answer the first-run trust prompt before the terminal
# opens, or an unattended session sits on it forever.
"$PROJECT_DIR/bin/pretrust_project.sh" "$project_dir" 2>&1 | while read -r line; do
  log "$line"
done

launch_macos() {
  # Launch the skill session in a native Terminal.app window — one visible
  # window per session, nothing hidden inside a multiplexer. See
  # claude-router.sh launch_macos for the full rationale on dropping tmux/tmuxy.
  local _claude_bin
  _claude_bin=$(command -v claude 2>/dev/null || true)
  if [ -z "$_claude_bin" ]; then
    log "ERROR: claude binary not found in PATH after router PATH export"
    return 1
  fi
  # Build the shell command and hand it to osascript via argv so paths with
  # spaces don't need AppleScript-string escaping.
  local cmd="cd \"$project_dir\" && \"$_claude_bin\" $CC_LAUNCH_FLAGS --remote-control \"$slug\" \"/$match\""
  # CC_TERMINAL_LAUNCH=open: hand Terminal a .command file instead of an
  # AppleEvent. Sending AppleEvents from the background listener needs an
  # Automation grant, which only a person at the screen can give.
  if [ "${CC_TERMINAL_LAUNCH:-}" = "open" ]; then
    "$PROJECT_DIR/bin/open_in_terminal.sh" "$cmd" >>"$LOG_FILE" 2>&1 \
      || { log "ERROR: Terminal.app launch failed (open)"; return 1; }
    log "launched (Terminal.app, open): slug=$slug claude=$_claude_bin"
    return 0
  fi
  osascript - "$cmd" <<'APPLESCRIPT'
on run argv
  tell application "Terminal"
    activate
    do script (item 1 of argv)
  end tell
end run
APPLESCRIPT
  local _rc=$?
  if [ "$_rc" -ne 0 ]; then
    log "ERROR: Terminal.app launch failed (osascript rc=$_rc)"
    return 1
  fi
  log "launched (Terminal.app): slug=$slug skill=/$match claude=$_claude_bin"
  return 0
}

launch_linux() {
  local cmd="$launch_cmd; exec \${SHELL:-bash}"
  if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
    if command -v tmux >/dev/null 2>&1; then
      tmux new-session -d -s "$slug" -c "$project_dir" "claude $CC_LAUNCH_FLAGS --remote-control \"$slug\" \"/$match\""
      return 0
    fi
    return 1
  fi
  for term in x-terminal-emulator gnome-terminal konsole tilix kitty alacritty xterm; do
    if command -v "$term" >/dev/null 2>&1; then
      case "$term" in
        gnome-terminal)   "$term" -- bash -c "$cmd" >/dev/null 2>&1 & ;;
        konsole|tilix)    "$term" -e bash -c "$cmd" >/dev/null 2>&1 & ;;
        kitty|alacritty)  "$term" -e bash -c "$cmd" >/dev/null 2>&1 & ;;
        xterm|x-terminal-emulator) "$term" -e "bash -c '$cmd'" >/dev/null 2>&1 & ;;
      esac
      return 0
    fi
  done
  return 1
}

case "$PLATFORM" in
  Darwin) launch_macos ;;
  Linux)
    if ! launch_linux; then
      log "ERROR: linux launch failed"
      reply "skill router: terminal launch failed"
      pushover_notify "skill router: terminal launch failed" "/$match couldn't open a terminal on this Linux box." 0
      exit 1
    fi
    ;;
  *)
    log "ERROR: unsupported platform $PLATFORM"
    reply "skill router: unsupported platform"
    pushover_notify "skill router: unsupported platform" "Got platform '$PLATFORM' — only macOS + Linux supported." 0
    exit 1
    ;;
esac

reply "skill /$match firing. Session: $slug. Open Claude on iOS: claude://code/"
pushover_notify "skill /$match firing" "Session: $slug. Tap below to open Claude iOS." 0 "claude://code/"
log "Launched OK: slug=$slug match=$match"
