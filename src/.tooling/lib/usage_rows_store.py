"""会話の記録 1 本の応答の行の控えを、この機械の状態の置き場 (`state/token-usage/usage-rows/`) に読み書きする。

会話の記録は 7 日ぶんで数 GB になるので、毎回全部を読み直すと、混んだ機械では予算の行が時間内に出ない。
記録 1 本につき控えを 1 つ持ち、読んだ時の版 (更新時刻 ns, 大きさ) が今の記録と同じ間だけ返す。
控えは消えても記録から作り直せるので、読めない・形が違う控えは無い物として扱い、書けない時は控えずに済ませる。
読み書きだけの file で、呼ぶのは lib/usage_records.py。
"""

import hashlib
import json
import os
import time

STORE_PARTS = ("state", "token-usage", "usage-rows")
#: 控えの形の番号。行の形か数え方を変えたら上げる (= 古い控えは読まずに作り直す)
FORMAT = 1
#: 書いてからこれを超えた控えは消す。数えるのは 7 日の窓と、物差しに使う戻り終えた窓なので、その 5 つ分
KEEP_SECONDS = 35 * 86400

#: 行のまとまり 1 つ: [message の id (無ければ None), model, usage, 出した session の id, 行の時刻の一覧]
Group = list


def store_folder(platform_root: str) -> str:
    return os.path.join(platform_root, *STORE_PARTS)


def entry_path(platform_root: str, record: str) -> str:
    return os.path.join(store_folder(platform_root), hashlib.sha1(os.fsencode(record)).hexdigest() + ".json")


def load(platform_root: str, record: str, version: tuple[int, int]) -> list[Group] | None:
    """`record` の版 `version` の控えを返す。無い・古い版・読めない・形が違う時は None。"""
    try:
        with open(entry_path(platform_root, record), encoding="utf-8") as handle:
            kept = json.load(handle)
    except (OSError, ValueError):
        return None
    if not isinstance(kept, dict):
        return None
    if (kept.get("format"), kept.get("record"), kept.get("version")) != (FORMAT, record, list(version)):
        return None
    groups = kept.get("groups")
    if not isinstance(groups, list) or not all(map(_is_group, groups)):
        return None
    return groups


def save(platform_root: str, record: str, version: tuple[int, int], groups: list[Group]) -> None:
    """控えを置き換える。書けない時は何もしない。"""
    path = entry_path(platform_root, record)
    # 同じ記録を 2 つの process が同時に控えるので、書きかけの名前は process ごとに分ける
    partial = f"{path}.{os.getpid()}.tmp"
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(partial, "w", encoding="utf-8") as handle:
            json.dump({"format": FORMAT, "record": record, "version": list(version), "groups": groups}, handle, separators=(",", ":"))
        os.replace(partial, path)
    except OSError:
        return


def remove_expired(platform_root: str) -> None:
    """書いてから `KEEP_SECONDS` を超えた控え (= 消えた記録の控えと、書きかけの残り) を消す。"""
    limit = time.time() - KEEP_SECONDS
    try:
        with os.scandir(store_folder(platform_root)) as entries:
            for entry in entries:
                try:
                    if entry.stat().st_mtime < limit:
                        os.remove(entry.path)
                except OSError:
                    continue
    except OSError:
        return


def _is_group(group: object) -> bool:
    if not isinstance(group, list) or len(group) != 5:
        return False
    message_id, model, usage, producer, stamps = group
    return (
        (message_id is None or isinstance(message_id, str))
        and isinstance(model, str)
        and isinstance(usage, dict)
        and isinstance(producer, str)
        and isinstance(stamps, list)
        and all(isinstance(stamp, (int, float)) for stamp in stamps)
    )
