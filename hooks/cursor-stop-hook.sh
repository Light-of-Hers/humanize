#!/usr/bin/env bash
#
# Cursor stop hook adapter for Humanize RLCR.
#
# Cursor's native stop hook expects a JSON object containing
# `followup_message` to continue the agent. Humanize's RLCR stop logic
# lives in `hooks/loop-codex-stop-hook.sh` and emits
# `{ "decision": "block", "reason": "..." }`.
#
# This adapter:
# - Derives project root from Cursor hook input
# - Calls `loop-codex-stop-hook.sh` with a compatible payload
# - Maps `decision:block` -> `{ "followup_message": reason }`
#
set -euo pipefail

HUMANIZE_HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
HUMANIZE_ROOT="$(cd "$HUMANIZE_HOOK_DIR/.." && pwd)"

CURSOR_INPUT="$(cat)"

if ! command -v jq >/dev/null 2>&1; then
    echo '{}'
    exit 0
fi

candidate_root="$(printf '%s' "$CURSOR_INPUT" | jq -r '.cwd // empty' 2>/dev/null || echo "")"
if [[ -z "$candidate_root" ]]; then
    candidate_root="$(printf '%s' "$CURSOR_INPUT" | jq -r '.workspace_roots[0] // empty' 2>/dev/null || echo "")"
fi

if [[ -z "$candidate_root" ]]; then
    echo '{}'
    exit 0
fi

project_root="$candidate_root"
if command -v git >/dev/null 2>&1; then
    git_root="$(git -C "$candidate_root" rev-parse --show-toplevel 2>/dev/null || true)"
    if [[ -n "${git_root:-}" ]]; then
        project_root="$git_root"
    fi
fi

session_id="$(printf '%s' "$CURSOR_INPUT" | jq -r '.conversation_id // empty' 2>/dev/null || echo "")"
transcript_path="$(printf '%s' "$CURSOR_INPUT" | jq -r '.transcript_path // empty' 2>/dev/null || echo "")"

HUMANIZE_INPUT="$(jq -n \
    --arg cwd "$project_root" \
    --arg session_id "$session_id" \
    --arg transcript_path "$transcript_path" \
    '{
      hook_event_name: "Stop",
      stop_hook_active: false,
      cwd: $cwd
    }
    + (if ($session_id | length) > 0 then { session_id: $session_id } else {} end)
    + (if ($transcript_path | length) > 0 then { transcript_path: $transcript_path } else {} end)')"

set +e
humanize_out="$(printf '%s' "$HUMANIZE_INPUT" | CLAUDE_PROJECT_DIR="$project_root" bash "$HUMANIZE_ROOT/hooks/loop-codex-stop-hook.sh")"
humanize_exit="$?"
set -e

if [[ "$humanize_exit" -ne 0 ]]; then
    echo '{}'
    exit 0
fi

if [[ -z "${humanize_out:-}" ]]; then
    echo '{}'
    exit 0
fi

decision="$(printf '%s' "$humanize_out" | jq -r '.decision // empty' 2>/dev/null || echo "")"
if [[ "$decision" != "block" ]]; then
    echo '{}'
    exit 0
fi

reason="$(printf '%s' "$humanize_out" | jq -r '.reason // empty' 2>/dev/null || echo "")"
if [[ -z "$reason" ]]; then
    reason="$(printf '%s' "$humanize_out" | jq -r '.systemMessage // empty' 2>/dev/null || echo "")"
fi

if [[ -z "$reason" ]]; then
    echo '{}'
    exit 0
fi

jq -n --arg msg "$reason" '{ followup_message: $msg }'
