#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/state" "$WORK/sessions/session-1"
LOG="$WORK/herdr.log"

cat > "$WORK/bin/herdr" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HERDR_STUB_LOG"
if [ "$1 $2" = "pane list" ]; then
  printf '%s\n' '{"panes":[]}'
fi
exit 0
STUB
chmod +x "$WORK/bin/herdr"

run_hook() {
  local event="$1" tool="${2:-}" session="${3:-session-1}"
  printf '{"hook_event_name":"%s","session_id":"%s","cwd":"/tmp","attributes":{"tool_input":{"tool_name":"%s"}}}' "$event" "$session" "$tool" | env \
    HERDR_BIN_PATH="$WORK/bin/herdr" \
    HERDR_STUB_LOG="$LOG" \
    HERDR_ROVO_STATE_DIR="$WORK/state" \
    ROVO_SESSIONS_DIR="$WORK/sessions" \
    HERDR_PANE_ID="w1:p3" \
    bash "$REPO_ROOT/bin/rovo-herdr-hook"
}

last_state() {
  grep -F 'pane report-agent w1:p3' "$LOG" | tail -n1
}

assert_state() {
  if ! last_state | grep -Fq -- "--state $1"; then
    echo "FAIL: $2" >&2
    echo "last report: $(last_state)" >&2
    exit 1
  fi
}

run_hook on_tool_start ask_user_questions
assert_state blocked "interactive question start should report blocked"

mkdir -p "$WORK/sessions/session-1/subagents/child-1"
run_hook on_session_start "" child-1
assert_state blocked "subagent session events must not clear a pending question"

run_hook on_tool_start bash
assert_state blocked "unrelated tool events must not overwrite a pending question"

run_hook on_complete
assert_state blocked "completion must not mark a pending question done"

run_hook on_tool_end bash
assert_state blocked "unrelated tool completion must not clear a pending question"

run_hook on_user_prompt
assert_state working "answering the question should resume working"

run_hook on_complete
assert_state idle "completion after the answer should report idle"

run_hook on_tool_start ask_user_questions
run_hook on_error
assert_state blocked "an error should retain the blocked state"
last_state | grep -Fq -- '--message Rovo Dev hit an error' || exit 1
run_hook on_complete
assert_state idle "an error must clear the abandoned question"

run_hook on_tool_start ask_user_questions
run_hook on_session_end
assert_state idle "ending a session with a pending question should report idle"
last_state | grep -Fq -- '--message Rovo Dev session ended' || exit 1
[ ! -e "$WORK/state/hooked/w1:p3" ] || exit 1

run_hook on_tool_start ask_user_questions
mkdir -p "$WORK/sessions/session-2"
run_hook on_session_start "" session-2
assert_state idle "a replacement session must not inherit a pending question"

# The scanner must also release a wait when Rovo exits without a final hook.
run_hook on_tool_start ask_user_questions
printf '%s\n' 'w1:p3' > "$WORK/state/tracked-panes"
env HERDR_BIN_PATH="$WORK/bin/herdr" HERDR_STUB_LOG="$LOG" \
  HERDR_ROVO_STATE_DIR="$WORK/state" ROVO_MISS_THRESHOLD=1 \
  bash "$REPO_ROOT/bin/scan-rovo-panes" > "$WORK/scan.log" 2>&1 || exit 1
assert_state idle "scanner-detected process exit should report idle"
run_hook on_complete
assert_state idle "a late completion must not resurrect the exited question"
