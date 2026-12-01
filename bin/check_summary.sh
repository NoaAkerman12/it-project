#!/bin/bash
# check_summary.sh - summary of ~/check.log for the last 24 hours.
# check.sh runs every hour from cron and appends to ~/check.log.
# This script shows each problem once, with the first and last hourly
# check that saw it, so there is no need to read every hour.

log_file="$HOME/check.log"
since=$(date -u -d '24 hours ago' +%Y-%m-%dT%H:%MZ)

if [ ! -s "$log_file" ]; then
    echo "check.log is empty or missing"
    exit 1
fi

awk -v since="$since" '
    /^=== check.sh at / { t = $4; if (t >= since) runs++; last_run = t; next }
    /^PROBLEM/ && t >= since {
        p = substr($0, 10)
        if (!(p in first)) { first[p] = t; order[++n] = p }
        last[p] = t
        count[p]++
    }
    END {
        print "Last hourly check: " last_run
        print "Checks in the last 24 hours: " runs " (expected 23 or 24)"
        if (n == 0) print "No problems in the last 24 hours"
        for (i = 1; i <= n; i++) {
            p = order[i]
            print "PROBLEM  " first[p] " -> " last[p] " (" count[p] " checks): " p
        }
    }' "$log_file"
