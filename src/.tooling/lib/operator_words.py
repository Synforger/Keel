#!/usr/bin/env python3
"""会話の記録の行から、 操作者が打った発話と、 その直前に作られた物の path を取り出す判定の部品 (= file にも状態にも触らない)。

呼ぶのは `session-end/extract-operator-words.py`。 番号つきの一覧 (`numbered_lines`) は、 journal の `## 言われた事` の番号の元になる。 操作者の発話とは次の 3 つで、 連絡・封筒・通知・道具の返りは含めない。
- `type: user` の行の文字の本文 (= 道具の返りを持つ行・harness が足した行・会話の要約の行を除く)
- `type: attachment` で `attachment.type == queued_command` かつ `commandMode == prompt` の行の `prompt`
  (= 作業中に打って、 後から取り込まれた発話)
- client の知らせのうち、 1 行目のすぐ次が `<ticket-answer>` の物の `<operator-said>` の中身
  (= 閉じた票の記録の、 操作者が client の票の画面で打った答え。 別のタブの連絡は 2 行目が `<agent-message>` なので、 この形にならない)
- client の知らせのうち、 1 行目のすぐ次が `<deck-notice kind="answered" book=".." item="..">` の物が指す Deck の行の答え
  (= 操作者が client の Deck の画面で打った答え。 知らせは答えの本文を運ばないので、 呼ぶ側が渡す `deck_answer` が帳面と行の番号から
  答えを読む。 読めなければその知らせは拾わない)
- client の連絡のうち、 返事の宛先が `operator` の物の頭の `<operator-said>` の中身
  (= 操作者が client の Deck の行の画面から書いて送った言葉。 別のタブが運んだ操作者の言葉は、 宛先がそのタブなのでこの形にならない)

hook が受ける発話の文 (= 記録の行でなく文字) の形の読みもここに置く: `prompt_words` (操作者が打った言葉) と
`is_close_request` (client の締めの頼み)。 番人の表を呼ばずに形で読む。 操作者の全部の発話の前に走るため。

作った物の path とは、 直前の操作者の発話からこの発話までの間のアシスタントの文と道具の入力に出た、
html・スライドの file (pptx)・pdf・png・svg の path。 URL は含めない。

資料の道具が PowerPoint の直しを取り込んだ記録 (資料の folder の `.pptx-agent-maker/reviews.jsonl`、1 行 1 頁) も、
同じ形の行に直す (`review_entries`)。 操作者が手で直した所は、直す前と後の組が機械で取れる一番強い好みのため。
"""

from __future__ import annotations

import json
import re
from collections.abc import Callable, Iterable, Iterator, Sequence
from datetime import datetime
from pathlib import Path

# client が貼る包みの印。 包みの中が連絡や封筒の時は、 包みを外してから判定する
PASTED_TAG = re.compile(r"</?pasted_content[^>\n]*>\n?")
# 操作者が打った物ではない発話の頭のうち、 Claude Code が書く物 (= 割り込みの印・要約)。 client が打つ物
# (= 別のタブの連絡・client の知らせ・入れ替え・立てたタブの封筒) の 1 行目は番人が真値で、 呼ぶ側が `client_openings` で渡す
NOT_OPERATOR_PREFIXES = (
    "[Request interrupted",
    "Caveat:",
    "This session is being continued",
)
# 作った物の拡張子。 URL の中の物と、 path の形でない語は拾わない
ARTIFACT = re.compile(r"[^\s\"'`<>()\[\]{}\\,;|=]+\.(?:html?|pptx|pdf|png|svg)(?![\w/.-])", re.IGNORECASE)
# 命令の中の変数とワイルドカードは、 どの物かを指さない
SHELL_PATTERN = re.compile(r"[*$?]")
MAX_ARTIFACTS = 12
# client の知らせの 2 行目から始まる、 票への操作者の答えの封筒。 中の <operator-said> だけが操作者の言葉
TICKET_ANSWER = re.compile(r"\A<ticket-answer\b[^>\n]*>\n<operator-said>\n(.*?)\n</operator-said>\n", re.DOTALL)
# client の知らせの 2 行目から始まる、 Deck の行に操作者の答えが入った知らせ。 本文は無く、 帳面と行の番号だけを運ぶ
DECK_ANSWERED = re.compile(r'\A<deck-notice kind="answered" book="(?P<book>[^"\n]+)" item="(?P<item>\d+)">')
# client の Deck の行の画面から操作者が書いて送った言葉の封筒。 返事の宛先の欄は client が書き、 連絡の本文からは書けない
SHEET_WORDS = re.compile(
    r'\A<agent-message\b[^>\n]*\bsession="operator"[^>\n]*>\n<operator-said>\n(.*?)\n</operator-said>', re.DOTALL)
