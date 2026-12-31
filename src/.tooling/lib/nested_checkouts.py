#!/usr/bin/env python3
"""木の検査 (= docs-check の走査・vision の形・journal の整合) が、 木のどこを歩き、 どこを歩かないかの部品。

歩かないのは、 本体の文書が在り得ない所: 入れ子の checkout (= `.git` を file で持つ folder)、 `.git`、 道具の cache の folder、
残す前提の無い下書き置き場 `_scratch`。 `_scratch` は git に載らずに積もり続けるので、 歩くと commit の検査が下書きの量だけ遅くなる。

入れ子の checkout は、別のタブが切った worktree と submodule。 中身は別の木の写しで、 本体の木の一部ではないので、
本体の検査 (= docs-check の走査と journal 整合) に混ぜると、 本体に無い赤が出る。 根の `.git` は folder なので、
本体の根は入れ子に数えない。 呼ぶのは docs-scan.py・check-vision-shape.py・journal-integrity.py。
"""

from __future__ import annotations

import os
from collections.abc import Collection, Iterator
from pathlib import Path

GIT_ENTRY = ".git"
# 残す前提の無い手作業の file の置き場 (= git に載らない)
SCRATCH_DIR = "_scratch"
# 道具が自分の cache の folder に置く印の file (Cache Directory Tagging の取り決め。pytest・cargo などが置く)
CACHE_DIR_TAG = "CACHEDIR.TAG"


def is_nested_checkout(folder: str) -> bool:
    """`folder` が入れ子の checkout か (= `.git` が file で在るか。 folder の `.git` は clone の根で、 ここでは数えない)。"""
    return os.path.isfile(os.path.join(folder, GIT_ENTRY))


def walk_tree(root: str, refused: Collection[Path] = ()) -> Iterator[tuple[str, list[str]]]:
    """`root` の下の、 本体の文書が在り得る folder ごとに (folder の path, file の名前の並び) を出す。

    folder の path は `root` をそのまま頭に付けた形。 `refused` は入口の番人が拒む段の絶対 path で、 その下も歩かない。"""
    skipped = {os.path.realpath(folder) for folder in refused}
    top = os.path.realpath(root)
    for folder, below, names in os.walk(root):
        yield folder, names
        here = os.path.normpath(os.path.join(top, os.path.relpath(folder, root)))
        below[:] = [
            name for name in below
            if name not in (GIT_ENTRY, SCRATCH_DIR)
            and os.path.join(here, name) not in skipped
            and not is_nested_checkout(os.path.join(folder, name))
            and not os.path.isfile(os.path.join(folder, name, CACHE_DIR_TAG))
        ]
