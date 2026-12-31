#!/bin/bash
# 会話の記録の folder の引き方の test。
#   - lib/record_folders.py: 口座の folder が分かれている時は両方、 link で 1 つの実体なら link でない綴りを 1 つだけ返し、
#     `~/.claude-backup-…` (= 置き場を付け替えた時の控え) は返さない
#   - lib/usage_records.py: 口座どうしが 1 つの folder を分け合う時、 口座は応答の時刻に一番近い 7 日枠の行で決まり、
#     口座を移った会話は口座ごとに分かれ、 行の無い会話は folder の実体を持つ口座に付き、 控えの写しは数えない
#   - lib/session_transcript.py: 今の session の記録に控えを返さない
# 家は `${T}` の下の作り物 4 つ (apart = 分かれている、 shared = 分け合う、 other = link が既定の口座の側、 none = 記録なし)。
#
#   bash .tooling/tests/test-record-folders.sh [<試す lib の folder>]
set -uo pipefail

TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="${1:-$(cd "${TESTS}/../lib" && pwd)}"
T="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${T}"' EXIT
pass=0
fail=0
export AGENT_PLATFORM_ROOT="${T}/platform"
unset CLAUDE_CONFIG_DIR
FOLDER="-srv-agents-alpha"

same() { # <名前> <期待> <実際>
    if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  wanted: %s\n  got:    %s\n' "$1" "$2" "$3"; fi
}
answer() { # <file> <id> <秒> <出力 token>   (= 出力 100 万 token は 5$)
    mkdir -p "$(dirname "$1")"
    printf '{"type": "assistant", "timestamp": "1970-01-01T00:%02d:%02d+00:00", "message": {"id": "%s", "model": "m-test", "usage": {"output_tokens": %s}}}\n' \
        $(( $3 / 60 )) $(( $3 % 60 )) "$2" "$4" >> "$1"
}
folders() { # <家>
    python3 -c 'import pathlib, sys
sys.path.insert(0, sys.argv[1])
from record_folders import record_folders
home = pathlib.Path(sys.argv[2])
print(*(folder.relative_to(home) for folder in record_folders(home)))' "${LIB}" "$1"
}
uses() { # <家>
    HOME="$1" python3 - "${LIB}" <<'PY'
import sys, tomllib
sys.path.insert(0, sys.argv[1])
import usage_cost, usage_records
prices = usage_cost.price_table(tomllib.loads("[models.m-test]\ninput = 1.0\noutput = 5.0\ncache_read = 0.1\n"))
roots = {"personal": "~/.claude", "work": "~/.claude-work"}
found = usage_records.load_session_uses(0, prices, account_roots=roots)
print(" ".join(sorted(f"{item.session}:{item.account}:{item.answers}:{item.cost:.0f}" for item in found)))
PY
}
find_record() { # <家> <session id>
    python3 -c 'import pathlib, sys
sys.path.insert(0, sys.argv[1])
import session_transcript
print(session_transcript.find_transcript(pathlib.Path("/srv/agents/alpha"), pathlib.Path(sys.argv[2]), sys.argv[3])[0])' "${LIB}" "$1" "$2"
}

answer "${T}/apart/.claude/projects/${FOLDER}/s1.jsonl" a 60 1000000
answer "${T}/apart/.claude-work/projects/${FOLDER}/s2.jsonl" b 60 2000000
same "two separate folders are both read" ".claude/projects .claude-work/projects" "$(folders "${T}/apart")"
same "separate folders: the account is the root of the record" "s1:personal:1:5 s2:work:1:10" "$(uses "${T}/apart")"

answer "${T}/shared/.claude/projects/${FOLDER}/s1.jsonl" a 60 1000000    # 行は personal だけ
answer "${T}/shared/.claude/projects/${FOLDER}/s2.jsonl" b 60 1000000    # 60 秒は personal、 600 秒は work の行に近い
answer "${T}/shared/.claude/projects/${FOLDER}/s2.jsonl" c 600 2000000
answer "${T}/shared/.claude/projects/${FOLDER}/s3.jsonl" d 60 3000000    # 行が無い
mkdir -p "${T}/shared/.claude-work" && ln -s "${T}/shared/.claude/projects" "${T}/shared/.claude-work/projects"
answer "${T}/shared/.claude-backup-20270101-0000/projects/${FOLDER}/s1.jsonl" a 60 1000000
answer "${T}/shared/.claude-backup-20270101-0000/projects/${FOLDER}/old.jsonl" z 60 9000000    # 控えにだけ残る会話
mkdir -p "${AGENT_PLATFORM_ROOT}/state/statusline"
printf '%s\n' '{"timestamp": 50, "session_id": "s1", "account_id": "personal"}' \
    '{"timestamp": 70, "session_id": "s2", "account_id": "personal"}' \
    '{"timestamp": 590, "session_id": "s2", "account_id": "work"}' > "${AGENT_PLATFORM_ROOT}/state/statusline/rate-limits.jsonl"
same "one folder behind two spellings is read once, and the copy kept aside is not read" ".claude/projects" "$(folders "${T}/shared")"
same "a shared folder: the account is the one the nearest limit row names" "s1:personal:1:5 s2:personal:1:5 s2:work:1:10 s3:personal:1:15" "$(uses "${T}/shared")"
same "the record of a session is not its copy kept aside" "${T}/shared/.claude/projects/${FOLDER}/s1.jsonl" "$(find_record "${T}/shared" s1)"

answer "${T}/other/.claude-work/projects/${FOLDER}/s1.jsonl" a 60 1000000
mkdir -p "${T}/other/.claude" && ln -s "${T}/other/.claude-work/projects" "${T}/other/.claude/projects"
same "the spelling that is no link is the one returned" ".claude-work/projects" "$(folders "${T}/other")"

mkdir -p "${T}/none"
same "a machine with no records has no folder" "" "$(folders "${T}/none")"

echo "test-record-folders: ${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
