#!/usr/bin/env python3
"""Finds the units of a plan that can be started and words the stop. Pure: no file, no state, no command.

Called by `hooks/ready_units_gate.py`. Tests: tests/test-ready-units-gate.sh

A unit can be started when its 状態 is `⬜` and its 待つ is `—` or names only units of the same table that are `✅`.
A unit that waits for a name its table does not have is not counted, and a table without the 状態 or the 待つ column
names nothing.
"""
from __future__ import annotations

import re
from dataclasses import dataclass

from unit_table import (BODY_HEADERS, DONE, NOT_STARTED, STATUS_HEADER, UNIT_HEADERS, WAIT_HEADER, WHAT_HEADERS,
                        UnitTable, cell_at, plain, split_entry, status_mark, unit_head, wait_entries)

LISTED_UNITS = 5
WHAT_CHARACTERS = 60  # the 中身 cell of a real plan runs to a paragraph; the reason names the unit, not its whole text
REPEAT_SECONDS = 30 * 60  # the same set of units is said once in this long in one conversation
# the line of the client's closing request, as it starts in the utterance
CLOSE_REQUEST = re.compile(r'^<session-rollover phase="close"', re.M)
REASON = (
    "閉じる前に、待ちの無い単位が {count} 個残っています: {units}。"
    "今始めるか、持ち主のタブへ頼むか、始めない理由を計画の `状態` に ⏸ (理由) で書く。始めた物は ▶ にする。"
    # what is written after the stop becomes the last output, which is all the operator is shown of the turn
    "操作者への返事を書いた turn なら、返事は最後にもう一度書く"
)


@dataclass(frozen=True)
class ReadyUnit:
    """A unit that can be started: the plan it is in, the line of its table, its name, what it does and its body."""

    plan: str
    table_line: int
    name: str
    what: str
    body: str

    def label(self) -> str:
        """`<name> <what it does> (<body>)`, without the parts the table does not say."""
        said = f"{self.name} {self.what}".strip()
        return f"{said} ({self.body})" if self.body else said


def ready_units(plan: str, table: UnitTable) -> list[ReadyUnit]:
    """The units of one table that can be started."""
    status = table.column(STATUS_HEADER)
    wait = table.column(WAIT_HEADER)
    if status is None or wait is None:
        return []
    unit = table.column(*UNIT_HEADERS)
    what = table.column(*WHAT_HEADERS)
    body = table.column(*BODY_HEADERS)
    rows = [cells for _, cells in table.unit_rows()]
    done = {unit_head(cell_at(cells, unit)) for cells in rows if status_mark(cell_at(cells, status)) == DONE}
    found = []
    for cells in rows:
        if status_mark(cell_at(cells, status)) != NOT_STARTED:
            continue
        if any(split_entry(entry)[0] not in done for entry in wait_entries(cell_at(cells, wait))):
            continue
        name = unit_head(cell_at(cells, unit))
        # a table without a column of what a unit does writes it after the name in the unit's own cell
        said = plain(cell_at(cells, what)) if what is not None else plain(cell_at(cells, unit))[len(name):].strip()
        if len(said) > WHAT_CHARACTERS:
            said = said[:WHAT_CHARACTERS] + "…"
        found.append(ReadyUnit(plan, table.header_line, name, said, plain(cell_at(cells, body))))
    return found


def set_key(units: list[ReadyUnit]) -> str:
    """What makes two stops the same: the plans, tables and names of the units, in any order."""
    return "\n".join(sorted(f"{unit.plan}:{unit.table_line}:{unit.name}" for unit in units))


def is_recently_said(marks: dict[str, float], key: str, now: float) -> bool:
    """Whether marks (set key -> time it was said) hold key within the repeat time."""
    return now - marks.get(key, 0) < REPEAT_SECONDS


def block_reason(units: list[ReadyUnit]) -> str:
    """The sentence of the stop: the first units by name and the count of the rest."""
    listed = "、".join(unit.label() for unit in units[:LISTED_UNITS])
    if len(units) > LISTED_UNITS:
        listed += f"、ほか {len(units) - LISTED_UNITS} 個"
    return REASON.format(count=len(units), units=listed)
