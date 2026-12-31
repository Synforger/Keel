"""配備の clone の中で git の書く命令を打つ形を見分ける判定 (= 命令の文字列と path の正規化だけで、 file・状態・外の命令に触らない)。

呼ぶのは `hooks/deployed_clone_gate.py`。 命令は `lib/shell_segments.py` で段に割り、 `$(…)`・バッククォート・`sh -c '…'`・`eval` の中も読む (= 読み方は `lib/process_name.py` と同じ)。
git の呼びごとに作業の folder を 3 つの道で決める: hook の payload の `cwd`、 先行する `cd`・`pushd` (= `&&`・`;` でつながる物)、 `git -C <path>`。
`--git-dir`・`--work-tree` (と環境変数 `GIT_DIR`・`GIT_WORK_TREE`) が clone を指す物も、 その clone の中として読む。
clone の根そのものか下だけが「中」で、 `<clone>.worktrees/` などの兄弟は外。 中の git の呼びのうち、 副命令が許す一覧に無い物だけを止める。
許す一覧は、 読むだけの物と、 本線の checkout を変えない物 (`fetch`・`worktree add`・`stash list` など)。 一覧に無い副命令 (別名を含む) は止める側。
段に割る前に、 引用符の外の向け先と括弧に印を付ける: 向け先の語は副命令の引数に数えず、 括弧の中の `cd` と代入は括弧の外へ効かない。
path の正規化は `canonical` で差し替えられる (= 既定は symlink を解く `os.path.realpath`)。 `$` が残って解けない path は、 読めないので通す (= fail-open)。
同じ命令の中で先に置いた `NAME=<値>` (`export`・`local` などの形も) は、 後ろの `$NAME`・`${NAME}` に埋めてから判定する (= 置き直した値は後ろだけに効く)。
置き換え・関数の引数・`read`・`for` が入れる値は命令の字から解けないので、 その変数の path は通す。 `$PWD` は追っている作業の folder。
止めるのは Claude の hook を通る命令だけで、 器の自動の更新 (`platform update`) は launchd から動き hook を通らないので、 見分けは要らない。 試験 = tests/test-deployed-clone-gate.sh
"""
import os
import re
from collections.abc import Callable, Iterator
from dataclasses import dataclass

from process_name import MARKER, SKIPPED_HEADS, extract_substitutions, inner_script, resolve
from shell_segments import pipelines, without_text

