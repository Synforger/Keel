#!/usr/bin/env python3
"""Decide whether the operator ordered a `/loop` and whether a call that wakes the tab by itself may pass. Touches no file
and no state.

Called by `hooks/schedule_wakeup_gate.py`. ScheduleWakeup paces a `/loop` the operator started; an agent that calls it
on its own to wait for something keeps waking up every hour and rebuilding the wait, because the harness already wakes
it when its background work ends. So a call passes only in a conversation where the operator typed `/loop`, and a call
with `stop: true` always passes, since ending a loop is never the harm.
A Bash call that starts with a bare `sleep` is the same alarm by another door: when it ends, the harness opens a turn, and
the operator sees the tab start on its own while they talk. It is refused when it runs in the background, or sleeps so
long that Claude Code moves it there. A loop that waits for a condition (`until <check>; do sleep 5; done`) passes.
A `/loop` counts when the operator's own text starts with it (`answer_only.operator_text`: not a message relayed from
another tab, not the client's envelope, not pasted content), or when the prompt is the harness's record of the typed
command (`<command-name>/loop</command-name>`).
Test: tests/test-schedule-wakeup-gate.sh
"""

from __future__ import annotations

import re

from answer_only import operator_text
from shell_segments import segments, without_text

TOOL_NAME = "ScheduleWakeup"
SHELL_TOOL_NAME = "Bash"
#: Claude Code moves a foreground command to the background after this long (`CLAUDE_CODE_AUTO_BACKGROUND_TIMEOUT_MS`)
MOVED_TO_BACKGROUND_S = 30.0
SLEEP_UNITS_S = {"s": 1, "m": 60, "h": 3600, "d": 86400}
LOOP_TYPED = re.compile(r"/loop(?:\s|$)")
LOOP_COMMAND_RECORD = re.compile(r"\s*<command-name>/?loop</command-name>")
REASON = ("schedule-wakeup-gate: ScheduleWakeup is only for a /loop the operator typed in this conversation. To wait "
          "for background work, end the turn: the harness wakes you when it finishes. To wait for something outside "
          "(CI, a deploy), say what you wait for and let the operator start a /loop.")

SLEEP_REASON = ("schedule-wakeup-gate: a bare `sleep` in the background is an alarm that starts this tab again on its own, "
                "also while the operator is talking. End the turn: a child tab, a background command and another tab's "
                "message each wake you by themselves. To wait for a state, loop on its check "
                "(`until <check>; do sleep 5; done`).")


def is_loop_order(prompt: str) -> bool:
    """Whether this prompt is the operator starting a `/loop`."""
    return bool(LOOP_TYPED.match(operator_text(prompt)) or LOOP_COMMAND_RECORD.match(prompt))


def is_stop(tool_input: object) -> bool:
    """Whether the ScheduleWakeup call ends the loop."""
    return isinstance(tool_input, dict) and tool_input.get("stop") is True


def is_alarm(tool_input: object) -> bool:
    """Whether a Bash call starts with a `sleep` that ends in the background, where its end opens a turn."""
    if not isinstance(tool_input, dict):
        return False
    steps = segments(without_text(str(tool_input.get("command") or "")))
    if not steps or steps[0][:1] != ["sleep"]:
        return False
    return tool_input.get("run_in_background") is True or _sleep_s(steps[0][1:]) >= MOVED_TO_BACKGROUND_S


def alarm_refusal(tool_input: object, *, has_loop_order: bool) -> str:
    """The reason to deny a Bash call that only sets an alarm, or an empty string when it may pass."""
    return SLEEP_REASON if is_alarm(tool_input) and not has_loop_order else ""


def _sleep_s(words: list[str]) -> float:
    """The seconds a `sleep` with these arguments takes. An argument that is not a number (a variable) counts as 0."""
    total = 0.0
    for word in words:
        number, unit = (word[:-1], word[-1]) if word[-1:] in SLEEP_UNITS_S else (word, "s")
        try:
            total += float(number) * SLEEP_UNITS_S[unit]
        except ValueError:
            continue
    return total


def refusal(tool_input: object, *, has_loop_order: bool) -> str:
    """The reason to deny a ScheduleWakeup call, or an empty string when it may pass."""
    if is_stop(tool_input) or has_loop_order:
        return ""
    return REASON
