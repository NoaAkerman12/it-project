#!/bin/bash
# check.sh - monitoring check for the automatic collection on the course server.
# It only reads files and never writes to raw/.
# Every line starts with OK, PROBLEM or NOTE.
# Exit code: 0 = no problems, 1 = at least one PROBLEM.

# Always work from the repository root (the folder above bin/)
cd "$(dirname "$0")/.." || exit 1

# ---------- Settings ----------

# Time of the first cron run on the server (UTC). Missing samples before
# this time are not counted (they are from before the move to the server).
monitor_from="2026-12-01 08:00"

# The same PATH as in our crontab
cron_path="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

# Header of every *_websites.csv file (the same as in collect.sh)
expected_header="url,mode,http_code,num_redirects,time_total,time_connect,time_starttransfer,remote_ip"

# Storage limit for each user on the server (contract, chapter 8)
quota_kb=$((500 * 1024))

log_file="$HOME/collect.log"

# ---------- Helpers ----------

problems=0
ok()      { echo "OK       $1"; }
problem() { echo "PROBLEM  $1"; problems=$((problems + 1)); }
note()    { echo "NOTE     $1"; }

now=$(date -u +%s)
today=$(date -u +%Y-%m-%d)
from_sec=$(date -u -d "$monitor_from" +%s)

# The site list is read from collect.sh, so it is always the same list
sites=$(awk '/^sites="/ {f = 1} f {print} f && /"$/ {exit}' bin/collect.sh \
        | sed 's/^sites="//; s/"$//')
n_sites=$(echo "$sites" | wc -l)

echo "=== check.sh at $(date -u +%Y-%m-%dT%H:%MZ)"

# ---------- 1. Server ----------
echo "--- 1. Server"

note "server is up since $(uptime -s 2> /dev/null) (server local time)"

if pgrep -x cron > /dev/null || pgrep -x crond > /dev/null; then
    ok "cron service is running"
else
    problem "cron service is not running (or not visible to our user)"
fi

cron_lines=$(crontab -l 2> /dev/null | grep -v '^[[:space:]]*#' | grep -c 'collect.sh')
if [ "$cron_lines" -eq 1 ]; then
    ok "crontab has one active collect.sh line"
elif [ "$cron_lines" -eq 0 ]; then
    problem "crontab has no active collect.sh line"
else
    problem "crontab has $cron_lines collect.sh lines (the script runs more than once)"
fi

for tool in curl jq traceroute; do
    if env PATH="$cron_path" sh -c "command -v $tool" > /dev/null; then
        ok "$tool is installed"
    else
        problem "$tool is not found in the cron PATH"
    fi
done

if [ -x bin/collect.sh ]; then
    ok "bin/collect.sh is executable"
else
    problem "bin/collect.sh is not executable"
fi

for dir in raw tmp; do
    if [ -d "$dir" ] && [ ! -w "$dir" ]; then
        problem "no write permission on $dir/"
    fi
done

used_kb=$(du -sk "$HOME" 2> /dev/null | cut -f1)
used_pct=$((used_kb * 100 / quota_kb))
if [ "$used_pct" -ge 80 ]; then
    problem "home folder uses $((used_kb / 1024)) MB, $used_pct% of 500 MB"
else
    ok "home folder uses $((used_kb / 1024)) MB of 500 MB"
fi

free_kb=$(df -Pk . | awk 'NR == 2 {print $4}')
if [ "$free_kb" -lt 51200 ]; then
    problem "less than 50 MB free on the server disk"
fi

