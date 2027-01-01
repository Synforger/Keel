#!/usr/bin/env python3
"""操作者の発話が答えだけを求めるかと、 手を止めろと言うかと、 道具の呼びが書く手かを判定する部品。 file にも状態にも触らない。

呼ぶのは `hooks/answer_only_mark.py` (発話の判定)・`hooks/answer_only_gate.py` (道具の判定)・`hooks/ready_units_gate.py` (答えだけを求める turn か)・
`lib/loop_order.py` (操作者が打った文)。
書く手を止めるのは `HOLDING` の語が在る発話の後だけで、 次の操作者の発話まで続く。 ほかの語と記号だけの発話は、 手を止めない。
発話が答えだけを求めるのは、 操作者が打った文に次のどれかが 1 つでも在る時 (`STOP_SIGNS`)。 同じ文に頼み (進めて・入れて の類) が在っても答えだけにする。
- 疑問形の記号 (`？` か `?`)。 URL の中の `?` は数えないが、 URL の末尾に付いた `?` は数える
- 分からないと言う語 (`CONFUSED`: 意味わからん・わけわからん・わからん・わからない・わかんない・意味不明・なんで進むんだ の類)。 頼み方の「分からないように」「わからんかったら」と、 進まない事を問う「なんで進まない」は数えない
- 手を止めると言い切る語 (`HOLDING`: 何もせず・何もしないで・保留・待って・声をかけるまで待・動くな・勝手に送るな・止まれ)。 操作者自身が待っている形と順を言う形 (待ってます・待ってる・待っています・待ってた・待ってん・待ってから) は数えない。 条件の付いた「止まれ」(まで・たら・なら・時は の後ろ) と「止まれば」の類も数えない。 終えた後に待つ頼みの「完成したら待ってて」の類 (`CONDITIONAL_WAIT`) も数えない。 「止めろ」「やめろ」「止まって」「ストップ」は物を止める頼みにも使うので、 発話の全部がその語だけの時 (`HALT_ALONE`) に限って数える
- 答えを先にと順を指す語 (まず答え・まずは答え・先に答え・答えてまず・答えを先に の類)
例外は 1 つ。 当たったのが疑問形の記号だけで、 同じ文に止まらずにやれと言い切る語 (`KEEP_GOING`: 全部やれ・止まるな・途中で止まるのを直せ の類) が在れば、 答えだけにしない。
止まった事を叱る「なんで毎回止まるの？？全部やれって言ったよな」で答えだけにすると、 叱られた事をもう 1 度する。 「なんで止まるの？」だけの文は、 物の不具合の問いと見分けられないので答えだけにする。
どれも無ければ、 「答えて」「どう思う」「確認して」の類が在っても、 記号の無い問いの形でも、 答えだけにしない。
操作者の言葉の読み (= 別のタブの連絡・client の封筒・貼り付けた中身は数えず、 Deck の画面から書いた言葉は数える) は `operator_words.prompt_words` が持つ。
書く手は次の物。
- file を書く道具 (`WRITING_TOOLS`)
- 書く Bash (削除・移動・コピー・リダイレクト・sed -i・git と tabs と gh の書き込み)
- 命令の文に見えている python の書き込み (-c の引数と、 python に渡す heredoc の中身を構文で読む)
- `tabs deck` の、 読む語の一覧に無い語の全部
- ブラウザで押す・打つ・送る操作と、 名前が読む語でない mcp の道具 (図を見せる `MCP_SHOWS` は答えを見せる手なので通す)
読む Bash (ls・cat・grep・git の log と status と diff・tabs の一覧)・別のタブに訊く `tabs send`・読む道具は止めない。 script の file の中の書き込みは見えないので通す。
`tabs send` の本文は file を書かずに標準入力から渡す (`tabs send <宛先> /dev/stdin <<'EOF'`)。 本文の file を書く手は止めるので、 止める理由の文がこの形を名指す。
`hooks/startup_reads.py` の「書く手」は起動の区切りを決める狭い定義で、 ここでは止める側の広い定義を別に持つ。
試験は tests/test-answer-only-gate.sh。
"""

from __future__ import annotations

