"""会話の記録の folder (= `~/.claude*/projects`) を、この機械に在る分だけ返す部品。記録を読む道具は全部ここから引く。

口座ごとの folder は、link で同じ 1 つの実体を指すことがある (= 口座どうしが記録を分け合う形)。同じ実体は 1 つに数え、
link でない綴りを返す。`~/.claude-backup-…` は記録の置き場を付け替えた時の控えで、同じ会話の古い写しなので返さない。
"""

from __future__ import annotations

import glob
from pathlib import Path

ACCOUNT_FOLDERS = ".claude*"
#: 器の `platform records share` が控えに付ける名前の頭
BACKUP_PREFIX = ".claude-backup-"
RECORDS = "projects"


def record_folders(home: Path) -> list[Path]:
    """口座の記録の folder を名前の順に。同じ実体は 1 つ (link でない綴りを先に採る)。控えは含めない。"""
    found = [account / RECORDS for account in home.glob(ACCOUNT_FOLDERS)
             if not account.name.startswith(BACKUP_PREFIX) and (account / RECORDS).is_dir()]
    kept: dict[Path, Path] = {}
    for folder in sorted(found, key=lambda each: (each.is_symlink() or each.parent.is_symlink(), each)):
        kept.setdefault(folder.resolve(), folder)
    return sorted(kept.values())


def records_of(home: Path, session_id: str) -> list[Path]:
    """この session id の記録。口座の folder が分かれていて写しが在る時だけ 2 本以上になる。"""
    return [hit for folder in record_folders(home) for hit in sorted(folder.glob(f"*/{glob.escape(session_id)}.jsonl"))]
