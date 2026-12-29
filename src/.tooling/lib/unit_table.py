#!/usr/bin/env python3
"""The one reader of the tables of work units in a plan. Pure: no file, no state, no command.

Called by `docs-check/check-unit-body.py`, which checks the columns, and by `lib/ready_units.py`, which finds the units
that can be started. Tests: tests/test-docs-check.sh and tests/test-ready-units-gate.sh

A table is a table of units when a cell of its header row is `単位` or `作業単位`. A header cell is compared without `*`
and backquotes and without a trailing `(…)`. Tables inside a fenced code block are not read.
The value of the column `状態` is read by the mark at its head: `⬜` not started, `▶` in progress, `✅` done,
`⏸ (reason)` held. The column is asked only of a plan whose frontmatter says `status: in-progress`.
"""
from __future__ import annotations

import re
from dataclasses import dataclass

UNIT_HEADERS = ("単位", "作業単位")
BODY_HEADERS = ("体", "手を動かす体")
WHAT_HEADERS = ("何をする", "中身")
END_HEADER = "終わり"
WAIT_HEADER = "待つ"
STATUS_HEADER = "状態"
NOT_STARTED = "⬜"
IN_PROGRESS = "▶"
DONE = "✅"
HELD = "⏸"
STATUS_MARKS = (NOT_STARTED, IN_PROGRESS, DONE, HELD)
NO_WAIT_MARKS = ("—", "-", "")
WAIT_SEPARATOR = "・"
TOTAL_LABELS = ("計", "合計")
PLAN_IN_PROGRESS = "in-progress"
# a small plan lives in a folder right under `work/`, not in `plans/`
WORK_GLOB = "work/*/*.md"
HELD_BACK_PREFIXES = ("_", ".")
FRONTMATTER_EDGE = "---"
FRONTMATTER_STATUS = re.compile(r"^status:\s*[\"']?(?P<status>[A-Za-z-]+)")
FENCE = re.compile(r"^\s*(```|~~~)")
SEPARATOR_CELL = re.compile(r"^:?-{1,}:?$")
TRAILING_PARENTHESES = re.compile(r"\s*[(（][^()（）]*[)）]\s*$")
# an emoji mark may carry the variation selector U+FE0F
HELD_REASON = re.compile(rf"^{HELD}\ufe0f?\s*[(（]\s*[^\s()（）].*[)）]")
OPEN_PARENTHESES = "(（"
CLOSE_PARENTHESES = ")）"


def plain(cell: str) -> str:
    """A cell without `*` and backquotes, stripped."""
    return cell.replace("*", "").replace("`", "").strip()


def compare_form(cell: str) -> str:
    """A cell without `*` and backquotes and without a trailing `(…)`, stripped."""
    return TRAILING_PARENTHESES.sub("", plain(cell)).strip()


def header_cells(line: str) -> list[str]:
    """The cells of a header row in compared form."""
    return [compare_form(cell) for cell in line.strip().strip("|").split("|")]


def row_cells(line: str) -> list[str]:
    """The cells of a table row split at the `|` outside backquotes, stripped."""
    cells = []
    current = []
    is_in_code = False
    for char in line.strip().strip("|"):
        if char == "`":
            is_in_code = not is_in_code
        if char == "|" and not is_in_code:
            cells.append("".join(current).strip())
            current = []
        else:
            current.append(char)
    cells.append("".join(current).strip())
    return cells


def is_separator_row(line: str) -> bool:
    """True when line is the row under a header (`|---|:--:|`)."""
    stripped = line.strip()
    if not stripped.startswith("|"):
        return False
    return all(SEPARATOR_CELL.match(cell.strip()) for cell in stripped.strip("|").split("|"))


def is_held_back(parts: tuple[str, ...]) -> bool:
    """True when a folder or the file of a path (its parts from the tier) starts with `_` or `.`: not a plan."""
    return any(part.startswith(HELD_BACK_PREFIXES) for part in parts)


