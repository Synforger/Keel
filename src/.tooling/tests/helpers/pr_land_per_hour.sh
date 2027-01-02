# pr_land_per_hour.sh - how many gh calls an hour of waiting makes, without waiting the whole hour. Sourced (not run) by
# test-pr-land-checks.sh and test-pr-land-catch-up.sh.
# From 900 s on, pr-land.sh pauses the same seconds between looks, and what it asks repeats every two looks at most. So a
# wait is run until a few such looks have passed, and the rest of the hour is the last two looks over again.
PER_HOUR_STOP_SEC=1300   # PR_LAND_TIMEOUT of such a wait: 900 s plus three of the longest steps (121 s each)
per_hour() {   # per_hour <log: one line per gh call, and `sleep <s>` for each pause> <pattern of the calls to count>
    # 0 when the wait did not get as far as a steady interval, so that the caller's lower bound turns red
    awk -v pattern="$2" -v steady=900 -v hour=3600 '
        $1 == "sleep" { n++; pause[n] = $2; before[n] = counted; at[n] = waited; waited += $2 + 1; next }
        $0 ~ pattern { counted++ }
        END {
            if (n < 3 || pause[n] != pause[n - 1] || at[n - 2] < steady) { print 0; exit }
            step = (pause[n - 1] + pause[n] + 2) / 2
            looks = int((hour - waited) / step); if (looks * step < hour - waited) looks++
            print int(counted + looks * (before[n] - before[n - 2]) / 2 + 0.5)
        }' "$1"
}
