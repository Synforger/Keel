#!/bin/bash
# .tooling/work/find_image.py (+ 判定 lib/image_hits.py) の test。 網には出ず、 作り物の API の応答を --from-file で渡して、
# 検索の順に並べ直す事、 画像でない file (PDF) を外す事、 URL から出どころの印 (utm_) を外す事、 ライセンスの無い候補を
# 「ライセンス不明」と出す事、 返事に置く 2 行 (画像と出どころ) の形、 候補が無い時の 0 件、 引数の誤りと読めない応答を断る事を確かめる。
# 送る前の番人の判定 (lib/public_search_check.py) は、 作り物の HOME に置いた作り物の番人で、 見張る語が送る前に止まる事、
# 番人が答えない時に止まる事、 普通の語と番人の無い機械が通る事を見る。
#
#   bash .tooling/tests/test-find-image.sh
set -uo pipefail

TOOL="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/work/find_image.py"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
pass=0
fail=0
ok() { if [[ "$1" =~ $2 ]]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $3: got [$1]"; fi; }
not() { if [[ "$1" =~ $2 ]]; then fail=$((fail + 1)); echo "FAIL $3: got [$1]"; else pass=$((pass + 1)); fi; }

cat > "${T}/answer.json" <<'JSON'
{"query": {"pages": [
 {"index": 2, "title": "File:Second.jpg", "imageinfo": [{"mime": "image/jpeg", "thumburl": "https://thumb.example/b.jpg?utm_source=x&keep=1", "thumbwidth": 640, "descriptionurl": "https://commons.example/wiki/File:Second.jpg"}]},
 {"index": 1, "title": "File:First.png", "imageinfo": [{"mime": "image/png", "thumburl": "https://up.example/a.png", "thumbwidth": 320, "descriptionurl": "https://commons.example/wiki/File:First.png", "extmetadata": {"LicenseShortName": {"value": "Public domain"}}}]},
 {"index": 3, "title": "File:Paper.pdf", "imageinfo": [{"mime": "application/pdf", "thumburl": "https://thumb.example/p.jpg", "descriptionurl": "https://commons.example/wiki/File:Paper.pdf"}]}
]}}
JSON
out="$(python3 "${TOOL}" "anything" --from-file "${T}/answer.json")"
ok "${out}" $'^1\\. First\\.png \\| Public domain\n   !\\[First\\.png\\]\\(https://up\\.example/a\\.png\\)\n   出どころ: First\\.png \\(Public domain\\) https://commons\\.example/wiki/File:First\\.png\n2\\. Second\\.jpg \\| ライセンス不明' "検索の順・返事の 2 行・ライセンス不明"
ok "${out}" '!\[Second\.jpg\]\(https://thumb\.example/b\.jpg\?keep=1\)' "utm_ だけを外す"
not "${out}" 'Paper' "画像でない file は外す"
ok "${out}" 'elapsed: [0-9.]+s$' "所要時間の行"

echo '{"batchcomplete": true}' > "${T}/empty.json"
ok "$(python3 "${TOOL}" "nothing here" --from-file "${T}/empty.json")" '^find_image: 0 件 \(nothing here\)' "候補が無い"
echo '{"error": {"code": "search-too-busy", "info": "Try again later."}}' > "${T}/busy.json"
ok "$(python3 "${TOOL}" "x" --from-file "${T}/busy.json"; echo "rc=$?")" '^find_image: 取れない \(search-too-busy: Try again later\.\).*rc=1$' "断られた応答は 0 件と出さない"
ok "$(python3 "${TOOL}" "x" --from-file "${T}/no-such.json"; echo "rc=$?")" '^find_image: 取れない .*rc=1$' "読めない応答"
ok "$(python3 "${TOOL}" " " --from-file "${T}/empty.json"; echo "rc=$?")" '^find_image: 語は空にせず.*rc=2$' "空の語"
ok "$(python3 "${TOOL}" "x" --count 11 --from-file "${T}/empty.json"; echo "rc=$?")" 'rc=2$' "--count の上限"

# 送る前の判定。 通った時は閉じた port の proxy に当たって「取れない」、 止まった時は「送らない」で終わる。
guarded="${T}/guarded"
mkdir -p "${guarded}/.git-hooks/scanners" "${T}/bare"
cat > "${guarded}/.git-hooks/scanners/send-scan.py" <<'PY'
import sys
args = sys.argv[1:]
if args[args.index("--dest") + 1] != "WebSearch" or "--web-lookup" not in args:
    sys.exit("wrong destination")
with open(args[args.index("--text") + 1], encoding="utf-8") as handle:
    if "qzxglass" in handle.read():
        sys.exit("it carries a watched word")
PY
search() {
    HOME="$1" https_proxy="http://127.0.0.1:9" HTTPS_PROXY="http://127.0.0.1:9" no_proxy="" NO_PROXY="" python3 "${TOOL}" "$2"
    echo "rc=$?"
}
ok "$(search "${guarded}" "qzxglass 本社")" '^find_image: 送らない \(it carries a watched word\).*rc=3$' "見張る語は送る前に止まる"
ok "$(search "${guarded}" "human heart")" '^find_image: 取れない .*rc=1$' "普通の語は番人を通って網へ向かう"
ok "$(search "${T}/bare" "qzxglass 本社")" '^find_image: 取れない .*rc=1$' "番人の無い機械は通す"
rm "${guarded}/.git-hooks/scanners/send-scan.py"
ok "$(search "${guarded}" "human heart")" '^find_image: 送らない .*rc=3$' "番人が答えない時は送らない"

echo "find-image: pass=${pass} fail=${fail}"
[ "${fail}" -eq 0 ]
