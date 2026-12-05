# Project

- Noa Akerman
- Alma Zichel

Repository: https://github.com/NoaAkerman12/it-project

## What we collect and why

We measure the response times of the Moodle login pages of five Israeli universities (Reichman, Tel Aviv, Technion, Ariel and Hebrew University), and of two control sites (University of Nottingham and Google). Our research question is at which hours of the day the response times are the highest, and whether all five universities are slowest at the same hours. The full description of the sources is in `SOURCE.md`.

We took four manual samples between 2026-11-16 and 2026-11-19. The automatic collection started on the course server on 2026-12-01. There is no data between these dates.

## Schema

The schema of `data/dataset.csv` is described in `SOURCE.md`, section iii.

## How to run the project

Since 2026-12-01 the collection runs on the course server (194.153.101.137), under the user `noa.akerman`, in `~/project`. cron runs `bin/collect.sh` every 10 minutes. The first cron run was at 2026-12-01 08:40 UTC.

Every hour (at minute 5) cron also runs `bin/check.sh`. It checks the server (cron, tools, disk space, clock), that no sample is missing, the content of the last sample and of the daily files, and that no file in `raw/` was changed. Only the problems are saved to `~/check.log`, outside the project. `bin/check_summary.sh` shows each problem of the last 24 hours once, with the first and last hour it was seen. We run it every day.

The crontab on the server:

```
PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
*/10 * * * * $HOME/project/bin/collect.sh >> $HOME/collect.log 2>&1
5 * * * * $HOME/project/bin/check.sh 2>&1 | grep -E '^(===|PROBLEM)' >> $HOME/check.log
```

The `PATH` line is needed because cron runs with a short `PATH`, and on the server `traceroute` is in `/usr/sbin`.

We edit the project only on our own computers and push to GitHub. On the server we only run `git pull`.

## Findings

## What broke and how we handled it

### 2026-12-01: the first run of collect.sh was on the VM, not on the server

- **When:** 2026-12-01, 08:13 UTC.
- **What we saw and how we found it:** we ran `bin/collect.sh` for the first time to test it before setting up cron. The prompt showed `noaa@noa-virtualbox`, so the command ran on Noa's VirtualBox VM and not on the server. It saved `raw/2026-12-01/0813_websites.csv`, `0813_ipinfo.json` and `0813_traceroute.txt` on the VM. In the traceroute file only the first hop (`10.0.2.2`, the VirtualBox network) answered, and all the other hops were `*`.
- **Cause:** we ran the command in a terminal that was not connected to the server with ssh.
- **Fix:** we copied the three files to the server with `rsync`, and from then on we run commands on the server only after checking that the prompt shows `noa.akerman@eran-linux`.
- **Why this fix:** the files were written by `collect.sh`, so they are valid samples, and the contract does not allow deleting files from `raw/`. Copying them keeps all the data in one place. Because of this, the daily ipinfo and traceroute files of 2026-12-01 come from the VM. The daily checks on the server start on 2026-12-02. On this day Google's IP on the server is different from the IP checked by ipinfo on the VM, so Google's daily columns stay empty for this day.

### 2026-12-01: traceroute gets no answer on the server

- **When:** from 2026-12-01, 08:16 UTC. Fixed in `collect.sh` on 2026-12-05. The daily traceroute files of 2026-12-02 to 2026-12-05 have `*` only.
- **What we saw and how we found it:** `traceroute -n -q 1 -w 2 34.8.211.208` on the server showed `*` for every hop, including the first. To find the reason we ran three more checks. `ping -c 3` got 100% packet loss, `tracepath -n` showed `no reply` for every hop, and `traceroute -I` (ICMP instead of UDP) showed only `*`. At the same time `curl` to the same sites worked.
- **Cause:** the network of the server blocks ICMP, the kind of answer that ping and the normal traceroute need. The course staff confirmed this and told us they cannot remove the block. HTTPS is not blocked, so the response time measurement works.
- **Fix:** we consulted the course staff. They suggested three options: traceroute over TCP (`sudo traceroute -T`), running traceroute on our VM, or another server. We tested `sudo -n traceroute -T -p 443 -n -q 1 -w 2 34.8.211.208` on the server. It worked without a password: the first hop and the server itself (hop 9) answered, and the hops between them showed `*`. We changed `collect.sh` to run traceroute this way. `-T -p 443` sends TCP to the HTTPS port, which all our sites answer, and `sudo -n` never asks for a password, because cron cannot type one. The first daily check with the new command runs on 2026-12-06 at 00:00 UTC.
- **Why this fix:** the first option worked and is enough for us, because our schema keeps only the number of the last hop that answered (`hops`) and whether it is the server (`reached`). The traceroute files of 2026-12-02 to 2026-12-05 stay as they are, because `raw/` is append-only, so for these days `hops` and `reached` will have no data.

### 2026-12-01: git pull failed on the server

- **When:** 2026-12-01, 08:42 UTC.
- **What we saw and how we found it:** `git pull` on the server stopped with `git@github.com: Permission denied (publickey)`, and `bin/check.sh` on the server was not updated.
- **Cause:** the repository was copied to the server with `rsync`, together with its git settings. The remote address was the ssh address of GitHub (`git@github.com:...`), and the server has no ssh key for GitHub.
- **Fix:** on the server we changed the remote to the https address with `git remote set-url origin https://github.com/NoaAkerman12/it-project.git`, and `git pull` worked.
- **Why this fix:** our repository is public, so pulling over https needs no key. The server only pulls and never pushes, so it does not need write access. This is simpler and safer than putting a GitHub key with write access on a shared server.

### 2026-12-05: check.sh did not report the traceroute problem

- **When:** from 2026-12-01, when we added `check.sh`, until 2026-12-05.
- **What we saw and how we found it:** we expected `check.sh` to report `traceroute: no hops` every hour while the traceroute files had `*` only, but it reported no problem.
- **Cause:** `check.sh` counted every line that starts with a hop number as a hop, also lines with `*` only. So a file where no hop answered looked normal.
- **Fix:** `check.sh` now counts only hop lines with an address, and reports `traceroute: no hop answered` for a site where no hop answered. It also reports `sudo` errors in the traceroute file, for example if sudo asks for a password.
- **Why this fix:** a monitoring check that misses a known problem would also miss new ones. With the new traceroute command, a site where no hop answers is a real problem that we want to see.

## What we would do differently