# Compare the server clock to the Date header of google.com
web_date=$(curl -sI --max-time 10 https://www.google.com | grep -i '^date:' | cut -d' ' -f2- | tr -d '\r')
if [ -n "$web_date" ]; then
    web_sec=$(date -u -d "$web_date" +%s)
    clock_diff=$((now - web_sec))
    clock_diff=${clock_diff#-}
    if [ "$clock_diff" -gt 120 ]; then
        problem "server clock is off by $clock_diff seconds (compared to google.com)"
    else
        ok "server clock is correct"
    fi
else
    problem "no answer from google.com (network problem?)"
fi

# A run that takes more than 15 minutes is stuck
for pid in $(pgrep -f 'bin/collect.sh'); do
    age=$(ps -o etimes= -p "$pid" | tr -d ' ')
    if [ -n "$age" ] && [ "$age" -gt 900 ]; then
        problem "collect.sh process $pid is running for $((age / 60)) minutes (stuck)"
    fi
done

# The trap in collect.sh deletes tmp files, unless the run was killed
old_tmp=$(find tmp -type f -mmin +15 2> /dev/null | wc -l)
if [ "$old_tmp" -gt 0 ]; then
    problem "$old_tmp old files in tmp/ (a run was killed in the middle)"
fi

# collect.sh does not print anything when everything works
if [ -s "$log_file" ]; then
    log_age=$(( (now - $(stat -c %Y "$log_file")) / 60 ))
    if [ "$log_age" -lt 1440 ]; then
        problem "collect.log was written $log_age minutes ago. Last lines:"
    else
        note "collect.log was last written $((log_age / 60)) hours ago. Last lines:"
    fi
    tail -5 "$log_file" | sed 's/^/         /'
else
    ok "collect.log is empty"
fi

# ---------- 2. Collection over the last 24 hours ----------
echo "--- 2. Collection (last 24 hours)"

latest=$(ls raw/*/*_websites.csv 2> /dev/null | sort | tail -1)
if [ -z "$latest" ]; then
    problem "no *_websites.csv file in raw/"
    echo "=== $problems problem(s)"
    exit 1
fi

latest_day=$(basename "$(dirname "$latest")")
latest_time=$(basename "$latest" | cut -c1-4)
latest_sec=$(date -u -d "$latest_day ${latest_time:0:2}:${latest_time:2:2}" +%s)
latest_age=$(( (now - latest_sec) / 60 ))
if [ "$latest_age" -gt 20 ]; then
    problem "last sample is $latest_day $latest_time UTC, $latest_age minutes ago"
else
    ok "last sample is $latest_day $latest_time UTC ($latest_age minutes ago)"
fi

# Every 10-minute slot of the last 24 hours (not the current one,
# which may still be running) should have a file.
slot=$((now / 600 * 600))
missing=0
missing_list=""
recent_files=""
for i in $(seq 1 144); do
    s=$((slot - i * 600))
    [ "$s" -lt "$from_sec" ] && continue
    f="raw/$(date -u -d "@$s" +%Y-%m-%d)/$(date -u -d "@$s" +%H%M)_websites.csv"
    if [ -e "$f" ]; then
        recent_files="$recent_files $f"
    else
        missing=$((missing + 1))
        missing_list="$missing_list $(date -u -d "@$s" +%m-%dT%H%M)"
    fi
done
if [ "$missing" -eq 0 ]; then
    ok "no missing samples in the last 24 hours"
else
    problem "$missing missing samples in the last 24 hours (UTC):"
    echo "$missing_list" | tr ' ' '\n' | grep -v '^$' | sort | paste -sd' ' | fold -w 70 | sed 's/^/         /'
fi

# Files that are not on a 10-minute slot (cron changed, or a manual run)
yesterday=$(date -u -d "@$((now - 86400))" +%Y-%m-%d)
off=$(ls "raw/$yesterday/" "raw/$today/" 2> /dev/null | grep '_websites.csv$' | grep -v '^[0-9][0-9][0-9]0_')
if [ -n "$off" ]; then
    note "files not on a 10-minute slot (manual run or cron changed): $(echo $off)"
fi

# Daily files of today (after the first run of the day)
if ls "raw/$today/"*_websites.csv > /dev/null 2>&1; then
    n_ip=$(ls "raw/$today/"*_ipinfo.json 2> /dev/null | wc -l)
    n_tr=$(ls "raw/$today/"*_traceroute.txt 2> /dev/null | wc -l)
    if [ "$n_ip" -eq 1 ] && [ "$n_tr" -eq 1 ]; then
        ok "today's ipinfo and traceroute files exist"
    else
        problem "today has $n_ip ipinfo files and $n_tr traceroute files (expected 1 and 1)"
    fi
fi

# Sites that did not answer (000) in the last 24 hours
if [ -n "$recent_files" ]; then
    cat $recent_files | awk -F, '$3 == "000" {print $1 " " $2}' | sort | uniq -c |
    while read -r count url mode; do
        note "$url $mode: no answer (000) in $count samples"
    done
fi

# ---------- 3. Content of the last sample ----------
echo "--- 3. Last sample ($latest)"

if [ "$(head -1 "$latest")" = "$expected_header" ]; then
    ok "header is correct"
else
    problem "header is different from the expected header"
fi

n_lines=$(wc -l < "$latest")
if [ "$n_lines" -eq $((n_sites * 2 + 1)) ]; then
    ok "$n_lines lines (header + $n_sites sites x 2 modes)"
else
    problem "$n_lines lines, expected $((n_sites * 2 + 1))"
fi

# The first automatic sample is the reference for normal http_code and num_redirects
baseline=$(ls raw/*/*_websites.csv | sort | head -1)

while read -r name url; do
    for mode in no_follow follow; do
        row=$(awk -F, -v u="$url" -v m="$mode" '$1 == u && $2 == m' "$latest")
        if [ -z "$row" ]; then
            problem "$name $mode: no line in the last sample"
            continue
        fi
        code=$(echo "$row" | cut -d, -f3)
        redirects=$(echo "$row" | cut -d, -f4)
        ip=$(echo "$row" | cut -d, -f8)

        if [ "$code" = "000" ]; then
            problem "$name $mode: no answer (000)"
            continue
        fi

        base_row=$(awk -F, -v u="$url" -v m="$mode" '$1 == u && $2 == m' "$baseline")
        if [ -z "$base_row" ]; then
            note "$name $mode: not in the first sample ($baseline), cannot compare"
            continue
        fi
        base_code=$(echo "$base_row" | cut -d, -f3)
        base_redirects=$(echo "$base_row" | cut -d, -f4)
        base_ip=$(echo "$base_row" | cut -d, -f8)

        if [ "$code" != "$base_code" ] || [ "$redirects" != "$base_redirects" ]; then
            problem "$name $mode: http_code $code, num_redirects $redirects (first sample: $base_code, $base_redirects)"
        else
            ok "$name $mode: http_code $code, num_redirects $redirects"
        fi

        if [ "$mode" = "no_follow" ] && [ "$ip" != "$base_ip" ]; then
            note "$name: server IP is $ip (first sample: $base_ip)"
        fi
    done
done <<< "$sites"

# ---------- 4. Today's daily files ----------
echo "--- 4. Daily files of today"

ipinfo_file=$(ls "raw/$today/"*_ipinfo.json 2> /dev/null | head -1)
if [ -n "$ipinfo_file" ]; then
    if jq -e --argjson n "$n_sites" 'type == "array" and length == $n' "$ipinfo_file" > /dev/null 2>&1; then
        ok "ipinfo file is a JSON array of $n_sites sites"
        for site in $(jq -r '.[] | select(.ipinfo == null or .ipinfo.country == null) | .site' "$ipinfo_file"); do
            problem "ipinfo: no valid answer for $site"
        done
        # The daily data is matched to the samples by IP (SOURCE.md, iii)
        while read -r name url; do
            daily_ip=$(jq -r --arg s "$name" '.[] | select(.site == $s) | .ip' "$ipinfo_file")
            now_ip=$(awk -F, -v u="$url" '$1 == u && $2 == "no_follow"' "$latest" | cut -d, -f8)
            if [ -n "$now_ip" ] && [ "$daily_ip" != "$now_ip" ]; then
                note "$name: IP now is $now_ip, today's daily data is for $daily_ip (will not be matched)"
            fi
        done <<< "$sites"
    else
        problem "ipinfo file is not a JSON array of $n_sites sites"
    fi
else
    note "no ipinfo file for today yet"
fi

traceroute_file=$(ls "raw/$today/"*_traceroute.txt 2> /dev/null | head -1)
if [ -n "$traceroute_file" ]; then
    n_sections=$(grep -c '^=== site:' "$traceroute_file")
    if [ "$n_sections" -eq "$n_sites" ]; then
        ok "traceroute file has $n_sites sites"
    else
        problem "traceroute file has $n_sections sites, expected $n_sites"
    fi
    errors=$(grep -Ei 'not found|unknown host|cannot|permission denied|name or service|no such|sudo|password' "$traceroute_file")
    if [ -n "$errors" ]; then
        problem "errors in the traceroute file:"
        echo "$errors" | head -5 | sed 's/^/         /'
    fi
    # A hop answered when its line has an address and not only *
    awk '/^=== site:/ {if (name != "") print name, n; name = $3; n = 0; next}
         /^ *[0-9]+ +[0-9]/ {n++}
         END {if (name != "") print name, n}' "$traceroute_file" |
    while read -r name hops; do
        [ "$hops" -eq 0 ] && echo "PROBLEM  traceroute: no hop answered for $name"
    done | grep . && problems=$((problems + 1))
else
    note "no traceroute file for today yet"
fi

# ---------- 5. raw/ is append-only ----------
echo "--- 5. raw/ integrity"

empty=$(find raw -type f -empty)
if [ -n "$empty" ]; then
    problem "empty files in raw/: $(echo $empty)"
else
    ok "no empty files in raw/"
fi

if git rev-parse > /dev/null 2>&1; then
    changed=$(git status --porcelain -- raw | grep -v '^??')
    if [ -n "$changed" ]; then
        problem "committed files in raw/ were changed or deleted:"
        echo "$changed" | head -10 | sed 's/^/         /'
    else
        ok "no committed file in raw/ was changed or deleted"
    fi
fi

echo "=== $problems problem(s)"
[ "$problems" -eq 0 ]
