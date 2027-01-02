#!/bin/bash
# test-pr-land-expect.sh - a PR titled fix that removes or rewrites an expected line of a test is not merged without
# the line that says why (lib/expectation_change.py).
# shellcheck source=helpers/pr_land_fixture.sh
. "$(dirname "$0")/helpers/pr_land_fixture.sh"

# --- 題が fix の PR が、 既に在る試験の期待の行を消すか書き換える時は、 理由の 1 行が無ければ merge しない ---
fixing() {   # fixing <場面の名前> <題>  (= 差分は標準入力)
    scene "$1" yes "${PASS}"
    echo "$2" > "${FAKE_GH}/title"
    cat > "${FAKE_GH}/diff"
}
waited_for_checks() { grep -c '^pr checks' "${FAKE_GH}/calls"; }
CHANGED_ASSERT='diff --git a/tests/test_sum.py b/tests/test_sum.py
--- a/tests/test_sum.py
+++ b/tests/test_sum.py
@@ -1,3 +1,3 @@
 def test_sum():
     total = add(1, 2)
-    assert total == 3
+    assert total == 4'

fixing expect-changed "fix(sum): count the carried one" <<< "${CHANGED_ASSERT}"
out="$(land 7)"; code=$?
check "fix の PR が期待の行を書き換えたら、 検査を待たずに止め、 file と行と足す 1 行を言う (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [ "$(waited_for_checks)" = 0 ] \
        && [[ "${out}" == *"tests/test_sum.py:3: assert total == 3"* ]] && [[ "${out}" == *"Expectation-change: <"* ]]; echo $?)"

fixing expect-explained "fix(sum): count the carried one" <<< "${CHANGED_ASSERT}"
printf 'Counts the carry.\n\nExpectation-change: the old total ignored the carried one\r\n' > "${FAKE_GH}/body"
out="$(land 7)"; code=$?
check "本文に理由の 1 行が在れば merge する (exit ${code}): ${out}" "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ]; echo $?)"

fixing expect-placeholder "fix: count the carried one" <<< "${CHANGED_ASSERT}"
printf 'Expectation-change: <where it was decided, or why the old expectation was wrong>\nExpectation-change:\n' > "${FAKE_GH}/body"
out="$(land 7)"; code=$?
check "書き方の見本のままの行と空の行は、 理由に数えない (exit ${code}): ${out}" "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ]; echo $?)"

fixing expect-feature "feat(sum): count the carried one" <<< "${CHANGED_ASSERT}"
out="$(land 7)"; code=$?
check "題が fix でない PR は差分を読まずに merge する (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ] && [ "$(grep -c '^pr diff' "${FAKE_GH}/calls")" = 0 ]; echo $?)"

fixing expect-added "fix: cover the empty list" <<'DIFF'
diff --git a/tests/test_empty.py b/tests/test_empty.py
new file mode 100644
--- /dev/null
+++ b/tests/test_empty.py
@@ -0,0 +1,2 @@
+def test_empty():
+    assert add() == 0
diff --git a/tests/test_sum.py b/tests/test_sum.py
--- a/tests/test_sum.py
+++ b/tests/test_sum.py
@@ -1,4 +1,6 @@
+def test_zero():
+    assert add(0, 0) == 0
 def test_sum():
-    total = add(1, 2)
+    total = add(2, 1)
     assert total == 3
diff --git a/src/sum.py b/src/sum.py
--- a/src/sum.py
+++ b/src/sum.py
@@ -1 +1 @@
-assert LIMIT == 3
+assert LIMIT == 4
DIFF
out="$(land 7)"; code=$?
check "試験を足しただけ・期待でない行の変更・試験でない file の assert では止めない (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ]; echo $?)"

fixing expect-moved "fix: split the sum tests" <<'DIFF'
diff --git a/tests/test_old.py b/tests/test_renamed.py
similarity index 100%
rename from tests/test_old.py
rename to tests/test_renamed.py
diff --git a/tests/test_sum.py b/tests/test_sum.py
--- a/tests/test_sum.py
+++ b/tests/test_sum.py
@@ -1,4 +1,2 @@
-def test_carry():
-    assert add(9, 1) == 10
 def test_sum():
     assert add(1, 2) == 3
diff --git a/tests/test_carry.py b/tests/test_carry.py
new file mode 100644
--- /dev/null
+++ b/tests/test_carry.py
@@ -0,0 +1,2 @@
+def test_carry():
+    assert add(9, 1) == 10
DIFF
out="$(land 7)"; code=$?
check "名前を変えただけの試験と、 新しい試験の file へ移した期待の行では止めない (exit ${code}): ${out}" \
    "$([ "${code}" -eq 0 ] && [ "$(merged)" = 1 ]; echo $?)"

fixing expect-shell "fix(cli): say the count once" <<'DIFF'
diff --git a/tests/test-cli.sh b/tests/test-cli.sh
--- a/tests/test-cli.sh
+++ b/tests/test-cli.sh
@@ -4,4 +4,4 @@
 out="$(run)"
 check "the count is said" \
-    "$([ "${out}" = "3 rows" ]; echo $?)"
+    "$([ "${out}" = "4 rows" ]; echo $?)"
 echo done
diff --git a/app/list.bats b/app/list.bats
deleted file mode 100644
--- a/app/list.bats
+++ /dev/null
@@ -1,3 +0,0 @@
-@test "lists" {
-  [ "$output" = "a b" ]
-}
diff --git a/web/list.test.ts b/web/list.test.ts
--- a/web/list.test.ts
+++ b/web/list.test.ts
@@ -2,3 +2,2 @@
   const rows = list();
-  expect(rows).toHaveLength(2);
   render(rows);
DIFF
out="$(land 7)"; code=$?
check "shell の続きの行・消した bats の比べ・消した expect も当てる (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *'tests/test-cli.sh:6: "$([ "${out}" = "3 rows" ]; echo $?)"'* ]] \
        && [[ "${out}" == *'app/list.bats:2: [ "$output" = "a b" ]'* ]] && [[ "${out}" == *"web/list.test.ts:3: expect(rows).toHaveLength(2);"* ]]; echo $?)"

fixing expect-unreadable "fix: a diff too large to read" <<< ""
rm "${FAKE_GH}/diff"
out="$(land 7)"; code=$?
check "fix の PR の差分を読めない時は、 理由の行が無ければ止める (exit ${code}): ${out}" \
    "$([ "${code}" -eq 1 ] && [ "$(merged)" = 0 ] && [[ "${out}" == *"could not read the diff"* ]]; echo $?)"

finish