GIT = "git"
CD_COMMANDS = frozenset({"cd", "pushd"})
MAX_DEPTH = 8
SUBSTITUTION_MARK = "\x01"
#: 向け先の語の頭に付ける印と、 subshell の括弧の代わりに置く語
REDIRECT_MARK = "\x02"
GROUP_OPEN = "\x03"
GROUP_CLOSE = "\x04"
#: git の旗のうち、 次の語を値に取る物 (= `--git-dir` と `--work-tree` は別に読む)
GIT_VALUE_OPTIONS = frozenset({"-c", "--namespace", "--super-prefix", "--config-env", "--attr-source"})
GIT_DIR_OPTION = "--git-dir"
WORK_TREE_OPTION = "--work-tree"
GIT_DIR_VARIABLE = "GIT_DIR="
WORK_TREE_VARIABLE = "GIT_WORK_TREE="
VARIABLE = re.compile(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))", re.ASCII)
VARIABLE_NAME = re.compile(r"[A-Za-z_]\w*", re.ASCII)
#: 代入の語 (= 名前・`+=` の `+`・値)
ASSIGNED = re.compile(r"([A-Za-z_]\w*)(\+?)=(.*)", re.ASCII | re.DOTALL)
#: 引用と逃がした字 (= そのまま残す) と、 引用の外の配列・算術・空の括弧・括弧・向け先の記号 (= 前から順に当たる)
SYNTAX = re.compile(
    r"""(?P<quoted>'[^']*'|"(?:\\.|[^"\\])*"|\\.)"""
    r"""|(?P<array>=\((?:'[^']*'|"(?:\\.|[^"\\])*"|\\.|[^()'"\\])*\))"""
    r"|(?P<arithmetic>\$\(\((?:[^()]|\([^()]*\))*\)\))"
    r"|(?P<empty>[ \t]*\([ \t]*\))"
    r"|(?P<open>\()|(?P<close>\))"
    r"|(?P<redirect>(?:(?<![^\s;&|()])\d+(?=[<>])|&(?=>))?(?:>>|>\||<<<|<>|<|>)&?[ \t]*)",
    re.DOTALL,
)
#: 後ろの `NAME=値` が shell の変数になる命令
DECLARERS = frozenset({"export", "local", "declare", "typeset", "readonly"})
#: 値の無い `NAME` が、 空の変数を新しく作る命令
EMPTY_DECLARERS = frozenset({"local", "declare", "typeset"})
#: 後ろの名前の変数へ、 命令の字に無い値を入れる (か消す) 命令
NAME_TAKERS = frozenset({"read", "unset", "getopts", "mapfile", "readarray"})
#: 次の語の名前の変数を回す命令
LOOPS = frozenset({"for", "select"})
#: 命令の中で置いた変数の表 (= 値が命令から解けない変数は None)
Variables = dict[str, str | None]
#: 引数によらず許す副命令 (= 読むだけの物と、 本線の checkout を変えない `fetch`・`merge-tree`)
READ_SUBCOMMANDS = frozenset({
    "fetch", "show", "log", "diff", "status", "rev-parse", "ls-files", "ls-tree", "cat-file", "grep", "blame",
    "describe", "merge-base", "rev-list", "for-each-ref", "shortlog", "ls-remote", "show-ref", "help", "version", "merge-tree",
    "cherry", "range-diff", "whatchanged", "show-branch", "name-rev", "diff-tree", "diff-index", "diff-files", "check-ignore",
    "check-attr", "check-mailmap", "check-ref-format", "count-objects", "verify-commit", "verify-tag", "var",
})
#: `git update-ref -d` で消してよい名前の頭 (= origin の跡)
TRACKING_REF_PREFIX = "refs/remotes/"
#: `git reflog` の副命令のうち、 記録を書き換える物
REFLOG_WRITES = frozenset({"expire", "delete"})
REMOTE_READS = frozenset({"show", "get-url"})
REMOTE_READ_OPTIONS = frozenset({"-v", "--verbose"})
WORKTREE_ALLOWED = frozenset({"add", "list", "prune", "remove"})
STASH_READS = frozenset({"list"})
CONFIG_READ_OPTIONS = frozenset({"--get", "--get-all", "--get-regexp", "--get-urlmatch", "--get-color", "--get-colorbool", "-l", "--list"})
CONFIG_READ_WORDS = frozenset({"get", "list"})
CONFIG_WRITE_OPTIONS = frozenset({"--add", "--unset", "--unset-all", "--replace-all", "--edit", "-e", "--rename-section", "--remove-section"})
CONFIG_WRITE_WORDS = frozenset({"set", "unset", "edit", "rename-section", "remove-section"})
#: `git branch` の読む旗 (= 一覧と今の枝の名前だけを出す)
BRANCH_OPTIONS = frozenset({
    "-a", "--all", "-r", "--remotes", "-l", "--list", "--show-current", "-v", "--verbose", "--contains", "--no-contains",
    "--merged", "--no-merged", "--points-at", "--column", "--no-column", "--color", "--no-color", "--omit-empty", "-i",
    "--ignore-case", "--sort", "--format", "--abbrev", "--no-abbrev",
})
#: 手元の枝と origin の跡 (= `-r`) を消す旗 (= 取り出している code は変わらない。 今取り出している枝は git が自分で断る)
BRANCH_DELETE_OPTIONS = frozenset({"-d", "-D", "--delete", "-f", "--force", "-r", "--remotes"})
BRANCH_DELETE_MODES = frozenset({"-d", "-D", "--delete"})
#: この旗が在る時だけ、 `git branch` の引数の語は枝を作る名前でなく絞りの語
BRANCH_LIST_MODES = frozenset({"-l", "--list", "--contains", "--no-contains", "--merged", "--no-merged", "--points-at"})
#: この旗が在る時だけ、 `git tag` の引数の語は作る版の名前でなく絞りの語
TAG_LIST_MODES = frozenset({"-l", "--list", "-n", "--contains", "--no-contains", "--merged", "--no-merged", "--points-at"})
#: 版の名前を消す旗 (= 取り出している code は変わらない)
TAG_DELETE_OPTIONS = frozenset({"-d", "--delete"})
#: `git tag` の読む旗 (= 版の一覧だけを出す)
TAG_OPTIONS = TAG_LIST_MODES | {
    "--sort", "--format", "--column", "--no-column", "--color", "--no-color", "--omit-empty", "-i", "--ignore-case",
}
#: `git archive` の旗のうち、 写しを標準出力へ出すだけの物 (= file へ書く `--output` と、 よその機械で走らせる `--remote`・`--exec` は無い)
ARCHIVE_OPTIONS = frozenset({
    "--format", "--prefix", "--add-file", "--add-virtual-file", "--mtime", "--worktree-attributes", "-l", "--list", "-v", "--verbose",
    *(f"-{level}" for level in range(10)),
})


