#!/usr/bin/env python3
"""vision.md の形を検査する (= 必須節の存在と、 節ごとの段落数上限)。

vision は「長期の状態」 を 1 枚で持つ file だが、 実作業が毎日走る階層ほど
「その日わかったこと」 が段落として積まれ、 journal の要約に化ける。
文章側には既に「段落を増やさず既にある行を書き換える」 と書いてあり、
それが守られなかったので機械で赤くする。

上限は実測から引いた (= 2026-08-23、 全 6 階層)。 健全な 4 階層は
「今どこ」 3-4 段落 / 「到達点」 1 段落で、 膨らんだ 2 階層は 12 / 8 段落だった。
「今どこ」 は実測最大 4 の 1 段上、 「到達点」 は全階層一致の 1 に置く。

拒まれた段 (`tier_paths.refused_tiers`) の vision は測らない。

段落 = 空行で区切られた 1 ブロック (= 連続する箇条書きは 1 段落)。
説明のための節 (= サブプロが案件を説明する枠) は本数も段落数も縛らない。

出力: 違反 1 行ずつ TSV (= path <TAB> message)。 違反ゼロなら無出力。
"""
import re
import sys
from collections.abc import Collection
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
from nested_checkouts import walk_tree  # noqa: E402
from tier_paths import holding_tiers, refused_tiers  # noqa: E402

# 節名 -> 段落数の上限
SECTION_MAX = {"今どこ": 5, "到達点": 1}
# 無いと FAIL にする節 (= 名前が揺れると機械が状態を見つけられなくなる)
REQUIRED = ("今どこ", "到達点")

SKIP_PARTS = ("_archive", "_template-tier", "_template-org")


def sections(text):
    """## 見出しごとに段落数を返す。"""
    out = {}
    name = None
    blank = True
    for line in text.splitlines():
        m = re.match(r"^##\s+(.+?)\s*$", line)
        if m:
            name = m.group(1)
            out.setdefault(name, 0)
            blank = True
            continue
        if name is None:
            continue
        if line.strip() == "":
            blank = True
            continue
        if blank:
            out[name] += 1
            blank = False
    return out


def vision_files(root: Path, only: Collection[str] | None) -> list[Path]:
    """測る vision.md。 `only` を渡すと、 その中の vision.md だけで、 木は歩かない。 どちらも、 入口の番人が拒む段の物は
    読まない (= 見えない段の節の欠落も path も出さない)。"""
    if only is None:
        refused = refused_tiers(root.resolve())
        return sorted(Path(folder) / "vision.md" for folder, names in walk_tree(str(root), refused) if "vision.md" in names)
    _, refused = holding_tiers(root, only)
    named = [root / name for name in only if Path(name).name == "vision.md"]
    return sorted(path for path in named if path.is_file() and not any(path.is_relative_to(folder) for folder in refused))


def findings(root: Path, only: Collection[str] | None = None) -> list[tuple[str, str]]:
    """違反ごとの (path, message)。 `only` は root からの相対。"""
    rows = []
    for path in vision_files(root, only):
        shown = path if only is None else path.relative_to(root)
        if any(part in SKIP_PARTS for part in shown.parts):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except OSError:
            continue
        found = sections(text)
        rel = shown.as_posix().removeprefix("./")
        for req in REQUIRED:
            if req not in found:
                rows.append((rel, f"vision shape: missing required section → ## {req}"))
        for name, limit in SECTION_MAX.items():
            n = found.get(name)
            if n is not None and n > limit:
                rows.append((
                    rel,
                    f"vision shape: ## {name} has {n} paragraphs > {limit} "
                    f"(rewrite an existing paragraph instead of adding one)",
                ))
    return rows


def main():
    for rel, msg in findings(Path(sys.argv[1]) if len(sys.argv) > 1 else Path(".")):
        print(f"{rel}\t{msg}")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:  # fail-open (= 検査の事故で docs-check を止めない)
        print(f"check-vision-shape: {exc}", file=sys.stderr)
