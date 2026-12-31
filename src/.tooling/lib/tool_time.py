#!/usr/bin/env python3
"""道具 1 回の所要から、 呼んだエージェントの文脈に返す行を作る判定の部品 (= file にも状態にも触らない)。

呼ぶのは `hooks/tool_time_line.py`。 行は `[time] <道具の名前> <秒>s` で、 `SLOW_FROM_MS` を超えた呼びと、 打ち切りで裏へ回された
命令には、 直すか渡すかを言う 1 行が続く。 試験と build の遅さは `hooks/test_time_gate.py` が持つので、 その 1 行を足さない。
1 秒に満たない呼び出しは行を出さない。 実測 (PostToolUse の `duration_ms`) で、 Read 4 ms・Write 3 ms・Edit 4 ms・
Glob 13 ms・Grep 15 ms・Skill 9 ms・Bash の ls 28 ms・git status 18 ms・python3 の起動 32 ms は全部 50 ms 未満で、
読む側が次の手を変えられる呼び出し (= 試験・build・待ち・網) は 1 秒を越える。 50 ms の行は文脈を埋めるだけで判断を変えない。
`templates/claude-parent.json` の行の shell は、 所要が 1000 ms 未満なら python を起こさないので、 `SHOW_FROM_MS` を下げる時は行も直す。
試験は tests/test-tool-time-line.sh。
"""

from __future__ import annotations

from test_time import is_heavy_run

SHOW_FROM_MS = 1000
#: Claude Code が前の命令を裏へ回すまでの時間 (`CLAUDE_CODE_AUTO_BACKGROUND_TIMEOUT_MS`) と同じ
SLOW_FROM_MS = 30_000
WHOLE_SECONDS_FROM_MS = 100_000
SLOW_NOTE = "30 秒を超えた。原因を当てて縮めるか、持ち主の Deck の行に渡す"
#: 打ち切りで裏へ回された結果が、 文だけの時の頭
MOVED_TO_BACKGROUND_TEXT = "Command did not complete within its"


def time_line(tool_name: str, duration_ms: object) -> str | None:
    """行 (= `[time] Bash 12.3s`)。 `SHOW_FROM_MS` に満たない・数でない・負の所要は None。"""
    if isinstance(duration_ms, bool) or not isinstance(duration_ms, (int, float)) or duration_ms < SHOW_FROM_MS:
        return None
    seconds = duration_ms / 1000
    shown = f"{round(seconds)}s" if duration_ms >= WHOLE_SECONDS_FROM_MS else f"{seconds:.1f}s"
    return f"[time] {tool_name or 'tool'} {shown}"


def was_moved_to_background(response: object) -> bool:
    """打ち切りの時間が来て裏へ回されたか。 結果の `timedOutAfterMs` か、 結果の文の頭で読む。 命令の出力 (stdout・stderr) は読まない:
    この文を含む file を表示しただけの命令を、 裏へ回されたと読まないため。"""
    if isinstance(response, dict):
        return response.get("timedOutAfterMs") is not None
    return isinstance(response, str) and response.lstrip().startswith(MOVED_TO_BACKGROUND_TEXT)


def slow_note(duration_ms: float, command: str, response: object) -> str | None:
    """遅い呼びに足す 1 行。 `SLOW_FROM_MS` に満たず裏へも回されていない呼びと、 試験か build の命令は None。"""
    if duration_ms < SLOW_FROM_MS and not was_moved_to_background(response):
        return None
    return None if command and is_heavy_run(command) else SLOW_NOTE