@dataclass(frozen=True)
class Stopped:
    """止めた 1 件: 当たった clone (= 宣言の書き方) と、 止めた git の形 (`git pull` など)。"""

    clone: str
    form: str


def judge(command: str, cwd: str, clones: list[str], canonical: Callable[[str], str] = os.path.realpath) -> Stopped | None:
    """命令の中の git の呼びが、 clone の中で一覧に無い副命令なら、 最初の 1 件を返す (= 通す時は None)。"""
    if not clones:
        return None
    roots = [(clone, canonical(clone)) for clone in clones]
    found, _ = _scan(command, cwd, {}, roots, canonical, 0)
    return found


def _scan(text: str, cwd: str | None, variables: Variables, roots: list[tuple[str, str]], canonical: Callable[[str], str], depth: int) -> tuple[Stopped | None, str | None]:
    """命令の文字列を読み、 止める形と、 読み終えた後の作業の folder (= 解けない時は None) を返す。"""
    if depth > MAX_DEPTH:
        return None, cwd
    outer, bodies = extract_substitutions(without_text(text))
    return _scan_script(outer, bodies, cwd, variables, roots, canonical, depth)


def _scan_script(outer: str, bodies: list[str], cwd: str | None, variables: Variables, roots: list[tuple[str, str]], canonical: Callable[[str], str], depth: int) -> tuple[Stopped | None, str | None]:
    """置き換えを印にした 1 つの命令の並びを、 段の順に読む (= `cd` で作業の folder が、 代入で変数の表が進む)。

    括弧の中は作業の folder と表の写しで読み、 閉じたら外の物へ戻す。
    """
    enclosing: list[tuple[str | None, Variables]] = []
    for pipeline in pipelines(_marked(outer)):
        for stage in pipeline:
            for part in _parts(stage):
                if part == GROUP_OPEN:
                    enclosing.append((cwd, variables))
                    variables = dict(variables)
                elif part == GROUP_CLOSE:
                    # `case` の `a)` は、 開きの無い閉じ
                    if enclosing:
                        cwd, variables = enclosing.pop()
                else:
                    found, cwd = _scan_command(part, bodies, cwd, variables, roots, canonical, depth)
                    if found:
                        return found, cwd
    return None, cwd


def _scan_command(words: list[str], bodies: list[str], cwd: str | None, variables: Variables, roots: list[tuple[str, str]], canonical: Callable[[str], str], depth: int) -> tuple[Stopped | None, str | None]:
    """命令 1 つを読み、 止める形と、 その後の作業の folder を返す (= 代入は `variables` へ書く)。

    置き換えと `sh -c` の中の代入は外へ残らないので表の写しを渡し、 `eval` は同じ表を渡す。
    """
    for body in _marker_bodies(words, bodies):
        found, _ = _scan_script(body, bodies, cwd, dict(variables), roots, canonical, depth + 1)
        if found:
            return found, cwd
    words = [word for word in words if not word.startswith(REDIRECT_MARK)]
    name, args, _ = resolve(words)
    script = inner_script(name, args)
    if script:
        found, _ = _scan(script, cwd, variables if name == "eval" else dict(variables), roots, canonical, depth + 1)
        if found:
            return found, cwd
    found = None
    if name in CD_COMMANDS:
        cwd = _after_cd([_filled(word, variables, cwd) for word in args], cwd)
    elif name == "popd":
        cwd = None
    elif name == GIT:
        filled_words = [_filled(word, variables, cwd) for word in words]
        filled_args = [_filled(word, variables, cwd) for word in args]
        found = _judge_git(filled_words, filled_args, cwd, roots, canonical)
    _remember(words, variables, cwd)
    return found, cwd


