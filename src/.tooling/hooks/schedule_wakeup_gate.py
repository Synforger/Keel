#!/usr/bin/env python3
"""Deny a call that wakes the tab by itself in a conversation where the operator did not type `/loop` (UserPromptSubmit and
PreToolUse hook): ScheduleWakeup, and a Bash call that is a bare `sleep` ending in the background.

On UserPromptSubmit, a prompt in which the operator starts a `/loop` marks the session (`lib/loop_order.py` decides,
`lib/loop_order_store.py` keeps the mark). On PreToolUse of ScheduleWakeup, a call with `stop: true` passes and removes
the mark, a call in a marked session passes and refreshes it, and any other call is denied with a reason that says how
to wait instead. An unreadable payload passes silently (fail-open); a mark that cannot be read counts as absent.
Called from the agent's Claude Code settings (UserPromptSubmit, PreToolUse matching ScheduleWakeup, and PreToolUse of a Bash
call that holds `sleep`).
Test: .tooling/tests/test-schedule-wakeup-gate.sh
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from loop_order import SHELL_TOOL_NAME, TOOL_NAME, alarm_refusal, is_loop_order, is_stop, refusal  # noqa: E402
from loop_order_store import LoopOrderStore  # noqa: E402


def main() -> int:
    try:
        event = json.load(sys.stdin)
    except ValueError:
        return 0
    session = event.get("session_id") or ""
    store = LoopOrderStore()
    if event.get("hook_event_name") == "UserPromptSubmit":
        if session and is_loop_order(event.get("prompt") or ""):
            try:
                store.mark(session)
            except OSError:
                pass
        return 0
    judge = {TOOL_NAME: refusal, SHELL_TOOL_NAME: alarm_refusal}.get(event.get("tool_name") or "")
    if judge is None:
        return 0
    tool_input = event.get("tool_input")
    has_loop_order = bool(session) and store.has(session)
    reason = judge(tool_input, has_loop_order=has_loop_order)
    if reason:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse", "permissionDecision": "deny",
            "permissionDecisionReason": reason}}, ensure_ascii=False))
        return 0
    if event["tool_name"] == SHELL_TOOL_NAME:
        return 0
    try:
        if is_stop(tool_input):
            store.clear(session)
        elif session:
            store.mark(session)
    except OSError:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
