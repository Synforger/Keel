#!/bin/bash
# .tooling/session-end/close_fork_tab.py の test。 作り物の client の記録と口で、 フォークだけが閉じ、 ほかは何も打たない事を見る。
#
#   bash .tooling/tests/test-close-fork-tab.sh
set -uo pipefail
TOOL="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/session-end/close_fork_tab.py"
T="$(cd -P "$(mktemp -d)" && pwd)"
SERVER=""
trap '[ -z "${SERVER}" ] || kill "${SERVER}" 2>/dev/null; rm -rf "${T}"' EXIT
export AGENT_PLATFORM_ROOT="${T}/platform"
DATA="${AGENT_PLATFORM_ROOT}/state/claude-pwa-client/data"
mkdir -p "${DATA}"
cat > "${DATA}/session_meta.json" <<'JSON'
[{"id": "ses_main", "parent_id": null, "child": false},
 {"id": "ses_fork", "parent_id": "ses_main", "child": false},
 {"id": "ses_busy", "parent_id": "ses_main", "child": false},
 {"id": "ses_kid", "parent_id": "ses_busy", "child": true}]
JSON
cat > "${T}/server.py" <<'PY'
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
class Handler(BaseHTTPRequestHandler):
    def do_DELETE(self):
        open(sys.argv[1] + "/deleted", "a").write(self.path + "\n")
        self.send_response(200); self.end_headers(); self.wfile.write(b"{}")
    def log_message(self, *args): pass
server = HTTPServer(("127.0.0.1", 0), Handler)
open(sys.argv[1] + "/port.tmp", "w").write(str(server.server_port))
__import__("os").rename(sys.argv[1] + "/port.tmp", sys.argv[1] + "/port")
server.serve_forever()
PY
python3 "${T}/server.py" "${T}" &
SERVER=$!
for _ in $(seq 100); do [ -f "${T}/port" ] && break; sleep 0.05; done
PWA_PORT="$(cat "${T}/port")"
export PWA_PORT
fails=0
bad() { fails=$((fails + 1)); echo "FAIL: $1: ${out}"; }
run() { # <タブ> [引数]
    local me="$1"
    shift
    out="$(PWA_SID="${me}" python3 "${TOOL}" "$@" 2>&1)"
    code=$?
}
untouched() { [ "${code}" -eq 1 ] && [ ! -e "${T}/deleted" ]; }

run ses_main; { untouched && grep -q 'フォークではない' <<<"${out}"; } || bad "a tab that is no fork stays"
run ses_kid; untouched || bad "a child tab stays"
run ses_busy; { untouched && grep -q 'ses_kid' <<<"${out}"; } || bad "a fork with a child running stays and names it"
run ses_gone; untouched || bad "a tab the client does not know stays"
run ""; untouched || bad "a conversation with no tab closes nothing"
run ses_fork --check; { [ "${code}" -eq 0 ] && [ ! -e "${T}/deleted" ] && grep -q '元のタブ ses_main' <<<"${out}"; } || bad "the check closes nothing and names the tab it came from"
run ses_fork; { [ "${code}" -eq 0 ] && [ "$(cat "${T}/deleted")" = /sessions/ses_fork ]; } || bad "a fork closes itself alone"
kill "${SERVER}"; wait "${SERVER}" 2>/dev/null; SERVER=""
run ses_fork; { [ "${code}" -eq 1 ] && grep -q '閉じなかった' <<<"${out}"; } || bad "a client that does not answer is said"

[ "${fails}" -eq 0 ] && echo "test-close-fork-tab: ok" || { echo "test-close-fork-tab: ${fails} failed"; exit 1; }