def _marked(text: str) -> str:
    """引用符の外の向け先と括弧に印を付けた命令 (= 配列と算術は解けない値の印にする)。"""
    def marked(match: re.Match[str]) -> str:
        if match["quoted"] is not None:
            return match.group(0)
        if match["open"] is not None:
            return f" {GROUP_OPEN} "
        if match["close"] is not None:
            return f" {GROUP_CLOSE} "
        if match["empty"] is not None:
            return "()"
        if match["redirect"] is not None:
            return f" {REDIRECT_MARK}"
        unsolved = "=" + SUBSTITUTION_MARK if match["array"] is not None else SUBSTITUTION_MARK
        # 中の置き換えの印は、 読むために残す
        return unsolved + "".join(found.group(0) for found in MARKER.finditer(match.group(0)))

    return SYNTAX.sub(marked, text)


def _parts(stage: list[str]) -> Iterator[str | list[str]]:
    """段の字句を、 括弧の印と、 その間の命令の字句に分けて順に返す。"""
    words: list[str] = []
    for word in stage:
        if word not in (GROUP_OPEN, GROUP_CLOSE):
            words.append(word)
            continue
        if words:
            yield words
        yield word
        words = []
    if words:
        yield words


def _filled(word: str, variables: Variables, cwd: str | None) -> str:
    """命令の中で置いた変数を埋めた語。

    命令が置いていない変数は字のまま残し、 `_join` が環境から解く。
    値が解けない変数も字のまま残し (= `$` が残るので path は解けない)、 同じ名前が環境にも在る時だけ、 環境の値が入らないよう解けない印にする。
    """
    def value(match: re.Match[str]) -> str:
        name = match[1] or match[2]
        if name in variables:
            known = variables[name]
            if known is not None:
                return known
            return SUBSTITUTION_MARK if name in os.environ else match[0]
        if name == "PWD":
            return cwd or SUBSTITUTION_MARK
        return match[0]

    return VARIABLE.sub(value, word)


def _statement(words: list[str]) -> list[str]:
    """命令の字句から、 頭の shell の語・`{`・関数の定義の名前を落とした並び。"""
    for index, word in enumerate(words):
        head = word.lstrip("{")
        if head and head not in SKIPPED_HEADS and not head.endswith("()"):
            return [head, *words[index + 1:]]
    return []


def _remember(command: list[str], variables: Variables, cwd: str | None) -> None:
    """命令が shell の変数を置き直すなら、 表へ書く (= 命令の頭に付けた `NAME=値 命令` はその命令だけの環境なので残さない)。"""
    words = _statement(command)
    head = next((index for index, word in enumerate(words) if not ASSIGNED.fullmatch(word)), None)
    if head is None:
        for word in words:
            _assign(word, variables, cwd)
        return
    name, rest = words[head], words[head + 1:]
    if name in DECLARERS:
        for word in rest:
            if ASSIGNED.fullmatch(word):
                _assign(word, variables, cwd)
            elif name in EMPTY_DECLARERS and VARIABLE_NAME.fullmatch(word):
                variables[word] = None
    elif name in NAME_TAKERS:
        variables.update({word: None for word in rest if VARIABLE_NAME.fullmatch(word)})
    elif name in LOOPS and rest:
        variables[rest[0]] = None
    elif name == "printf" and len(rest) > 1 and rest[0] == "-v":
        variables[rest[1]] = None


def _assign(word: str, variables: Variables, cwd: str | None) -> None:
    """代入の語 1 つを表へ書く (= 後ろへ足す `+=`・解けない値は None)。"""
    name, appended, value = ASSIGNED.fullmatch(word).groups()
    path = os.path.expandvars(os.path.expanduser(_filled(value, variables, cwd)))
    unsolved = appended or "$" in path or SUBSTITUTION_MARK in path
    variables[name] = None if unsolved else path


def _marker_bodies(words: list[str], bodies: list[str]) -> list[str]:
    """字句の中の置き換えの印が指す中身。"""
    return [bodies[int(number)] for word in words for number in MARKER.findall(word) if int(number) < len(bodies)]