import re
from pathlib import Path

from shell_segments import SHELL_TEXT, segments, without_text

TYPE_CHECKING = False  # 型の検査だけが真と読む名前: `typing` の読み込みを省く
if TYPE_CHECKING:
    import ast  # 実行では使う関数の中で読む: 印の無い呼びもこの部品を読むので、 読み込みを伸ばさない

# 発話の語の正規表現は文字で持ち、 使う時に組み立てる: 道具の前の hook もこの部品を読むので、 読み込みを伸ばさない
CONFUSED = (
    r"(?:(?:意味(?:が|も|は)?(?:全然|まったく|よく)?|(?:わけ|訳)(?:が|も)?)?"
    r"(?:わか|分か|解か|判か)(?:らん(?!かったら)|らない|んない)(?!ように)"
    r"|意味不明"
    r"|(?:なんで|何で|なぜ|何故)[^。、\n]{0,10}?進(?:む|んで(?!い?な)|んだ|める|めて(?!い?な|くれ|ほし|欲し|もら)|めた))"
)
HOLDING = (r"何もせず|何もしないで|保留|待って(?![まるいたかん])|声をかけるまで待"
           r"|動くな(?![らんどりのぁあ])|勝手に送るな(?![らんど])|止まれ(?![ばるなそずまてた])")
# 「止めろ」「やめろ」は物を止める頼みにも使うので、 発話の全部がこの語と勢いの語だけの時に限って、 手を止めろと読む
HALT_ALONE = (r"\s*(?:(?:おい|お前|ちょ|ちょっと|もう|いい加減|いいから|はよ|早く|はやく|今すぐ|すぐ|一回|まじで|マジで|ほんまに|本当に|全部|勝手に動くの)[、。,.\s]*)*"
              r"(?:(?:止|と)めろ|やめろ|(?:止|と)めて|やめて|止まって|ストップ)(?:くれ|ください|よ|や|って|まじで|マジで)*[。、！!\s]*")
# 条件の付いた「止まれ」は仕事の区切り方の指示なので、 判定の前に落とす。 「直さないなら」の形は条件でなく叱る言い方
CONDITIONAL_HALT = r"(?:まで|たら|だら|(?<!ない)なら|時は|ときは|場合は)[^。、！？!?\s]{0,6}?止まれ"
# 「〜したら待ってて」は、 終えた後に待つ頼みなので、 同じく判定の前に落とす。 今止めろと言う「だったら・そしたら・よかったら・できたら待って」は残し、
# 「できたら」は「待ってて」が続く時だけ終えた後と読む
CONDITIONAL_WAIT = (r"(?:(?<!だっ)(?<!そし)(?<!かっ)(?<!でき)(?<!出来)たら|(?:でき|出来)たら(?=[^。！？!?\n]{0,12}?待ってて)|(?<!な)だら|次第)"
                    r"[、,]?\s*[^。、！？!?\s]{0,12}?待って")
STOP_SIGNS = "[?？]|(?:まず|先に)は?答え|答え(?:て|ろ)?まず|答えを(?:まず|先に)|" + HOLDING + "|" + CONFUSED
# 止まらずにやれと言い切る語。 「全部やれって言ったら何%？」の仮の話と「全部やれる？」は入れない
KEEP_GOING = (r"全部やれ(?:[よやっ]?(?=[。、！!\s]|\Z)|よ|って(?:言|い)っ(?:た(?!ら)|て))|止ま(?:る|ん)な(?![らんど])"
              r"|止まらず(?:に)?(?:全部)?(?:やれ|やって|進めろ|進めて)|直せ[^。\n]{0,8}途中で止まる|途中で止まるの[^。\n]{0,6}(?:直せ|やめろ)")
# URL の中の ? はクエリで問いではないので、 判定の前に URL を落とす。 末尾の ? はクエリでないので残し、 空白なしで続く日本語は URL に含めない
URL = re.compile(r"https?://[!-~]*(?<!\?)")

