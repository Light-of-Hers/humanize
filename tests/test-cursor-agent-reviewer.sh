#!/bin/bash
#
# Tests for RLCR reviewer replacement with Cursor Agent CLI (`agent`)
#
# Verifies:
# - rlcr_reviewer=cursor-agent does not require `codex` in PATH
# - stop hook invokes `agent` and parses JSON `.result`
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/test-helpers.sh"

STOP_HOOK="$PROJECT_ROOT/hooks/loop-codex-stop-hook.sh"

echo "=========================================="
echo "Cursor Agent Reviewer Tests"
echo "=========================================="
echo ""

if ! command -v jq >/dev/null 2>&1; then
    skip "cursor-agent reviewer tests require jq" "jq not found"
    print_test_summary "Cursor Agent Reviewer Test Summary"
    exit 0
fi
JQ_BIN="$(command -v jq)"
JQ_DIR="$(cd "$(dirname "$JQ_BIN")" && pwd)"

setup_test_dir
export XDG_CACHE_HOME="$TEST_DIR/.cache"
mkdir -p "$XDG_CACHE_HOME"

# Create a mock `agent` CLI
mkdir -p "$TEST_DIR/bin"
MOCK_AGENT_MARKER="$TEST_DIR/agent-called.marker"
export MOCK_AGENT_MARKER

cat > "$TEST_DIR/bin/agent" <<'EOF'
#!/bin/bash
set -euo pipefail

if [[ -n "${MOCK_AGENT_MARKER:-}" ]]; then
  printf 'called\n' >> "$MOCK_AGENT_MARKER"
fi

# Always return a successful JSON result with a COMPLETE marker.
printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"result":"Review ok.\n\nCOMPLETE"}'
exit 0
EOF
chmod +x "$TEST_DIR/bin/agent"

# Ensure `codex` is NOT available in PATH for this test
export PATH="$TEST_DIR/bin:$JQ_DIR:/usr/bin:/bin"

# Build a minimal active loop fixture
REPO_DIR="$TEST_DIR/project"
init_test_git_repo "$REPO_DIR"

printf 'plans/\n' > "$REPO_DIR/.gitignore"
git -C "$REPO_DIR" add .gitignore
git -C "$REPO_DIR" commit -q -m "Add test gitignore"

mkdir -p "$REPO_DIR/plans"
cat > "$REPO_DIR/plans/test-plan.md" <<'EOF'
# Test Plan

Validate cursor-agent reviewer mode.
EOF

# Enable cursor-agent reviewer via project config
mkdir -p "$REPO_DIR/.humanize"
printf '%s\n' '{"rlcr_reviewer":"cursor-agent","cursor_agent_mode":"ask","cursor_agent_model":""}' > "$REPO_DIR/.humanize/config.json"

branch=$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD)
base_commit=$(git -C "$REPO_DIR" rev-parse HEAD)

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
session_id:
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
Test cursor-agent reviewer.
### Acceptance Criteria
- AC-1: stop hook can run reviews without codex.
## MUTABLE SECTION
### Plan Version: 1 (Updated: Round 0)
#### Active Tasks
| Task | Target AC | Status | Notes |
|------|-----------|--------|-------|
| Verify reviewer | AC-1 | completed | - |
EOF

echo "Test 1: Stop hook uses agent when rlcr_reviewer=cursor-agent"
set +e
OUTPUT=$(
  cd "$REPO_DIR"
  CLAUDE_PROJECT_DIR="$REPO_DIR" \
  "$STOP_HOOK" <<< '{}' 2>&1
)
EXIT_CODE=$?
set -e

if [[ "$EXIT_CODE" -eq 0 ]] && [[ -f "$MOCK_AGENT_MARKER" ]]; then
  calls=$(wc -l < "$MOCK_AGENT_MARKER" | tr -d ' ')
  if [[ "$calls" -ge 1 ]]; then
    pass "stop hook invoked agent (calls=$calls)"
  else
    fail "stop hook invoked agent" "calls >= 1" "calls=$calls; output: $OUTPUT"
  fi
else
  fail "stop hook invoked agent" "exit 0 and marker present" "exit $EXIT_CODE; marker=$(test -f "$MOCK_AGENT_MARKER" && echo present || echo missing); output: $OUTPUT"
fi

if echo "$OUTPUT" | grep -q '"decision"[[:space:]]*:[[:space:]]*"block"'; then
  pass "stop hook returned decision:block (loop continues)"
else
  fail "stop hook returned decision:block (loop continues)" "output contains decision:block" "$OUTPUT"
fi

print_test_summary "Cursor Agent Reviewer Test Summary"
exit $?

