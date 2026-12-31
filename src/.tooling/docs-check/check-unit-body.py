#!/usr/bin/env python3
"""Names each table of work units under `plans/` that lacks a column or breaks the rule of the columns (called by docs-check).

A unit whose body is not written is read as a child tab's, so a table of units must have the column for the reader to
see which units a head keeps and why (`.claude/skills/implementation-plan/SKILL.md`). A unit that the end of the plan
does not need must not hold a unit that does, so the table also has the column `終わり` (`要る` when the end condition
of the plan needs the unit, `後から載る` when it can land after the end) and the column `待つ` (the units it waits for,
joined by `・`, each with the reason written beside it as `名前 (中身: <what of that unit this one cannot be written
without>)`, or `—` for none). A unit is waited for only when its content is needed: a name and a shape that are fixed
are used under that name and not waited for, so a wait without the reason (`T1` alone) is not a wait. A table of units
has the column when a cell is `体` or `手を動かす体` (and `終わり`, `待つ`). `lib/unit_table.py` reads the tables; a cell is compared without `*` and backquotes and without a
trailing `(…)`, so `**作業単位**` and `体 (model)` count, and so does a value `要る (理由)`.
A plan whose frontmatter says `status: in-progress` also has the column `状態`, whose value starts with `⬜` (not
started), `▶` (in progress), `✅` (done) or `⏸ (reason)` (held), so the Stop hook `hooks/ready_units_gate.py` can name
the units that can be started. Plans of another status are not asked for it. A small plan lives in a folder right under
`work/`: of the files there (`work/*/*.md`) only the column 状態 of the in-progress ones is checked.
One TSV line is named for each of:
  - a table of units without the 体 column, and a table without the 終わり or the 待つ column (the line of the header row);
  - a row whose 終わり is neither `要る` nor `後から載る` (the line of the row);
  - a row whose 待つ names a unit without `(中身: <reason>)` beside it (the line of the row; `—` passes as before);
  - a row whose 終わり is `要る` and whose 待つ names a unit whose 終わり is `後から載る` (the line of the row);
  - in an in-progress plan: a table of units without the 状態 column (the line of the header row), a row whose 状態
    starts with none of the four marks, and a `⏸` without its reason (the line of the row).
A unit is named in 待つ by the head of its 単位 cell (the first word: `2b`, `U3`, `W1-2`); a name that no unit has is not
read for the later-unit rule (it still needs its reason). The reason may hold `・`: the cell is split at the `・`
outside parentheses. The rows `計` and `合計` are totals, not units, so they are not read.
It reads every `*.md` under `plans/` of the root and of every tier (sub-projects at any depth), at any depth inside
`plans/`, except under folders starting with `_` or `.` (`_archive/` holds finished plans), and the `work/*/*.md` of the
same folders, leaving out a folder or a file starting with `_` or `.`. Tables inside a fenced code
block are not read.
The file is named check-*.py like the other docs-check steps, which docs-check runs by path and nothing imports.

Run: python3 .tooling/docs-check/check-unit-body.py [<root folder>]
Output: one TSV line (path:line <TAB> message) for each finding above, nothing when none is. The exit code is always 0;
the caller decides.
"""

import os
import re
import sys
from collections.abc import Collection
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))
from tier_paths import holding_tiers, tier_folders  # noqa: E402
from unit_table import (BODY_HEADERS, END_HEADER, HELD, HELD_BACK_PREFIXES, STATUS_HEADER, UNIT_HEADERS,  # noqa: E402
                        WAIT_HEADER, WAIT_SEPARATOR, WORK_GLOB, UnitTable, cell_at, compare_form, has_held_reason,
                        is_held_back, is_plan_in_progress, split_entry, status_mark, unit_head, unit_tables,
                        wait_entries)

PLANS_FOLDER = "plans"
END_NEEDED = "要る"
END_LATER = "後から載る"
WAIT_REASON_MARK = "中身"
WAIT_REASON = re.compile(rf"^{WAIT_REASON_MARK}\s*[:：]\s*\S")


def has_wait_reason(reason: str | None) -> bool:
    """True when the reason of a wait says which content is needed (`中身: …` with some text)."""
    return reason is not None and WAIT_REASON.match(reason) is not None


