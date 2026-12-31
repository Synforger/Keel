#!/usr/bin/env python3
"""commit が名指した (stage した) 文書が壊しうる物を、 1 つの process でまとめて判定する: 常時読み込みの容量、 file が
宣言した容量、 docs-check の赤。

呼ぶのは `.githooks/pre-commit` の段 3。 md か load.txt を stage した commit にだけ呼ばれる。
見るのは stage した file と、 その file が入る段だけ (= 全部の段を歩かない。 全部を見るのは docs-check.sh の役)。
判定の線と文は各検査が持ち、 ここは「どの file を見るか」を渡して、 出力の path を stage した path で絞る。
入口の番人 (`tier_paths`) への問いは、 stage した file の段をまとめて最初の 1 回だけ。 答えはこの process の中に残り、
各検査はそれを引く。 拒まれた段の file は、 全部を歩く時と同じく見ない。
検査の file 名は `-` を含み import できないので、 file の path から読み込む。
赤なら file と理由を stderr に 1 行ずつ出して終了コード 1 を返す。 途中で落ちた検査は赤にする。 黄 (WARN) は止めない。

使い方: python3 .tooling/commit/check_staged_docs.py [--root <agent root>]
試験は tests/test-staged-docs.sh と tests/test-derived-pre-commit.sh。
"""

from __future__ import annotations

import argparse
import importlib.util
import os
import re
import subprocess
import sys
import time
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from types import ModuleType

TOOLING = Path(__file__).resolve().parents[1]
DOCS_CHECK_FOLDER = TOOLING / "docs-check"
STATIC_CAPACITY = TOOLING / "startup" / "check-static-capacity.sh"
LOCAL_EXCLUDES = ".tooling/docs-check/local-excludes.txt"
sys.path.insert(0, str(TOOLING / "lib"))

from nested_checkouts import CACHE_DIR_TAG, GIT_ENTRY, UNTRACKED_DIRS, is_nested_checkout  # noqa: E402
from tier_paths import holding_tiers  # noqa: E402

# docs-scan の step のうち、1 つの md の中身だけで決まる赤 (1 = 頭書き、5 = 雛形の埋め忘れ)
SCAN_STEPS_OF_ONE_FILE = frozenset({"1", "5"})
# 宣言した容量の step。 消した file 以外の全部の stage (型の変更を含む) に当てる
CAPACITY_STEP = "2"
# 出力の path の後ろに付く `:<行>` の印
LINE_SUFFIX = re.compile(r":\d+$")
# 決まりの文を持つ file (= 常時 load・profile・skill の md)
RULE_TEXT = re.compile(r"(^|/)(CLAUDE|always|profile)\.md$|(^|/)\.claude/skills/")
RULE_REFERENCE_SOURCE = re.compile(r"(^|/)(CLAUDE|vision|profile|always|_README|SKILL)\.md$")
VISION = re.compile(r"(^|/)vision\.md$")
PLANS_OR_WORK = re.compile(r"(^|/)(plans|work)/")
PLANS_OR_RESEARCH = re.compile(r"(^|/)(plans|research)/")

Findings = list[tuple[str, str]]


@dataclass(frozen=True)
class Check:
    """docs-check の検査 1 本。 gate に当たる md を stage した時だけ流す。 `find` は (読み込んだ検査, 根, stage した md)。"""

    script: str
    gate: re.Pattern[str]
    find: Callable[[ModuleType, Path, frozenset[str]], Findings]


CHECKS = (
    Check("check-positive-form.py", RULE_TEXT, lambda module, root, staged: module.findings(staged)),
    Check("check-equals-asides.py", RULE_TEXT, lambda module, root, staged: module.findings(staged)),
    Check("check-vision-shape.py", VISION, lambda module, root, staged: module.findings(root, walked(root, staged))),
    Check("check-rule-references.py", RULE_REFERENCE_SOURCE, lambda module, root, staged: module.findings(staged)),
    Check("check-unit-body.py", PLANS_OR_WORK, lambda module, root, staged: module.findings(root, staged)),
    Check("check-bare-files.py", PLANS_OR_RESEARCH, lambda module, root, staged: module.findings(root, staged)),
)


def staged_changes(root: Path) -> list[tuple[str, str]]:
    """stage した (状態の 1 字, path) の全部 (改名は消しと足しの 2 件。 path は root からの相対)。"""
    result = subprocess.run(
        ["git", "-C", str(root), "diff", "--cached", "--name-status", "--no-renames", "-z"],
        capture_output=True, text=True, check=True,
    )
    fields = result.stdout.split("\0")[:-1]
    return list(zip(fields[0::2], fields[1::2]))


def walked(root: Path, names: frozenset[str]) -> list[str]:
    """`names` のうち、 木を歩く検査 (docs-scan・vision の形) が辿り着く所の物 (= 線は lib/nested_checkouts.py)。"""
    def is_reached(name: str) -> bool:
        folder = root
        for part in Path(name).parts[:-1]:
            folder = folder / part
            if part in (GIT_ENTRY, *UNTRACKED_DIRS) or is_nested_checkout(str(folder)) or (folder / CACHE_DIR_TAG).is_file():
                return False
        return True

    return sorted(name for name in names if is_reached(name))