def _after_cd(args: list[str], cwd: str | None) -> str | None:
    """`cd`・`pushd` の後の作業の folder (= `cd -` は変えず、 解けない path は None)。"""
    positional = [word for word in args if not word.startswith("-") or word == "-"]
    if not positional:
        return os.path.expanduser("~")
    if positional[0] == "-":
        return cwd
    return _join(cwd, positional[0])


def _join(base: str | None, word: str) -> str | None:
    """`base` から見た `word` の path (= `~` と環境変数を解く。 解けない物と、 起点が要るのに無い時は None)。"""
    path = os.path.expandvars(os.path.expanduser(word))
    if "$" in path or SUBSTITUTION_MARK in path:
        return None
    if base is None and not os.path.isabs(path):
        return None
    return os.path.normpath(os.path.join(base or "", path))


def _option_value(args: list[str], index: int, name: str) -> tuple[str | None, int]:
    """`<name> <値>` か `<name>=<値>` の形なら、 その値と次の位置 (= 違えば値は None で位置はそのまま)。"""
    word = args[index]
    if word == name:
        return (args[index + 1] if index + 1 < len(args) else None), index + 2
    if word.startswith(name + "="):
        return word[len(name) + 1:], index + 1
    return None, index


def _env_paths(stage: list[str]) -> tuple[str | None, str | None]:
    """`git` の語より前の `GIT_DIR=`・`GIT_WORK_TREE=` の値。"""
    git_dir = work_tree = None
    for word in stage:
        if os.path.basename(word) == GIT:
            break
        if word.startswith(GIT_DIR_VARIABLE):
            git_dir = word[len(GIT_DIR_VARIABLE):]
        elif word.startswith(WORK_TREE_VARIABLE):
            work_tree = word[len(WORK_TREE_VARIABLE):]
    return git_dir, work_tree


def _judge_git(stage: list[str], args: list[str], cwd: str | None, roots: list[tuple[str, str]], canonical: Callable[[str], str]) -> Stopped | None:
    """git の呼び 1 つが、 clone の中で一覧に無い副命令なら止める。"""
    here = cwd
    git_dir, work_tree = _env_paths(stage)
    index = 0
    while index < len(args) and args[index].startswith("-"):
        word = args[index]
        if word == "-C" and index + 1 < len(args):
            here = _join(here, args[index + 1])
            index += 2
            continue
        value, after = _option_value(args, index, GIT_DIR_OPTION)
        if after != index:
            git_dir, index = value or git_dir, after
            continue
        value, after = _option_value(args, index, WORK_TREE_OPTION)
        if after != index:
            work_tree, index = value or work_tree, after
            continue
        index += 2 if word in GIT_VALUE_OPTIONS else 1
    if index >= len(args):
        return None
    subcommand, rest = args[index], args[index + 1:]
    if is_allowed(subcommand, rest):
        return None
    places = [here, _join(here, git_dir) if git_dir else None, _join(here, work_tree) if work_tree else None]
    for shown, root in roots:
        if any(place is not None and _within(root, place, canonical) for place in places):
            return Stopped(shown, f"{GIT} {subcommand}")
    return None


def _within(root: str, path: str, canonical: Callable[[str], str]) -> bool:
    """`path` が clone の根 `root` そのものか、 その下か (= `<root>.worktrees/` の様な兄弟は外)。"""
    real = canonical(path)
    return real == root or real.startswith(root.rstrip(os.sep) + os.sep)


def is_allowed(subcommand: str, args: list[str]) -> bool:
    """この副命令と引数が、 clone の中でも打ってよい形か (= 読むだけの物と、 本線の checkout を変えない物)。"""
    if subcommand in READ_SUBCOMMANDS:
        return True
    rule = _RULES.get(subcommand)
    return rule(args) if rule else False


def _split(args: list[str]) -> tuple[list[str], list[str]]:
    """引数を旗と、 旗でない語に分ける (= `--` より後は全部語)。"""
    options: list[str] = []
    words: list[str] = []
    ended = False
    for arg in args:
        if ended or not arg.startswith("-") or arg == "-":
            words.append(arg)
        elif arg == "--":
            ended = True
        else:
            options.append(arg)
    return options, words


