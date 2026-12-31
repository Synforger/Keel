#!/usr/bin/env python3
"""Tells a turn that ends with a question to an operator who is not there, from the rows of its conversation record.
Pure: no file, no state, no command.

Called by `hooks/close_announce_gate.py`, the agent's Stop hook. A turn opened by another tab's message or by a notice
is one the operator is not watching: a question left at its end is seen by nobody unless a row of Deck that waits on them
holds that same question.
Tests: tests/test-close-announce-gate.sh
"""
from __future__ import annotations

import re
import unicodedata
from datetime import datetime

from operator_words import utterance_text

# what the operator types that is not prose: a slash command and a shell line of the prompt
TYPED_HEADS = ("<command-", "<bash-input>")

FENCE = re.compile(r"```.*?```", re.S)
INLINE_CODE = re.compile(r"`[^`\n]*`")
QUOTE = re.compile(r"「[^」]*」|『[^』]*』")
# the choices listed under a question do not end the question
LIST_LINE = re.compile(r"^([-*・|>]|\d+[.)]|[A-Za-zＡ-Ｚ]\s*案?[.):：])")
TRAILING_ASIDE = re.compile(r"\s*[（(][^（()）]*[)）]\s*$")
QUESTION_END = re.compile(
    r"([?？]"
    r"|(です|ます|でしょう|ません|ました|でした|ましょう|よい|いい)(か|かね)[。.]?"
    r"|どうする[。.]?"
    r"|(選んで|決めて|教えて|答えて|判断して|返事を)(ください|もらえますか)[。.!！]?)$"
)

#: the row states that wait on the operator besides `waiting_on` and `assignee`: a row put forward as a proposal
PROPOSED = "provisional"
OPERATOR = "operator"
#: the shortest words of a row that, found in the answer, say it is the same question (shorter ones turn up by chance)
SAME_WORDS_CHARS = 8
BETWEEN_WORDS = re.compile(r"[\s\W_]+")


def ends_with_question(text: str) -> bool:
    """Whether the last sentence of an answer asks its reader to answer or to choose."""
    text = QUOTE.sub("", INLINE_CODE.sub("", FENCE.sub("", text)))
    lines = [line.strip() for line in text.split("\n") if line.strip()]
    while lines and LIST_LINE.match(lines[-1].lstrip("*_ ")):
        lines.pop()
    if not lines:
        return False
    last = TRAILING_ASIDE.sub("", lines[-1].rstrip("*_ ")).rstrip("*_ ")
    return bool(QUESTION_END.search(last))


def _typed_by_operator(row: dict, client_openings: tuple[str, ...]) -> bool:
    if utterance_text(row, client_openings) is not None:
        return True
    if row.get("type") != "user" or row.get("isMeta"):
        return False
    content = (row.get("message") or {}).get("content")
    return isinstance(content, str) and content.lstrip().startswith(TYPED_HEADS)


def operator_took_part(rows: list[dict], client_openings: tuple[str, ...]) -> bool:
    """Whether the operator opened the turn or typed into it while it ran."""
    return any(_typed_by_operator(row, client_openings) for row in rows)


def waiting_rows(items: list[dict], tab: str, machine: str) -> list[dict]:
    """The open rows of Deck that this tab put in front of the operator: its question (`waiting_on`), a thing for their
    hands (`assignee`) or a proposal. A book kept by another machine names this tab `<machine>:<tab>`."""
    own_names = (tab, f"{machine}:{tab}")
    return [
        item for item in items
        if item.get("counterpart_tab") in own_names
        and (OPERATOR in (item.get("waiting_on"), item.get("assignee")) or item.get("state") == PROPOSED)
    ]


def _moment(stamp: object) -> datetime | None:
    try:
        return datetime.fromisoformat(str(stamp).replace("Z", "+00:00")).replace(microsecond=0)
    except ValueError:
        return None


def _put_since(row: dict, since: datetime | None) -> bool:
    """Whether the row got its present state (a question, a thing to do, a proposal) at or after `since`."""
    if since is None:
        return False
    stamps = (_moment(row.get(key)) for key in ("state_at", "created_at"))
    return any(stamp is not None and stamp >= since for stamp in stamps)


def _closing_paragraph(text: str) -> str:
    """The last paragraph that is not only a list of choices, with the choices below it."""
    paragraphs = [part for part in re.split(r"\n\s*\n", text.strip()) if part.strip()]
    for n in range(len(paragraphs) - 1, -1, -1):
        lines = [line.strip().lstrip("*_ ") for line in paragraphs[n].split("\n") if line.strip()]
        if not all(LIST_LINE.match(line) for line in lines):
            return "\n\n".join(paragraphs[n:])
    return text


def _words(text: object) -> str:
    return BETWEEN_WORDS.sub("", unicodedata.normalize("NFKC", str(text or ""))).casefold()


def _named_in(row: dict, closing: str) -> bool:
    """Whether the closing paragraph names the row: by its number, or by the words of its question (a row for the
    operator's hands has no question, so by its title)."""
    # a kanji before 行 makes it another word (実行, 改行), and \b does not part a book's name from Japanese before it
    number = rf"(?:(?<![A-Za-z]){re.escape(str(row.get('book') or ''))}#|(?<![一-龠])行\s*#?){row.get('id')}(?![0-9])"
    if re.search(number, unicodedata.normalize("NFKC", closing)):
        return True
    asked = _words(row.get("wait_condition") if row.get("waiting_on") == OPERATOR else row.get("title"))
    return len(asked) >= SAME_WORDS_CHARS and asked in _words(closing)


def holds_same_question(rows: list[dict], answer: str, turn_start: object) -> bool:
    """Whether one of the waiting rows holds the question this answer ends with. Two things say so: the row was put
    during this turn, or the closing paragraph names it. Anything else counts as another matter: telling the tab once
    costs one more answer, while a question kept quiet is seen by nobody."""
    since = _moment(turn_start)
    closing = _closing_paragraph(answer)
    return any(_put_since(row, since) or _named_in(row, closing) for row in rows)