# client が打つ発話の 1 行目の終わり
CLIENT_OPENING_END = "(the operator did not type this):"
# 封筒の block の頭の tag。 `<name …/>` はその 1 つで閉じる
BLOCK_HEAD = re.compile(r"\s*<(?P<tag>[a-z][a-z0-9-]*)\b[^>\n]*?(?P<closed>/?)>")
CLOSE_BLOCK = re.compile(r'\A<session-rollover\b[^>\n]*\bphase="close"')
# client が、 Deck の行の画面で書かれた言葉に付ける 1 行 (= 番人の `order.py` の ROW_SCREEN_LINE と client の `typed_words.py` と同じ形)
ROW_SCREEN_LINE = re.compile(r"^[ \t]*\[Deck の行の画面から [^\n]+#[0-9]+\][ \t]*$\n?", re.MULTILINE)
PASTED_BLOCK = re.compile(r"<pasted_content[^>\n]*>.*?</pasted_content[^>\n]*>", re.DOTALL)
# 取り込みの 1 頁で、本文に並べる文言の直しの数の上限 (= 残りは前後の版を開けば読める)
MAX_REVIEW_WORDS = 10
# 番号つきの一覧に出す本文の頭の字数
HEAD_LENGTH = 60


def _joined_text(content: object) -> str | None:
    """本文の文字。 道具の返りを持つ行は None。"""
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return None
    if any(isinstance(block, dict) and block.get("type") == "tool_result" for block in content):
        return None
    return "\n".join(block.get("text", "") for block in content if isinstance(block, dict) and block.get("type") == "text")


def _raw_text(row: dict) -> str | None:
    """発話になりうる行 (= user の行と、 作業中に打って後から取り込まれた行) の貼り付けの包みを外した文字。 他の行は None。"""
    kind = row.get("type")
    if kind == "user":
        if row.get("isMeta") or row.get("isCompactSummary") or row.get("isSidechain"):
            return None
        raw = _joined_text((row.get("message") or {}).get("content"))
    elif kind == "attachment":
        attachment = row.get("attachment")
        if not isinstance(attachment, dict) or attachment.get("type") != "queued_command" \
                or attachment.get("commandMode") != "prompt":
            return None
        raw = _joined_text(attachment.get("prompt"))
    else:
        return None
    return None if raw is None else PASTED_TAG.sub("", raw).strip()


def deck_answer_ref(row: dict, client_openings: tuple[str, ...] = ()) -> tuple[str, str] | None:
    """行が「Deck の行に操作者の答えが入った」知らせなら (帳面, 行の番号)、 そうでなければ None。"""
    text = _raw_text(row)
    if text is None or not text.startswith(tuple(client_openings)) or "\n" not in text:
        return None
    found = DECK_ANSWERED.match(text.split("\n", 1)[1])
    return (found.group("book"), found.group("item")) if found else None


def utterance_text(row: dict, client_openings: tuple[str, ...] = ()) -> str | None:
    """行が操作者の発話ならその文字、 そうでなければ None。 `client_openings` は client が打つ発話の 1 行目。"""
    text = _raw_text(row)
    if text is None:
        return None
    if text.startswith(tuple(client_openings)) and "\n" in text:
        body = text.split("\n", 1)[1]
        answer = TICKET_ANSWER.match(body) or SHEET_WORDS.match(body)
        if answer is None:
            return None
        return answer.group(1).strip() or None
    if not text or text.startswith("<") or text.startswith(NOT_OPERATOR_PREFIXES + tuple(client_openings)):
        return None
    return text