def table_findings(table: UnitTable) -> list[tuple[int, str]]:
    """(line, message) for each finding of one table of units."""
    found = []
    if not any(cell in BODY_HEADERS for cell in table.headers):
        found.append((table.header_line, "unit table without a 体 column; write the body of each unit "
                      "(子 (model・同時の数) / 頭 (理由) / 持ち主のタブ <名>)"))
    missing = [name for name in (END_HEADER, WAIT_HEADER) if name not in table.headers]
    if missing:
        found.append((table.header_line, f"unit table without a {END_HEADER} or {WAIT_HEADER} column "
                      f"(missing: {', '.join(missing)}); add 終わり "
                      f"({END_NEEDED} / {END_LATER}) and 待つ (the units it waits for joined by {WAIT_SEPARATOR}, "
                      "or —)"))
        return found
    unit_index = table.column(*UNIT_HEADERS)
    end_index = table.column(END_HEADER)
    wait_index = table.column(WAIT_HEADER)
    unit_rows = table.unit_rows()
    ends = {unit_head(cell_at(cells, unit_index)): compare_form(cell_at(cells, end_index)) for _, cells in unit_rows}
    for line, cells in unit_rows:
        name = unit_head(cell_at(cells, unit_index))
        end = compare_form(cell_at(cells, end_index))
        if end not in (END_NEEDED, END_LATER):
            found.append((line, f"unit {name}: 終わり is `{end}`, not {END_NEEDED} or {END_LATER}"))
            continue
        waits = [split_entry(entry) for entry in wait_entries(cell_at(cells, wait_index))]
        bare = [wait for wait, reason in waits if not has_wait_reason(reason)]
        if bare:
            found.append((line, f"unit {name}: 待つ names {WAIT_SEPARATOR.join(bare)} without the reason; write "
                          f"`{bare[0]} ({WAIT_REASON_MARK}: <what of {bare[0]} this unit cannot be written without>)`, "
                          "or — when only its name and shape are used (a name and a shape that are fixed are not waited for)"))
        if end != END_NEEDED:
            continue
        later = [wait for wait, _ in waits if ends.get(wait) == END_LATER]
        if later:
            found.append((line, f"unit {name} (終わり {END_NEEDED}) waits for {WAIT_SEPARATOR.join(later)} "
                          f"(終わり {END_LATER}); the end of the plan must not wait for a unit that can land after it"))
    return found


def status_findings(table: UnitTable) -> list[tuple[int, str]]:
    """(line, message) for each finding of the column 状態 of one table of an in-progress plan."""
    status_index = table.column(STATUS_HEADER)
    values = "⬜ / ▶ / ✅ / ⏸ (reason)"
    if status_index is None:
        return [(table.header_line, f"unit table without a {STATUS_HEADER} column; the plan is in progress, so write "
                 f"{values} for each unit")]
    unit_index = table.column(*UNIT_HEADERS)
    found = []
    for line, cells in table.unit_rows():
        name = unit_head(cell_at(cells, unit_index))
        value = cell_at(cells, status_index)
        mark = status_mark(value)
        if mark is None:
            found.append((line, f"unit {name}: {STATUS_HEADER} is `{value}`, not {values}"))
        elif mark == HELD and not has_held_reason(value):
            found.append((line, f"unit {name}: {HELD} without the reason; write {HELD} (<why it is held>)"))
    return found


def plan_files(plans: Path) -> list[Path]:
    """The `*.md` files under plans at any depth, sorted, skipping folders that start with `_` or `.`."""
    files = []
    for folder, subfolders, names in os.walk(plans):
        subfolders[:] = sorted(name for name in subfolders if not name.startswith(HELD_BACK_PREFIXES))
        files.extend(Path(folder) / name for name in names if name.endswith(".md"))
    return sorted(files)


def work_files(tier: Path) -> list[Path]:
    """The `*.md` files right under a folder of `work/` of a tier, sorted, without the ones that are held back."""
    return [path for path in sorted(tier.glob(WORK_GLOB)) if not is_held_back(path.relative_to(tier).parts)]


def file_findings(lines: list[str], *, is_of_plans: bool) -> list[tuple[int, str]]:
    """(line, message) for the tables of units of one file. A file of `work/` is asked for the column 状態 only."""
    is_in_progress = is_plan_in_progress(lines)
    found = []
    for table in unit_tables(lines):
        if is_of_plans:
            found.extend(table_findings(table))
        if is_in_progress:
            found.extend(status_findings(table))
    return found


def findings(root: Path, only: Collection[str] | None = None) -> list[tuple[str, str]]:
    """(path:line from root, message) for each finding in the tables of units of the plans and work of every tier.

    With `only` (paths from root), only those files are read and only the tiers that hold them are looked into."""
    found = []
    tiers = tier_folders(root) if only is None else holding_tiers(root, only)[0]
    for tier in [root, *tiers]:
        of_plans = [(path, True) for path in plan_files(tier / PLANS_FOLDER)]
        for path, is_of_plans in of_plans + [(path, False) for path in work_files(tier)]:
            if only is not None and path.relative_to(root).as_posix() not in only:
                continue
            try:
                lines = path.read_text(encoding="utf-8").splitlines()
            except (OSError, UnicodeDecodeError):
                continue
            relative = path.relative_to(root).as_posix()
            found.extend((f"{relative}:{line}", message)
                         for line, message in file_findings(lines, is_of_plans=is_of_plans))
    return found


def main() -> None:
    """Checks the root given as the argument (the current folder when none) and prints each finding."""
    root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(".")
    if not root.is_dir():
        # a file named here would walk nothing and print nothing, which reads as a pass
        sys.exit(f"check-unit-body: {root} is not a folder; give the root of the agent (it checks every plan under it)")
    for path, message in findings(root):
        print(f"{path}\t{message}")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:  # a fault in this check must not stop docs-check
        print(f"check-unit-body: {exc}", file=sys.stderr)
