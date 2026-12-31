#!/usr/bin/env python3
"""手順書の表の Bash と file を書く道具の行から、 「この呼びには当たる行が無いので手順書の hook を起こさない」と言える shell の関数を作る
判定の部品 (= file にも状態にも触らない)。

呼ぶのは `hooks/skill_gate.py` (= 表が変わった後の最初の Bash か file の保存で写しを作り直す) と、 派生が自分の表に当てる試験 (= 表は派生ごとの物なので、 型はその試験を配らない)。
語は行の正規表現の構文を読んで、 当たる文が必ず含む固定の文字の並びを順に取り出す (= `\\btabs\\s+new\\b` は `tabs` の後ろの `new`)。
`code_place` の行は `mkdir` (= `skill_triggers.makes_code_place` は `mkdir` の無い命令を読まない)。 関数は命令より広く当てる
(= heredoc の中身や説明の行の語でも hook が起きる) が、 表の行が当たる命令を落とさない。
語を取り出せない行が 1 つでも在れば、 関数はどの命令も落とさない。 そういう行は試験が赤にする。
file を書く道具 (`skill_path_miss`) は、 payload の書く先の path だけを見る (= 本文の語では起こさない)。 `path` の行は同じく式の語で、
`code = true` の行は `skill_triggers.is_code` の線で、 中身を見ずに code でないと言い切れる拡張子だけを落とす。 path が読めない payload は落とさない。
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "hooks"))

from skill_triggers import CODE_SUFFIXES, DOCUMENT_SUFFIXES  # noqa: E402

try:
    from re import _parser as regex_parser  # Python 3.11 から
except ImportError:  # pragma: no cover
    import sre_parse as regex_parser

#: 文字の並びの切れ目 (= 間に何が挟まってもよい所)
GAP = "\0"
#: 並びの組み合わせがこの数を超える所は、 その部分の語を使わない (= 広く当てる向き)
ALTERNATIVES_LIMIT = 64
#: ASCII のうち、 JSON の payload にそのまま現れ、 shell の一重引用符に入れられる文字
SAFE_ASCII = frozenset(map(chr, range(0x20, 0x7F))) - {'"', "\\", "'"}
#: 命令の前に在る payload の欄 (= 作業の folder や会話の記録の path) の語で当たらないように、 道具の入力より後ろだけを見る
INPUT_KEY = '"tool_input"'
CODE_PLACE_WORDS = ("mkdir",)
#: 書く先の path を持つ道具
WRITE_TOOLS = ("Write", "Edit", "MultiEdit", "NotebookEdit")
#: 書く先の path が載る payload の欄 (= 先に在る物を読む)
PATH_KEYS = ('"file_path":"', '"notebook_path":"')
#: code の行で落としてよい拡張子。 `is_code` は拡張子の在る path を拡張子だけで決めるので、 code の側に無い物は中身を見ずに言い切れる
NOT_CODE_SUFFIXES = tuple(sorted(
    (DOCUMENT_SUFFIXES | {".jsonl", ".csv", ".tsv", ".yaml", ".yml", ".toml", ".log", ".html", ".css"}) - CODE_SUFFIXES))
#: 条件がこれを持つ行は、 file を書く道具の呼びには当たらない (= その呼びは命令も発話も持たない)
NEVER_ON_A_WRITE = ("command", "code_place", "prompt", "subagent")
REPEATS = ("MAX_REPEAT", "MIN_REPEAT", "POSSESSIVE_REPEAT")
ZERO_WIDTH = ("AT", "ASSERT", "ASSERT_NOT")


class UnfilterableRow(ValueError):
    """当たる命令が必ず含む語を取り出せない行。 文は行の skill の名前と条件。"""


def is_bash_when(when: dict) -> bool:
    """この条件が、 Bash の道具を呼ぶ前に当たりうるか。"""
    tools = when.get("tools")
    applies = tools is None or any("Bash".startswith(name[:-1]) if name.endswith("*") else name == "Bash" for name in tools)
    return when.get("event", "PreToolUse") == "PreToolUse" and applies


def is_write_when(when: dict) -> bool:
    """この条件が、 file を書く道具を呼ぶ前に当たりうるか。"""
    tools = when.get("tools")
    applies = tools is None or any(
        tool.startswith(name[:-1]) if name.endswith("*") else tool == name for name in tools for tool in WRITE_TOOLS)
    return (when.get("event", "PreToolUse") == "PreToolUse" and applies
            and not any(when.get(key) for key in NEVER_ON_A_WRITE))


def literal_runs(pattern: str) -> list[tuple[str, ...]]:
    """正規表現に当たる文が必ず含む固定の文字の並び。 要素 1 つが選択肢 1 つで、 中の並びは左から順に現れる。
    どれかの選択肢に並びが 1 つも無いか、 大文字小文字を区別しない式なら空。"""
    if re.compile(pattern).flags & re.IGNORECASE:
        return []
    found = [tuple(run for run in alternative.split(GAP) if run) for alternative in _alternatives(regex_parser.parse(pattern))]
    return list(dict.fromkeys(found)) if all(found) else []


def bash_patterns(table: list[dict]) -> list[tuple[str, ...]]:
    """表の Bash の行が当たる命令の語の並び全部 (= 重ねず、 表の順)。 語を取り出せない行が在れば `UnfilterableRow`。"""
    patterns: list[tuple[str, ...]] = []
    for row in table:
        for when in row.get("when", []):
            if not is_bash_when(when):
                continue
            if "command" in when:
                found = literal_runs(when["command"].replace("{root}", ".*"))
            else:
                found = [CODE_PLACE_WORDS] if when.get("code_place") else []
            if not found:
                raise UnfilterableRow(f"{row.get('name')}: {when}")
            patterns += [form for words in found for form in (words, tuple(map(_json_escaped, words)))]
    return list(dict.fromkeys(patterns))


def path_patterns(table: list[dict]) -> tuple[list[tuple[str, ...]], bool]:
    """表の file を書く道具の行が当たる path の語の並び全部と、 `code` の行が在るか。 語でも拡張子でも絞れない行が在れば `UnfilterableRow`。"""
    patterns: list[tuple[str, ...]] = []
    has_code_row = False
    for row in table:
        for when in row.get("when", []):
            if not is_write_when(when):
                continue
            if "path" in when:
                found = literal_runs(when["path"].replace("{root}", ".*"))
                if not found:
                    raise UnfilterableRow(f"{row.get('name')}: {when}")
                patterns += found
            elif when.get("code"):
                has_code_row = True
            else:
                raise UnfilterableRow(f"{row.get('name')}: {when}")
    return list(dict.fromkeys(patterns)), has_code_row


def shell_filter(table: list[dict]) -> str:
    """shell の関数 2 つを定義する本文。 `skill_words_miss <payload>` は、 表のどの語の並びも payload の道具の入力に無ければ 0 を返し、
    `skill_path_miss <payload>` は、 書く先の path に当たる行が無ければ 0 を返す。"""
    try:
        patterns = bash_patterns(table)
    except (UnfilterableRow, re.error):
        body = "    return 1\n"
    else:
        cases = "".join(f"        *{_quoted(INPUT_KEY)}*{'*'.join(map(_quoted, words))}*) return 1 ;;\n" for words in patterns)
        body = f"    case $1 in\n{cases}    esac\n    return 0\n"
    return ("# lib/trigger_words.py が手順書の表から作った写し。 手で直さない\n"
            f"skill_words_miss() {{\n{body}}}\nskill_path_miss() {{\n{_path_body(table)}}}\n")


def _path_body(table: list[dict]) -> str:
    try:
        patterns, has_code_row = path_patterns(table)
    except (UnfilterableRow, re.error):
        return "    return 1\n"
    keys = "".join(f"        *{_quoted(key)}*) skill_target=${{skill_target#*{_quoted(key)}}} ;;\n" for key in PATH_KEYS)
    lines = [
        f"    case $1 in\n        *{_quoted(INPUT_KEY + ':')}*) skill_target=${{1#*{_quoted(INPUT_KEY + ':')}}} ;;\n"
        "        *) return 1 ;;\n    esac\n",
        f"    case $skill_target in\n{keys}        *) return 1 ;;\n    esac\n",
        "    skill_target=${skill_target%%'\"'*}\n",
        # an escaped character leaves the path unread, so the hook starts
        "    case $skill_target in\n        ''|*'\\'*) return 1 ;;\n",
        "".join(f"        *{'*'.join(map(_quoted, words))}*) return 1 ;;\n" for words in patterns),
        "    esac\n",
    ]
    if has_code_row:
        suffixes = "|".join(f"*[!/]{_quoted(suffix)}" for suffix in NOT_CODE_SUFFIXES)
        lines.append(f"    case $skill_target in\n        {suffixes}) return 0 ;;\n    esac\n    return 1\n")
    else:
        lines.append("    return 0\n")
    return "".join(lines)


def _quoted(word: str) -> str:
    return f"'{word}'"


def _json_escaped(word: str) -> str:
    """ASCII の外の字を `\\uXXXX` で書いた形 (= JSON はどちらの形でも書けるので、 命令の語は両方を見る)。"""
    return json.dumps(word)[1:-1]


def _is_safe(character: str) -> bool:
    """語に使ってよい字か (= payload に決まった形で現れ、 shell の一重引用符に入れられる)。"""
    return character in SAFE_ASCII or (not character.isascii() and character.isprintable())


def _alternatives(nodes: object) -> list[str]:
    """構文の並び 1 つが当たる文の、 固定の文字と切れ目の列。 選択肢ごとに 1 つ。"""
    found = [""]
    for operation, argument in nodes:
        name = str(operation)
        if name == "LITERAL":
            part = [chr(argument) if _is_safe(chr(argument)) else GAP]
        elif name == "SUBPATTERN":
            part = [GAP] if argument[1] & re.IGNORECASE else _alternatives(argument[3])
        elif name == "ATOMIC_GROUP":
            part = _alternatives(argument)
        elif name == "BRANCH":
            part = [alternative for branch in argument[1] for alternative in _alternatives(branch)]
        elif name in REPEATS:
            least, most, repeated = argument
            part = _alternatives(repeated) if least else [GAP]
            if least and most != 1:
                part = [alternative + GAP for alternative in part]
        elif name in ZERO_WIDTH:
            continue
        else:
            part = [GAP]
        if len(found) * len(part) > ALTERNATIVES_LIMIT:
            part = [GAP]
        found = [head + tail for head in found for tail in part]
    return found