def _client_blocks(text: str) -> tuple[list[str], str]:
    """頭に並ぶ client の封筒の block と、 その後ろの文。 形の読めない封筒から後ろは読まない。"""
    blocks: list[str] = []
    while True:
        opening, _, body = text.partition("\n")
        if not opening.endswith(CLIENT_OPENING_END):
            return blocks, text
        head = BLOCK_HEAD.match(body)
        if head is None:
            return blocks, ""
        end = head.end()
        if not head["closed"]:
            closing = f"</{head['tag']}>"
            position = body.find(closing, end)
            if position < 0:
                return blocks, ""
            end = position + len(closing)
        blocks.append(body[:end].lstrip())
        text = body[end:].strip()


def _starts_like_envelope(text: str) -> bool:
    """文の頭か 2 行目が tag で始まるか (= client と Claude Code の封筒と知らせの形)。"""
    lines = text.split("\n", 2)
    return text.startswith("<") or (len(lines) > 1 and lines[1].startswith("<"))


def prompt_words(prompt: str) -> str | None:
    """hook が受ける発話の文のうち、 操作者が打った言葉。 封筒や知らせだけなら None、 貼り付けだけの発話なら空。

    封筒の後ろに続く文は、 操作者が打った言葉に数える (= 止めた turn の入力に、 積まれた封筒と打った言葉が 1 つに入る)。
    Deck の行の画面で書かれた言葉は、 長いと Claude Code が貼り付けとして包むので、 行を名指す 1 行が在れば包みの中も数える。"""
    text = PASTED_TAG.sub("", prompt).strip()
    if text.partition("\n")[0].endswith(CLIENT_OPENING_END):
        blocks, rest = _client_blocks(text)
        said = [found.group(1).strip() for block in blocks if (found := SHEET_WORDS.match(block))]
        if rest and not _starts_like_envelope(rest):
            said.append(rest)
        return "\n".join(said) if said else None
    if ROW_SCREEN_LINE.search(text):
        return ROW_SCREEN_LINE.sub("", text).strip()
    typed = PASTED_BLOCK.sub("", prompt).strip()
    if not text or _starts_like_envelope(typed or text):
        return None
    return typed


def is_close_request(prompt: str) -> bool:
    """発話の頭の封筒に client の締めの頼みが在るか (= 別のタブの連絡の中の引用は数えない)。"""
    blocks, _ = _client_blocks(PASTED_TAG.sub("", prompt).strip())
    return any(CLOSE_BLOCK.match(block) for block in blocks)


def _strings(value: object) -> Iterator[str]:
    """入れ子の値に出る文字を全部、 出た順に。"""
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for item in value.values():
            yield from _strings(item)
    elif isinstance(value, list):
        for item in value:
            yield from _strings(item)


def artifact_paths(row: dict) -> list[str]:
    """アシスタントの行の文と道具の入力に出た、 作った物の path (= 出た順、 重ねない)。 他の行は空。"""
    if row.get("type") != "assistant":
        return []
    found: list[str] = []
    for block in (row.get("message") or {}).get("content") or []:
        if not isinstance(block, dict):
            continue
        if block.get("type") == "text":
            texts: Iterable[str] = [block.get("text", "")]
        elif block.get("type") == "tool_use":
            texts = _strings(block.get("input"))
        else:
            continue
        for text in texts:
            for path in ARTIFACT.findall(text):
                if "/" in path and "://" not in path and not SHELL_PATTERN.search(path) and path not in found:
                    found.append(path)
    return found