WRITING_TOOLS = frozenset({
    "Edit", "Write", "NotebookEdit", "CronCreate", "CronDelete", "RemoteTrigger",
    "SendToProject", "SendToProjectContext", "EnterWorktree", "ExitWorktree",
})
WRAPPERS = frozenset({"env", "command", "exec", "nohup", "time", "sudo", "xargs", "timeout", "nice", "builtin"})
SHELL_WRITERS = frozenset({"rm", "mv", "cp", "mkdir", "rmdir", "touch", "tee", "ln", "chmod", "chown", "install",
                           "truncate", "unlink", "rsync"})
IN_PLACE_EDITORS = frozenset({"sed", "perl"})
GIT_WRITES = frozenset({"add", "commit", "push", "pull", "merge", "rebase", "checkout", "switch", "restore", "reset",
                        "stash", "cherry-pick", "revert", "clean", "rm", "mv", "apply", "am"})
GIT_WORKTREE_WRITES = frozenset({"add", "remove", "move", "prune", "lock", "unlock", "repair"})
GIT_OPTIONS_WITH_VALUE = frozenset({"-C", "-c", "--git-dir", "--work-tree", "--namespace"})
# `tabs send` は入れない: 別のタブに訊くのは答えを集める手で、 file も状態も変えないため。 頼みを残す Deck の書き込みは止める
TABS_WRITES = frozenset({"new", "close", "rename", "sleep", "rollover", "report", "open"})
# Deck は読む語を並べ、 ほかの語は書く手にする: 語が増えた時に素通りしないため
DECK_READS = frozenset({"mine", "review", "show", "record", "totals", "list", "order", "books", "proposals", "outlook"})
DECK_READS_WHEN_BARE = frozenset({"labels", "milestone"})  # 下の語が付くと書く
DECK_OPTIONS_WITH_VALUE = frozenset({"--book", "--state", "--assignee", "--level", "--parent", "--label"})
HELP_OPTIONS = frozenset({"--help", "-h"})
GH_WRITES = {
    "pr": frozenset({"create", "merge", "close", "edit", "comment", "review", "ready", "reopen"}),
    "issue": frozenset({"create", "comment", "edit", "close", "reopen"}),
    "release": frozenset({"create", "edit", "delete"}),
}
PYTHON = re.compile(r"python(?:\d+(?:\.\d+)?)?")
PATH_WRITERS = frozenset({"write_text", "write_bytes", "unlink", "rmdir", "mkdir", "touch", "symlink_to", "hardlink_to"})
# 引数が 1 つの時だけ file を動かす: 文字列の replace は 2 つ、 表の道具の rename は keyword で打つ
PATH_MOVERS = frozenset({"rename", "replace"})
MODULE_WRITERS = {
    "os": frozenset({"remove", "unlink", "rename", "renames", "replace", "rmdir", "removedirs", "mkdir", "makedirs", "symlink",
                     "link", "truncate"}),
    "shutil": frozenset({"copy", "copy2", "copyfile", "copytree", "move", "rmtree", "make_archive", "unpack_archive",
                         "copymode", "copystat", "chown"}),
}
MODULES_OPENING_A_PATH = frozenset({"io", "codecs", "gzip", "bz2", "lzma", "tarfile", "builtins"})  # open(path, mode) の形
OPEN_MODE = re.compile(r"[rwaxbtU+]{1,4}(?::\w*)?")
OS_WRITE_FLAGS = frozenset({"O_WRONLY", "O_RDWR", "O_CREAT", "O_TRUNC", "O_APPEND"})
MCP_SHOWS = frozenset({"mcp__easel__chart"})  # 図を見せる: 答えを返す手
CHROME = "mcp__claude-in-chrome__"
CHROME_LOOKS = frozenset({
    "read_page", "get_page_text", "find", "navigate", "tabs_context_mcp", "tabs_create_mcp", "read_console_messages",
    "read_network_requests", "resize_window", "list_connected_browsers", "select_browser", "switch_browser", "shortcuts_list",
})
CHROME_LOOKING_ACTIONS = frozenset({"screenshot", "scroll", "scroll_to", "zoom", "wait", "hover"})  # `computer` の action
MCP_READ_VERBS = frozenset({"get", "list", "read", "search", "query", "find", "guide", "fetch", "view", "show", "describe",
                            "lookup", "download", "screenshot", "zoom"})
