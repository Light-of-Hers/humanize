#!/usr/bin/env bash
#
# Tests for Cursor's stop hook adapter.
#
# Verifies:
# - Cursor conversation_id is passed through to Humanize session filtering
# - decision:block is mapped to followup_message
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/test-helpers.sh"

CURSOR_STOP_HOOK="$PROJECT_ROOT/hooks/cursor-stop-hook.sh"

echo "========================================"
echo "Cursor Stop Hook Tests"
echo "========================================"
echo ""

if ! command -v jq >/dev/null 2>&1; then
    skip "cursor stop hook tests require jq" "jq not found"
    print_test_summary "Cursor Stop Hook Test Summary"
    exit 0
fi
JQ_BIN="$(command -v jq)"
JQ_DIR="$(cd "$(dirname "$JQ_BIN")" && pwd)"

setup_test_dir
export XDG_CACHE_HOME="$TEST_DIR/.cache"
mkdir -p "$XDG_CACHE_HOME"

mkdir -p "$TEST_DIR/bin"
MOCK_AGENT_MARKER="$TEST_DIR/agent-called.marker"
export MOCK_AGENT_MARKER

cat > "$TEST_DIR/bin/agent" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [[ -n "${MOCK_AGENT_MARKER:-}" ]]; then
    printf 'called\n' >> "$MOCK_AGENT_MARKER"
fi

printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"result":"Review ok.\n\nCOMPLETE"}'
exit 0
EOF
chmod +x "$TEST_DIR/bin/agent"

export PATH="$TEST_DIR/bin:$JQ_DIR:/usr/bin:/bin"

REPO_DIR="$TEST_DIR/project"
init_test_git_repo "$REPO_DIR"

printf 'plans/\n' > "$REPO_DIR/.gitignore"
git -C "$REPO_DIR" add .gitignore
git -C "$REPO_DIR" commit -q -m "Add test gitignore"

mkdir -p "$REPO_DIR/plans"
cat > "$REPO_DIR/plans/test-plan.md" <<'EOF'
# Test Plan

Validate Cursor stop hook adapter.
EOF

mkdir -p "$REPO_DIR/.humanize"
printf '%s\n' '{"rlcr_reviewer":"cursor-agent","cursor_agent_mode":"ask","cursor_agent_model":""}' > "$REPO_DIR/.humanize/config.json"

branch="$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD)"
base_commit="$(git -C "$REPO_DIR" rev-parse HEAD)"
conversation_id="cursor-session-1"

LOOP_DIR="$REPO_DIR/.humanize/rlcr/2026-03-01_00-00-00"
mkdir -p "$LOOP_DIR"
cp "$REPO_DIR/plans/test-plan.md" "$LOOP_DIR/plan.md"

cat > "$LOOP_DIR/state.md" <<EOF
---
current_round: 0
max_iterations: 42
codex_model: gpt-5.4
codex_effort: high
codex_timeout: 60
push_every_round: false
full_review_round: 5
plan_file: "plans/test-plan.md"
plan_tracked: false
start_branch: $branch
base_branch: $branch
base_commit: $base_commit
review_started: false
ask_codex_question: false
agent_teams: false
privacy_mode: true
session_id: $conversation_id
---
EOF

cat > "$LOOP_DIR/round-0-summary.md" <<'EOF'
# Summary

Implemented minimal changes for testing.
EOF

cat > "$LOOP_DIR/goal-tracker.md" <<'EOF'
# Goal Tracker
## IMMUTABLE SECTION
### Ultimate Goal
Test cursor stop hook adapter.
### Acceptance Criteria
- AC-1: adapter forwards stop-hook blocks.
## MUTABLE SECTION
### Plan Version: 1 (Updated: Round 0)
#### Active Tasks
| Task | Target AC | Status | Notes |
|------|-----------|--------|-------|
| Verify adapter | AC-1 | completed | - |
EOF

CURSOR_INPUT="$(jq -n \
  --arg cwd "$REPO_DIR" \
  --arg conversation_id "$conversation_id" \
  --arg transcript_path "$REPO_DIR/.cursor-transcript.jsonl" \
  '{
    cwd: $cwd,
    conversation_id: $conversation_id,
    transcript_path: $transcript_path,
    workspace_roots: [$cwd]
  }')"

echo "Test 1: Cursor stop hook maps block to followup_message"
set +e
STDOUT_FILE="$TEST_DIR/cursor-stop-hook.stdout"
STDERR_FILE="$TEST_DIR/cursor-stop-hook.stderr"
printf '%s' "$CURSOR_INPUT" | "$CURSOR_STOP_HOOK" >"$STDOUT_FILE" 2>"$STDERR_FILE"
EXIT_CODE=$?
set -e
OUTPUT="$(cat "$STDOUT_FILE" 2>/dev/null || true)"
STDERR_OUTPUT="$(cat "$STDERR_FILE" 2>/dev/null || true)"

if [[ "$EXIT_CODE" -eq 0 ]] && [[ -f "$MOCK_AGENT_MARKER" ]]; then
    calls="$(wc -l < "$MOCK_AGENT_MARKER" | tr -d ' ')"
    if [[ "$calls" -ge 1 ]]; then
        pass "cursor stop hook invoked agent (calls=$calls)"
    else
        fail "cursor stop hook invoked agent" "calls >= 1" "calls=$calls; stdout: $OUTPUT; stderr: $STDERR_OUTPUT"
    fi
else
    fail "cursor stop hook invoked agent" "exit 0 and marker present" "exit $EXIT_CODE; marker=$(test -f "$MOCK_AGENT_MARKER" && echo present || echo missing); stdout: $OUTPUT; stderr: $STDERR_OUTPUT"
fi

if echo "$OUTPUT" | jq -e '.followup_message | length > 0' >/dev/null 2>&1; then
    pass "cursor stop hook returned followup_message"
else
    fail "cursor stop hook returned followup_message" "JSON with non-empty followup_message" "stdout: $OUTPUT; stderr: $STDERR_OUTPUT"
fi

print_test_summary "Cursor Stop Hook Test Summary"
exit $?