def cell_at(cells: list[str], index: int | None) -> str:
    """The cell at index, an empty string when the row is shorter or the table has no such column."""
    return cells[index] if index is not None and index < len(cells) else ""


def unit_head(cell: str) -> str:
    """The name of a unit: the first word of its 単位 cell without `*` and backquotes."""
    words = plain(cell).split()
    return words[0] if words else ""


@dataclass(frozen=True)
class UnitTable:
    """A table of units: its header cells (compared form), the 1-based line of the header and its rows (line, cells)."""

    header_line: int
    headers: list[str]
    rows: list[tuple[int, list[str]]]

    def column(self, *names: str) -> int | None:
        """The index of the first column named by one of names, or None."""
        return next((index for index, header in enumerate(self.headers) if header in names), None)

    def unit_rows(self) -> list[tuple[int, list[str]]]:
        """The rows that are units: the totals `計` and `合計` are left out."""
        unit = self.column(*UNIT_HEADERS)
        return [(line, cells) for line, cells in self.rows if unit_head(cell_at(cells, unit)) not in TOTAL_LABELS]


def unit_tables(lines: list[str]) -> list[UnitTable]:
    """The tables of units of a file, outside code blocks."""
    found = []
    is_in_code_block = False
    for index, line in enumerate(lines):
        if FENCE.match(line):
            is_in_code_block = not is_in_code_block
            continue
        if is_in_code_block or not line.strip().startswith("|"):
            continue
        if index + 1 >= len(lines) or not is_separator_row(lines[index + 1]):
            continue
        if index > 0 and lines[index - 1].strip().startswith("|"):
            continue
        headers = header_cells(line)
        if not any(cell in UNIT_HEADERS for cell in headers):
            continue
        rows = []
        for row_index in range(index + 2, len(lines)):
            if not lines[row_index].strip().startswith("|"):
                break
            rows.append((row_index + 1, row_cells(lines[row_index])))
        found.append(UnitTable(index + 1, headers, rows))
    return found


def is_plan_in_progress(lines: list[str]) -> bool:
    """True when the frontmatter of a plan says `status: in-progress`."""
    if not lines or lines[0].strip() != FRONTMATTER_EDGE:
        return False
    for line in lines[1:]:
        if line.strip() == FRONTMATTER_EDGE:
            break
        found = FRONTMATTER_STATUS.match(line)
        if found:
            return found["status"] == PLAN_IN_PROGRESS
    return False


def status_mark(cell: str) -> str | None:
    """The mark at the head of a 状態 cell, or None when it starts with none of the four."""
    value = plain(cell)
    return next((mark for mark in STATUS_MARKS if value.startswith(mark)), None)


def has_held_reason(cell: str) -> bool:
    """True when a held unit says why: `⏸ (reason)`."""
    return HELD_REASON.match(plain(cell)) is not None


def wait_entries(cell: str) -> list[str]:
    """The entries of a 待つ cell: split at the `・` outside parentheses, stripped, without the marks that mean none."""
    entries = []
    current = []
    depth = 0
    for char in cell:
        if char in OPEN_PARENTHESES:
            depth += 1
        elif char in CLOSE_PARENTHESES:
            depth = max(depth - 1, 0)
        if char == WAIT_SEPARATOR and depth == 0:
            entries.append("".join(current).strip())
            current = []
        else:
            current.append(char)
    entries.append("".join(current).strip())
    return [entry for entry in entries if compare_form(entry) not in NO_WAIT_MARKS]


def split_entry(entry: str) -> tuple[str, str | None]:
    """(unit name, reason) of one 待つ entry `T1 (中身: …)`; the reason is None when no parentheses close the entry."""
    match = re.match(r"^(?P<name>[^(（]*?)\s*[(（](?P<reason>.*)[)）]$", entry)
    if not match:
        return plain(entry), None
    return plain(match["name"]), match["reason"].strip()