NAME_WORD = re.compile(r"[A-Z]?[a-z]+|[A-Z]+(?![a-z])|\d+")
ASSIGNMENT = re.compile(r"[A-Za-z_]\w*=")
REDIRECTION = re.compile(r"(?:\d*|&)>>?(.*)\Z", re.DOTALL)


def operator_text(prompt: str) -> str:
    """操作者が打った文。 無ければ空。"""
    from operator_words import prompt_words  # noqa: PLC0415  道具の前の hook もこの部品を読むので、 使う時に読む

    return prompt_words(prompt) or ""


def answer_only_words(prompt: str) -> list[str]:
    """答えだけを求める発話なら、 当たった記号と語を、 原文のまま出た順に重ねず返す。 そうでなければ空。"""
    said = operator_text(prompt)
    if re.fullmatch(HALT_ALONE, re.sub(r"\A\s*\[(?:voice|aloud)\]", "", said)):
        return [re.sub(r"\A\s*\[(?:voice|aloud)\]", "", said).strip()]
    text = re.sub(f"{CONDITIONAL_HALT}|{CONDITIONAL_WAIT}", " ", URL.sub(" ", said))
    words = list(dict.fromkeys(re.findall(STOP_SIGNS, text)))
    if all(word in "?？" for word in words) and re.search(KEEP_GOING, text):
        return []
    return words


def holding_words(words: list[str]) -> list[str]:
    """当たった語のうち、 手を止めろと言う語 (= 次の操作者の発話まで書く手を止める物)。"""
    return [word for word in words if re.fullmatch(HOLDING, word) or re.fullmatch(HALT_ALONE, word)]


def _unwrapped(words: list[str]) -> list[str]:
    """先頭の変数の代入と包みの命令 (env・timeout・xargs など) と、 その旗を外した語の並び。"""
    rest = list(words)
    while rest:
        if ASSIGNMENT.match(rest[0]):
            rest.pop(0)
        elif Path(rest[0]).name in WRAPPERS:
            rest.pop(0)
            while rest and (rest[0].startswith("-") or ASSIGNMENT.match(rest[0]) or rest[0].isdigit()):
                rest.pop(0)
        else:
            break
    return rest


def _git_arguments(words: list[str]) -> list[str]:
    """`git` の後ろから、 全体の旗 (-C <path>・-c <key=value>・--no-pager) を外した語の並び。"""
    rest = words[1:]
    while rest and rest[0].startswith("-"):
        rest = rest[2:] if rest[0] in GIT_OPTIONS_WITH_VALUE else rest[1:]
    return rest


def _redirects_to_file(words: list[str]) -> bool:
    """段のどこかが file への向け先 (`>f`・`>> f`・`&>f`) か。 `2>&1` と `/dev/null` は除く。"""
    for index, word in enumerate(words):
        found = REDIRECTION.match(word)
        if found is None or found.group(1).startswith("&"):
            continue
        target = found.group(1) or (words[index + 1] if index + 1 < len(words) else "")
        if target and target != "/dev/null":
            return True
    return False


def _positionals(words: list[str]) -> list[str]:
    """旗と旗の値と向け先を外した語の並び。"""
    found: list[str] = []
    is_value = False
    for word in words:
        if is_value:
            is_value = False
            continue
        redirection = REDIRECTION.match(word)
        if redirection is not None or word == "<":
            is_value = redirection is None or not redirection.group(1)
        elif word.startswith("-"):
            is_value = word in DECK_OPTIONS_WITH_VALUE
        else:
            found.append(word)
    return found


def _deck_writes(words: list[str]) -> bool:
    """`tabs deck` の後ろの語 (= 旗を外した物) が書く手か。"""
    if not words or words[0] in DECK_READS:
        return False
    verb, rest = words[0], words[1:]
    if verb in DECK_READS_WHEN_BARE:
        return bool(rest)
    if verb == "notice":
        return rest[:1] != ["list"]
    if verb == "calendar":
        return not (rest and rest[0][:1].isdigit())  # `calendar <from> <to>` は読む
    return True