def names_staged(row_path: str, staged: frozenset[str]) -> bool:
    """検査の出力の path (`path`・`path:行`・`folder/`) が、stage した md を指すか。"""
    path = LINE_SUFFIX.sub("", row_path.removeprefix("./"))
    if path in staged:
        return True
    # folder を指す赤は、その直下に md を stage した commit が出した物
    return path.endswith("/") and any(c.startswith(path) and "/" not in c[len(path):] for c in staged)


def load_script(script: str) -> ModuleType:
    """docs-check の script 1 本を module として読み込む。"""
    name = script.removesuffix(".py").replace("-", "_")
    spec = importlib.util.spec_from_file_location(name, DOCS_CHECK_FOLDER / script)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def failure(script: str, error: BaseException) -> tuple[str, str]:
    """途中で落ちた検査の赤の 1 行。"""
    return script, f"did not finish ({type(error).__name__}: {error})"


def scan_rows(root: Path, documents: frozenset[str]) -> list[tuple[str, str, str]]:
    """stage した md の docs-scan の赤 (step, path か path:行 を頭に持つ文全体の path, 理由)。"""
    scan = load_script("docs-scan.py")
    rows = []
    for row in scan.named_rows(root, walked(root, documents), LOCAL_EXCLUDES):
        step, _, rest = row.partition("\t")
        level, _, message = rest.partition("\t")
        if level == "fail":
            path, _, reason = message.partition(": ")
            rows.append((step, path, reason))
    return rows


def check_findings(check: Check, root: Path, staged: frozenset[str]) -> Findings:
    """検査 1 本を流し、出力のうち stage した md の赤 (path か path:行, 理由)。 gate に当たる md が無ければ流さない。"""
    if not any(check.gate.search(path) for path in staged):
        return []
    try:
        rows = check.find(load_script(check.script), root, staged)
    except (Exception, SystemExit) as error:  # どんな落ち方も緑と読まない
        return [failure(check.script, error)]
    return [(path.removeprefix("./"), reason) for path, reason in rows if names_staged(path, staged)]


def start_static_capacity(names: list[str]) -> subprocess.Popen[str]:
    """常時読み込みの容量の検査を、 `names` の段だけに当てて起こす。 `names` は読んでよい段の file に限る。"""
    return subprocess.Popen(
        [str(STATIC_CAPACITY), "--commit", "--only", *names],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
    )


def is_static_capacity_red(process: subprocess.Popen[str]) -> bool:
    """検査の終わりを待って出力を出し、 赤 (落ちた物を含む) かを返す。"""
    output, _ = process.communicate()
    sys.stderr.write(output)
    if process.returncode < 0:
        print(f"static_capacity: did not finish (signal {-process.returncode})", file=sys.stderr)
    return process.returncode != 0


def report_declared_capacity(rows: list[tuple[str, str, str]]) -> bool:
    """宣言した容量を超えた file を出し、 在ったかを返す。"""
    over = [f"  {path}: {reason}" for step, path, reason in rows if step == CAPACITY_STEP]
    if over:
        print("declared capacity exceeded:", *over, "", sep="\n", file=sys.stderr)
    return bool(over)


def report_docs_check(found: Findings, md_count: int, seconds: float) -> bool:
    """docs-check の赤か、 赤が無い事の 1 行を出し、 赤が在ったかを返す。"""
    for path, reason in sorted(set(found)):
        print(f"docs-check: {path}: {reason}", file=sys.stderr)
    if found:
        print(f"docs-check: {len(found)} red in the {md_count} md this commit names; fix them before committing", file=sys.stderr)
        return True
    print(f"docs-check: {md_count} md named, no red ({seconds:.1f}s)", file=sys.stderr)
    return False


def main() -> int:
    """stage した文書の赤を出して、1 件でもあれば 1 を返す。"""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="the agent's root (default: the current folder)")
    root = parser.parse_args().root.resolve()
    os.chdir(root)
    started = time.monotonic()
    changes = staged_changes(root)
    if not changes:
        return 0
    # 番人への問いはここの 1 回。 雛形の段も見る検査があるので、 雛形を含めて訊く
    _, refused = holding_tiers(root, [name for _, name in changes], with_templates=True)
    readable = [name for _, name in changes if not any((root / name).is_relative_to(folder) for folder in refused)]
    capacity = start_static_capacity(readable) if readable else None

    md = frozenset(name for status, name in changes if status in "ACM" and name.endswith(".md"))
    documents = frozenset(name for status, name in changes if status != "D" and name.endswith(".md"))
    found: Findings = []
    rows: list[tuple[str, str, str]] = []
    if documents:
        try:
            rows = scan_rows(root, documents)
        except (Exception, SystemExit) as error:  # どんな落ち方も緑と読まない
            found.append(failure("docs-scan.py", error))
    if md:
        found.extend((path.removeprefix("./"), reason) for step, path, reason in rows
                     if step in SCAN_STEPS_OF_ONE_FILE and names_staged(path, md))
        for check in CHECKS:
            found.extend(check_findings(check, root, md))

    is_red = capacity is not None and is_static_capacity_red(capacity)
    is_red = report_declared_capacity(rows) or is_red
    if md or found:
        is_red = report_docs_check(found, len(md), time.monotonic() - started) or is_red
    return 1 if is_red else 0


if __name__ == "__main__":
    sys.exit(main())
