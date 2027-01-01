#!/bin/bash
# test-loft-pages-line.sh - 起動の検査の手 loft-pages.sh が、 設計図の作り直しを待たず、 前の回に要確認か作れない段が在れば言い、
# そろっていれば黙り、 重ねて走らせず、 道具の無い機械では何もしない事を確かめる。 作り物の器の根と作り物の道具で回す。 FAIL 1 行ずつ。
set -u
STEP="$(cd "$(dirname "$0")/.." && pwd)/startup/loft-pages.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
export AGENT_PLATFORM_ROOT="${WORK}/root"
AGENT="$(basename "$(cd "$(dirname "$0")/../.." && pwd)")"
OUT_DIR="${AGENT_PLATFORM_ROOT}/state/startup/${AGENT}/loft-pages"
LOFT="${AGENT_PLATFORM_ROOT}/tools/Loft/src/loft"
fails=0
fail() { fails=$((fails + 1)); echo "FAIL: $1: ${OUT}"; }
settle() { for _ in $(seq 100); do [ -d "${OUT_DIR}/running" ] || return 0; sleep 0.1; done; }

OUT="$(bash "${STEP}" 2>&1)"
if [ -n "${OUT}" ] || [ -e "${OUT_DIR}" ]; then fail "道具の無い機械で何かした"; fi

mkdir -p "${LOFT}"
touch "${LOFT}/__init__.py"
# 呼ばれた回数を残し、 少し待ってから 1 行を出す作り物の道具
cat > "${LOFT}/__main__.py" <<'PY'
import os, sys, time
with open(os.environ["AGENT_PLATFORM_ROOT"] + "/calls.txt", "a") as calls:
    calls.write(" ".join(sys.argv[1:2]) + "\n")
time.sleep(1)
if os.path.exists(os.environ["AGENT_PLATFORM_ROOT"] + "/broken"):
    sys.exit("the draft is broken")
marked = os.path.exists(os.environ["AGENT_PLATFORM_ROOT"] + "/marked")
print("loft_pages: ok (3 of 3 built" + ("; 要確認 tiers/A 2" if marked else "") + ")")
PY
OUT="$(bash "${STEP}" 2>&1)"
[ -z "${OUT}" ] || fail "最初の回は、 まだ結果が無いので何も出さない"
[ -d "${OUT_DIR}/running" ] || fail "作り直しの終わりを待っている"
OUT="$(bash "${STEP}" 2>&1)"
settle
[ "$(wc -l < "${AGENT_PLATFORM_ROOT}/calls.txt" | tr -d ' ')" = 1 ] || fail "走っている間に重ねて走らせた"
OUT="$(bash "${STEP}" 2>&1)"
[ -z "${OUT}" ] || fail "そろっている時に行を出した"
settle

touch "${AGENT_PLATFORM_ROOT}/marked"
bash "${STEP}" >/dev/null 2>&1
settle
OUT="$(bash "${STEP}" 2>&1)"
[ "${OUT}" = "loft_pages: ok (3 of 3 built; 要確認 tiers/A 2)" ] || fail "見直しの要る段を言わない"
settle

touch "${AGENT_PLATFORM_ROOT}/broken"
bash "${STEP}" >/dev/null 2>&1
settle
OUT="$(bash "${STEP}" 2>&1)"
[ "${OUT}" = "loft_pages: FAILED (the draft is broken)" ] || fail "落ちた理由を言わない"
settle

[ "${fails}" -eq 0 ] && echo "ok: test-loft-pages-line"
exit "${fails}"