def _writes(words: list[str]) -> bool:
    """区切りで割った 1 命令が書く手か。"""
    command = _unwrapped(words)
    if not command:
        return False
    program, arguments = Path(command[0]).name, command[1:]
    if program in SHELL_WRITERS:
        return True
    if program in IN_PLACE_EDITORS:
        return any(word == "--in-place" or (word.startswith("-") and not word.startswith("--") and "i" in word)
                   for word in arguments)
    if program == "git":
        sub = _git_arguments(command)
        return bool(sub) and (sub[0] in GIT_WRITES or (sub[0] == "worktree" and sub[1:2] != [] and sub[1] in GIT_WORKTREE_WRITES))
    if program == "tabs":
        sub = _positionals(arguments)
        if sub[:1] == ["deck"]:
            return not HELP_OPTIONS.intersection(arguments) and _deck_writes(sub[1:])
        return bool(sub) and sub[0] in TABS_WRITES
    if program == "gh":
        return len(arguments) > 1 and arguments[1] in GH_WRITES.get(arguments[0], frozenset())
    return False


def _is_python(word: str) -> bool:
    return PYTHON.fullmatch(Path(word).name) is not None


def _inline_code(words: list[str]) -> str:
    """段の中の python の -c の引数 (= 無ければ空)。"""
    start = next((index for index, word in enumerate(words) if _is_python(word)), None)
    if start is None:
        return ""
    rest = words[start + 1:]
    while rest and rest[0].startswith("-") and not rest[0].startswith("--") and len(rest[0]) > 1:
        option = rest.pop(0)
        if option.startswith(("-W", "-X")):
            rest = rest[1:] if len(option) == 2 else rest
        elif option.startswith("-m"):
            break
        elif "c" in option:
            return option.partition("c")[2] or (rest[0] if rest else "")
    return ""


def _python_sources(command: str) -> list[str]:
    """命令の文に見えている python の本文 (= -c の引数と、 python の居る行が開く heredoc の中身)。"""
    sources = [code for words in segments(without_text(command)) if (code := _inline_code(words))]
    for found in SHELL_TEXT.finditer(command):
        if found["end"] is None:
            continue
        opener = command[command.rfind("\n", 0, found.start()) + 1:found.start()] + found["rest"]
        if any(_is_python(word) for words in segments(opener) for word in words):
            body = "\n".join(found.group(0).split("\n")[1:-1])
            sources.append(re.sub(r"(?m)^\t+", "", body) if found.group(0).startswith("<<-") else body)
    return sources


def _opens_for_writing(call: ast.Call, mode_position: int) -> bool:
    """`open` の呼びが書く形か (= mode が文字の定数で w・a・x・+ を含む)。 読めない mode は読む手。"""
    import ast  # noqa: PLC0415

    mode = next((keyword.value for keyword in call.keywords if keyword.arg == "mode"),
                call.args[mode_position] if len(call.args) > mode_position else None)
    if not (isinstance(mode, ast.Constant) and isinstance(mode.value, str) and OPEN_MODE.fullmatch(mode.value)):
        return False
    target = call.args[0] if mode_position and call.args else None
    if isinstance(target, ast.Constant) and target.value == "/dev/null":
        return False
    return any(letter in mode.value.partition(":")[0] for letter in "wax+")


def _call_writes(call: ast.Call, imported: dict[str, str]) -> bool:
    """python の呼び 1 つが file を書くか。 `imported` は import で付いた名前と、 元の名前 (module か `module.名前`)。"""
    import ast  # noqa: PLC0415

    called = call.func
    if isinstance(called, ast.Name):
        module, _, name = imported.get(called.id, called.id).rpartition(".")
        if module:
            return name in MODULE_WRITERS.get(module, frozenset())
        return called.id == "open" and _opens_for_writing(call, 1)
    if not isinstance(called, ast.Attribute):
        return False
    owner = imported.get(called.value.id, called.value.id) if isinstance(called.value, ast.Name) else ""
    name = called.attr
    if name == "open":
        if owner == "os":
            return any(isinstance(node, ast.Attribute) and node.attr in OS_WRITE_FLAGS
                       for argument in call.args for node in ast.walk(argument))
        return _opens_for_writing(call, 1 if owner in MODULES_OPENING_A_PATH else 0)
    if owner in MODULE_WRITERS:
        return name in MODULE_WRITERS[owner]
    return name in PATH_WRITERS or (name in PATH_MOVERS and len(call.args) == 1 and not call.keywords)