def operator_words(rows: Iterable[dict], session: str, tier: str,
                   client_openings: tuple[str, ...] = (),
                   resolve: Callable[[str, str | None], str | None] | None = None,
                   deck_answer: Callable[[str, str], str | None] | None = None) -> Iterator[dict]:
    """1 session の行から、 操作者の発話ごとに `{ts, session, tier, text, artifacts}` を出す。

    `artifacts` は直前の操作者の発話からこの発話までに出た作った物の path で、 最後の `MAX_ARTIFACTS` 件。
    `resolve` は path とその行の作業 folder から、 指す file の絶対の path を返す (= 解けなければ None で、 その path は落とす)。
    渡さなければ、 書かれたままの path を出す。 `deck_answer` は帳面と行の番号から Deck の行の答えを返し (= 無ければ None)、
    渡された時だけ、 「答えが入った」知らせを知らせの時刻の操作者の発話として拾う。"""
    since_last: list[str] = []
    for row in rows:
        text = utterance_text(row, client_openings)
        if text is None and deck_answer is not None and (reference := deck_answer_ref(row, client_openings)) is not None:
            text = (deck_answer(*reference) or "").strip() or None
        if text is None:
            found = artifact_paths(row)
            if resolve is not None:
                cwd = row.get("cwd") if isinstance(row.get("cwd"), str) else None
                found = [resolved for resolved in (resolve(path, cwd) for path in found) if resolved is not None]
            for path in found:
                if path in since_last:
                    since_last.remove(path)
                since_last.append(path)
            continue
        timestamp = row.get("timestamp")
        if timestamp:
            yield {"ts": timestamp, "session": session, "tier": tier, "text": text,
                   "artifacts": since_last[-MAX_ARTIFACTS:]}
        since_last = []


def deck_folders(entries: Iterable[dict], root: Path, home: Path) -> list[Path]:
    """発話の行に添えた path のうち、スライドの file の folder (= 資料の folder)。`~` は home、相対は root から読む。"""
    folders: list[Path] = []
    for entry in entries:
        for path in entry.get("artifacts", []):
            if not path.lower().endswith(".pptx"):
                continue
            file = Path(path.replace("~", str(home), 1)) if path.startswith("~") else Path(path)
            folder = (file if file.is_absolute() else root / file).parent
            if folder not in folders:
                folders.append(folder)
    return folders


def review_entries(review_rows: Iterable[dict], session: str, tier: str, since: datetime) -> Iterator[dict]:
    """資料の道具の取り込みの記録の行のうち、`since` より後の物を、発話と同じ形の行にする。

    本文は「PowerPoint で直した (<取り込み方>) <資料> の <刷られた番号> 頁: 「前」→「後」…」、
    `artifacts` は直す前と後の版。同じ session の発話と重ならないよう、ts に頁の番号を足す。"""
    for row in review_rows:
        at = row.get("at")
        try:
            when = datetime.fromisoformat(at) if isinstance(at, str) else None
        except ValueError:
            continue
        if when is None or when <= since:
            continue
        page = row.get("printed") or row.get("page") or row.get("built_printed") or row.get("built_page")
        changes = " / ".join(f"「{before}」→「{after}」" for before, after in row.get("words", [])[:MAX_REVIEW_WORDS])
        text = f"PowerPoint で直した ({row.get('how', '?')}) {row.get('deck', '?')} の {page} 頁" + (f": {changes}" if changes else "")
        artifacts = [path for path in (row.get("before"), row.get("after")) if isinstance(path, str)]
        yield {"ts": f"{at}#p{page}", "session": session, "tier": tier, "text": text, "artifacts": artifacts, "source": "review"}


def first_time(rows: Iterable[dict]) -> datetime | None:
    """会話の記録の最初の時刻 (= この session が始まった時)。"""
    for row in rows:
        timestamp = row.get("timestamp")
        if isinstance(timestamp, str):
            try:
                return datetime.fromisoformat(timestamp)
            except ValueError:
                continue
    return None


def working_folders(rows: Iterable[dict]) -> set[str]:
    """行が持つ作業 folder (`cwd`) の全部。"""
    return {row["cwd"] for row in rows if isinstance(row.get("cwd"), str)}


def numbered_lines(rows: Sequence[dict]) -> list[str]:
    """発話の全部を `<n> <ts> <本文の頭 60 字>` の行にする。番号は 1 から、行の順。"""
    return [
        f"{number} {row.get('ts', '')} {' '.join(str(row.get('text', '')).split())[:HEAD_LENGTH]}"
        for number, row in enumerate(rows, start=1)
    ]


def parse_rows(lines: Iterable[str]) -> Iterator[dict]:
    """会話の記録の行 (= 1 行 1 JSON) を読む。 読めない行は飛ばす。"""
    for line in lines:
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if isinstance(row, dict):
            yield row
