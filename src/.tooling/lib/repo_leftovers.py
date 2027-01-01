"""repo に開いたまま残っている物 (手元の branch・worktree・stash・書きかけ・open の PR) を読んで並べる。

読むだけで、fetch も checkout もしない。呼ぶのは work/plan_run.py。片付けの棚卸しの元になる。
repo を段ごとの持ち主で仕分ける判定 (`owner_of`・`split_by_tier`) も持つ。file と環境に触らず、path の文字列だけで決める。
"""

import json
import os
import subprocess
from dataclasses import dataclass

from tier_paths import TIERS_DIR

MAIN_BRANCHES = ("develop", "main", "master")
DEFAULT_OWNER = "normal"
COMMAND_TIMEOUT_S = 20


@dataclass(frozen=True)
class Leftover:
    """開いたままの物 1 件。"""

    repo: str
    kind: str
    name: str
    detail: str
    #: この物が乗る branch (branch・worktree・PR の head)。無い物は空
    branch: str = ""


def find_repos(roots: list[str]) -> list[str]:
    """root の直下の folder のうち、自分の `.git` の folder を持つ物を返す。

    `.worktrees` で終わる folder と、`.git` が file の folder (別の repo の worktree) は除く。同じ repo を 2 回数えないため。
    置き場を変えた repo の前の名前に残る link も、本体が在れば除く。残すのが本体なのは、持ち主の表を本体の path で引くため。
    """
    repos: dict[str, str] = {}
    for root in roots:
        try:
            names = sorted(os.listdir(root))
        except OSError:
            continue
        for name in names:
            path = os.path.join(root, name)
            if name.endswith(".worktrees") or name.startswith("."):
                continue
            if os.path.isdir(os.path.join(path, ".git")):
                real = os.path.realpath(path)
                if real not in repos or not os.path.islink(path):
                    repos[real] = path
    return list(repos.values())


def owner_of(repo: str, owners: dict[str, str]) -> str:
    """repo の持ち主の段を返す。表に無い repo は `normal` の物 (起動の検査の持ち主の表と同じ既定)。

    `repo` と表の鍵は、`~` を展開した path で渡す。比べる前に末尾の `/` などだけ揃える。
    """
    table = {os.path.normpath(path): tier for path, tier in owners.items()}
    return table.get(os.path.normpath(repo), DEFAULT_OWNER)


def split_by_tier(repos: list[str], owners: dict[str, str], tier: str) -> tuple[list[str], list[str]]:
    """repo を (この段の物, ほかの段の物) に分ける。順は元のまま。

    `owners` が空なら持ち主の宣言が無い設定なので、全部をこの段の物にする (表の無い設定は今まで通り全部を並べる)。
    """
    if not owners:
        return list(repos), []
    mine: list[str] = []
    others: list[str] = []
    for repo in repos:
        (mine if owner_of(repo, owners) == tier else others).append(repo)
    return mine, others


def is_tier_repo(repo: str, owners: dict[str, str]) -> bool:
    """持ち主がこのエージェントの段の repo か。段でない値 (別の持ち主) の repo は、どの段の締めにも出さない。"""
    owner = owner_of(repo, owners)
    return owner == DEFAULT_OWNER or owner.startswith(f"{TIERS_DIR}/")


def stash_count(repo: str) -> int:
    """repo の stash の本数。"""
    return len(_git(repo, "stash", "list").splitlines())


def list_leftovers(repo: str, gh_command: list[str] | None, count_stash: bool = True) -> list[Leftover]:
    """repo 1 つの開いたままの物を返す。`gh_command` が None なら PR は見ない。

    `count_stash` が False なら stash は数えない (配備の道具しか書けない clone では、stash を消せるのは配備だけだから)。
    """
    name = os.path.basename(repo)
    found: list[Leftover] = []
    base = _base_ref(repo)
    head = _git(repo, "rev-parse", "--abbrev-ref", "HEAD").strip()
    if head == "HEAD":
        found.append(Leftover(name, "detached", _git(repo, "rev-parse", "--short", "HEAD").strip(), "branch の上に居ない"))
    for line in _git(repo, "for-each-ref", "refs/heads", "--format=%(refname:short)\t%(committerdate:short)").splitlines():
        branch, _, date = line.partition("\t")
        if branch in MAIN_BRANCHES:
            continue
        ahead = _git(repo, "rev-list", "--count", f"{base}..{branch}").strip() if base else "?"
        found.append(Leftover(name, "branch", branch, f"{base or '基準なし'} より {ahead} commit 先・最後 {date}", branch))
    for path, branch in _worktrees(repo)[1:]:
        found.append(Leftover(name, "worktree", os.path.basename(path), _home(path), branch))
    stashes = _git(repo, "stash", "list").splitlines() if count_stash else []
    if stashes:
        found.append(Leftover(name, "stash", str(len(stashes)), stashes[0][:80]))
    dirty = _git(repo, "status", "--porcelain").splitlines()
    if dirty:
        found.append(Leftover(name, "dirty", str(len(dirty)), "commit していない file"))
    if gh_command:
        found.extend(_open_prs(repo, name, gh_command))
    return found


def _open_prs(repo: str, name: str, gh_command: list[str]) -> list[Leftover]:
    out = _run([*gh_command, "pr", "list", "--state", "open", "--json", "number,title,headRefName,updatedAt"], repo)
    try:
        prs = json.loads(out) if out.strip() else []
    except ValueError:
        return [Leftover(name, "pr", "?", "open の PR を読めなかった")]
    return [Leftover(name, "pr", f"#{pr['number']}", f"{pr['headRefName']}・最後 {pr['updatedAt'][:10]}・{pr['title'][:60]}", pr["headRefName"]) for pr in prs]


def _worktrees(repo: str) -> list[tuple[str, str]]:
    """worktree の (path, 出している branch)。1 本目は repo 自身で、branch の上に居ない物の branch は空。"""
    found: list[tuple[str, str]] = []
    for block in _git(repo, "worktree", "list", "--porcelain").split("\n\n"):
        fields = dict(line.partition(" ")[::2] for line in block.splitlines())
        if "worktree" in fields:
            found.append((fields["worktree"], fields.get("branch", "").removeprefix("refs/heads/")))
    return found


def _base_ref(repo: str) -> str:
    for branch in MAIN_BRANCHES:
        if _git(repo, "rev-parse", "--verify", "--quiet", f"refs/remotes/origin/{branch}").strip():
            return f"origin/{branch}"
    for branch in MAIN_BRANCHES:
        if _git(repo, "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}").strip():
            return branch
    return ""


def _git(repo: str, *args: str) -> str:
    return _run(["git", "-C", repo, *args], repo)


def _run(command: list[str], cwd: str) -> str:
    try:
        done = subprocess.run(command, cwd=cwd, capture_output=True, text=True, timeout=COMMAND_TIMEOUT_S, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return done.stdout


def _home(path: str) -> str:
    home = os.path.expanduser("~")
    return "~" + path[len(home) :] if path.startswith(home) else path