def _python_writes(source: str) -> bool:
    """python の本文に file を書く呼びが在るか。 構文で読むので、 文字列と注釈の中の語は数えない。 読めない本文は通す。"""
    import ast  # noqa: PLC0415

    try:
        nodes = list(ast.walk(ast.parse(source)))
    except (SyntaxError, ValueError):
        return False
    imported: dict[str, str] = {}
    for node in nodes:
        if isinstance(node, ast.Import):
            imported.update({alias.asname: alias.name for alias in node.names if alias.asname})
        elif isinstance(node, ast.ImportFrom) and node.module in MODULE_WRITERS:
            imported.update({alias.asname or alias.name: f"{node.module}.{alias.name}" for alias in node.names})
    return any(_call_writes(node, imported) for node in nodes if isinstance(node, ast.Call))


def _chrome_writes(name: str, tool_input: object) -> bool:
    """ブラウザの道具 (= `CHROME` を外した名前) が、 押す・打つ・送る操作か。 知らない道具は書く手。"""
    arguments = tool_input if isinstance(tool_input, dict) else {}
    if name == "computer":
        return arguments.get("action") not in CHROME_LOOKING_ACTIONS
    if name == "browser_batch":
        actions = arguments.get("actions")
        return not isinstance(actions, list) or any(
            not isinstance(action, dict)
            or _chrome_writes(str(action.get("name") or "").removeprefix(CHROME), action.get("input"))
            for action in actions)
    return name not in CHROME_LOOKS


def _mcp_writes(tool_name: str, tool_input: dict) -> bool:
    """mcp の道具が書く手か。 ブラウザの道具と図を見せる道具のほかは、 名前の頭の語が読む語でなければ書く手。"""
    if tool_name in MCP_SHOWS:
        return False
    if tool_name.startswith(CHROME):
        return _chrome_writes(tool_name.removeprefix(CHROME), tool_input)
    _, server, name = (tool_name.split("__", 2) + ["", ""])[:3]
    server_words = {word.lower() for word in NAME_WORD.findall(server)}
    words = [word.lower() for word in NAME_WORD.findall(name)]
    # `slack_read_channel` のように名前が server の語で始まる物は、 その後ろの語で読む
    while words and words[0] in server_words and words[0] not in MCP_READ_VERBS:
        words.pop(0)
    return not words or words[0] not in MCP_READ_VERBS


def is_writing_call(tool_name: str, tool_input: dict) -> bool:
    """道具の呼び出しが書く手か。 割れない命令と読めない python の本文は読む手として通す。"""
    if tool_name in WRITING_TOOLS:
        return True
    if tool_name.startswith("mcp__"):
        return _mcp_writes(tool_name, tool_input)
    if tool_name != "Bash":
        return False
    command = str(tool_input.get("command") or "")
    if any(_writes(words) or _redirects_to_file(words) for words in segments(without_text(command))):
        return True
    return any(_python_writes(source) for source in _python_sources(command))


def refusal(words: list[str]) -> str:
    """止める理由の 1 行。 当たった語を原文のまま出し、 読む手は通る事と解き方を言う。"""
    quoted = "」「".join(words)
    return (f"操作者の発話「{quoted}」の後で、 次の発話がまだ無いので、 書く手 (Edit・Write・書く Bash と python・Deck の書き込み・"
            "ブラウザで押す打つ操作・外のサービスへの書き込み) を止めています。"
            " script の file の中の書き込みは見えないので通りますが、 同じく書く手です。"
            " 読む手と、 別のタブに訊く tabs send は通ります。 送る本文は file に書かず、"
            " `tabs send <宛先> /dev/stdin <<'EOF'` の後ろに書いて渡します。 操作者の次の発話で解けます。")