def _reflog_allowed(args: list[str]) -> bool:
    """`git reflog` が記録を書き換えない形か (= `expire`・`delete` 以外)。"""
    _, words = _split(args)
    return not words or words[0] not in REFLOG_WRITES


def _update_ref_allowed(args: list[str]) -> bool:
    """`git update-ref` が origin の跡を 1 つ消すだけの形か (= `-d refs/remotes/<名前>` と、 あれば古い値)。"""
    options, words = _split(args)
    return options == ["-d"] and len(words) in (1, 2) and words[0].startswith(TRACKING_REF_PREFIX)


def _remote_allowed(args: list[str]) -> bool:
    """`git remote` が `-v`・`show`・`get-url` だけの形か。"""
    options, words = _split(args)
    if not words:
        return set(options) <= REMOTE_READ_OPTIONS
    return words[0] in REMOTE_READS


def _config_allowed(args: list[str]) -> bool:
    """`git config` が読む形か (= `--get` の類・`--list`・`get`・`list`・語 1 つだけの `git config <key>`)。"""
    options, words = _split(args)
    if set(options) & CONFIG_WRITE_OPTIONS or (words and words[0] in CONFIG_WRITE_WORDS):
        return False
    if set(options) & CONFIG_READ_OPTIONS or (words and words[0] in CONFIG_READ_WORDS):
        return True
    return len(words) == 1


def _branch_allowed(args: list[str]) -> bool:
    """`git branch` が一覧と今の枝だけを出す形か (= 引数なし・`-a`・`-r`・`--list`・`--show-current`・`--contains` の類)、
    手元の枝か origin の跡を消すだけの形か (= `-d`・`-D`・`--delete`。 跡は `-r` を添える。 今取り出している枝は git が断るので、 取り出している code は変わらない)。"""
    options, words = _split(args)
    names: set[str] = set()
    for option in options:
        # `-Dr` は、 1 字の旗を続けて書いた形
        if option.startswith("--") or len(option) <= 2:
            names.add(option.split("=", 1)[0])
        else:
            names.update(f"-{letter}" for letter in option[1:])
    if names & BRANCH_DELETE_MODES:
        return names <= BRANCH_DELETE_OPTIONS and bool(words)
    return names <= BRANCH_OPTIONS and (not words or bool(names & BRANCH_LIST_MODES))


def _tag_allowed(args: list[str]) -> bool:
    """`git tag` が版の一覧だけを出す形か (= 引数なし・`-l`・`--sort`・`--contains` の類)、 版の名前を消すだけの形か (= `-d`・`--delete`)。

    一覧と消す旗の無い語は、 作る版の名前。
    """
    options, words = _split(args)
    # `-n5` は、 `-n` に行の数を付けた形
    names = {"-n" if option.startswith("-n") and option[2:].isdigit() else option.split("=", 1)[0] for option in options}
    if names & TAG_DELETE_OPTIONS:
        return names <= TAG_DELETE_OPTIONS and bool(words)
    return names <= TAG_OPTIONS and (not words or bool(names & TAG_LIST_MODES))


def _archive_allowed(args: list[str]) -> bool:
    """`git archive` が写しを標準出力へ出すだけの形か。"""
    options, _ = _split(args)
    return {option.split("=", 1)[0] for option in options} <= ARCHIVE_OPTIONS


def _worktree_allowed(args: list[str]) -> bool:
    """`git worktree` が `add`・`list`・`prune`・`remove` か (= 子に渡す worktree はこの clone から切る)。"""
    _, words = _split(args)
    return bool(words) and words[0] in WORKTREE_ALLOWED


def _stash_allowed(args: list[str]) -> bool:
    """`git stash` が `list` か。"""
    _, words = _split(args)
    return bool(words) and words[0] in STASH_READS


_RULES: dict[str, Callable[[list[str]], bool]] = {
    "reflog": _reflog_allowed,
    "update-ref": _update_ref_allowed,
    "remote": _remote_allowed,
    "config": _config_allowed,
    "branch": _branch_allowed,
    "tag": _tag_allowed,
    "archive": _archive_allowed,
    "worktree": _worktree_allowed,
    "stash": _stash_allowed,
}
