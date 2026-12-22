# How to Run confman on Ubuntu

A step-by-step guide, from copying the project to your Ubuntu machine through to the live demo and cleaning up afterwards.

> **What it changes on the machine:** `configs/config.yaml` (the demo config) adds:
> - two users (`alice`, `bob`) and a group (`developers`)
> - three small packages (`curl`, `tree`, `htop`)
> - two lines in `/etc/environment`
> - `/etc/motd` and `/etc/confman-demo/app.conf`
>
> Everything can be undone with `sudo bash demo/cleanup.sh` (step 14).

**Contents**
- Getting started: [0. What you need](#0-what-you-need) · [1. Copy to Ubuntu](#1-copy-the-project-to-ubuntu) · [2. Unit tests](#2-run-the-unit-tests-no-root-needed-changes-nothing)
- The basic cycle: [3. Validate](#3-look-at-and-validate-the-config) · [4. Dry run](#4-dry-run-see-what-would-change-no-root-needed) · [5. Apply](#5-apply-the-configuration) · [6. Check](#6-check-for-drift) · [7. Drift](#7-create-drift-detect-it-fix-it)
- Newer features: [8. Reports](#8-html-and-json-reports) · [9. Removing things](#9-removing-things-state-absent) · [10. Services](#10-services-example-a-web-server) · [11. Scheduling](#11-scheduled-drift-checks-cron)
- Testing, demo and cleanup: [12. Integration test](#12-full-automatic-test-on-real-ubuntu-recommended) · [13. Live demo](#13-live-demo-for-the-presentation) · [14. Cleanup](#14-undo-everything-cleanup)
- Reference: [Writing your own config](#writing-your-own-config) · [Command reference](#command-reference) · [Troubleshooting](#troubleshooting)

---

## 0. What you need

| Need | Check with | Ubuntu has it? |
|---|---|---|
| Bash 4 or newer | `bash --version` | yes (Bash 5) |
| `sudo` rights | `sudo -v` | yes, for your own user |
| apt (Ubuntu/Debian) | `apt-get --version` | yes |
| Internet | `ping -c1 archive.ubuntu.com` | only needed to install packages |
| systemd | `ls /run/systemd/system` | only for the `services` section (step 10) |
| cron | `systemctl status cron` | only for scheduled checks (step 11) |

Everything else (`useradd`, `stat`, `sha256sum`, `diff`, `flock`, `logger`, …) is part of a standard Ubuntu install. confman itself needs nothing extra. `python3`, which Ubuntu includes, is used only to pretty-print JSON in the examples.

---

## 1. Copy the project to Ubuntu

Pick the option that matches your setup.

**A. Ubuntu in WSL.** Windows drives are under `/mnt`, for example `/mnt/d`. Copy the project into your Linux home folder, because Windows folders don't keep Linux permissions properly:

```bash
cp -r "/mnt/d/path/to/confman" ~/confman
cd ~/confman
```

**B. Ubuntu in a VirtualBox/VMware VM, or a separate computer.** Copy the `os project` folder with a USB stick, a VM shared folder, or `scp`, then:

```bash
cd ~/confman        # wherever you put it
```

**C. Using git.** Run `git clone https://github.com/haseebjahangir/OS-Final.git ~/confman`.

### Make the scripts executable

```bash
chmod +x confman.sh tests/*.sh demo/*.sh
```

### If you see `bad interpreter: /bin/bash^M`

The files picked up Windows line endings while being copied. Fix them all with:

```bash
sed -i 's/\r$//' confman.sh lib/*.sh tests/*.sh demo/*.sh configs/*.yaml
```

---

## 2. Run the unit tests (no root needed, changes nothing)

```bash
bash tests/run_all.sh
```

Expected: 8 test files and about 290 tests, ending with a totals box and `ALL TEST FILES PASSED`. These tests use fake system commands and temporary files, so they are safe to run anywhere.

---

## 3. Look at and validate the config

```bash
cat configs/config.yaml
./confman.sh validate configs/config.yaml
./confman.sh validate configs/config.yaml --verbose    # also lists every item it read
./confman.sh validate configs/broken.yaml              # 13 errors with line numbers, exit code 2
```

---

## 4. Dry run: see what would change (no root needed)

```bash
./confman.sh apply configs/config.yaml --dry-run
```

Every line says `would be created` / `would be installed` / …, and nothing on the system changes.

---

## 5. Apply the configuration

```bash
sudo ./confman.sh apply configs/config.yaml
```

Run it **again** and every item shows `[OK]`, with the summary `9 already correct, 0 changed, 0 failed`. This is *idempotency*: running it any number of times gives the same result.

### See the changes for yourself

```bash
getent passwd alice bob              # users, with their shells
id alice                             # alice is in the group developers
cat /etc/environment                 # APP_ENV="production", APP_PORT="8080"
cat /etc/motd
ls -l /etc/confman-demo/app.conf     # -rw-r----- root developers
dpkg -l curl tree htop | tail -3     # ii = installed
sudo su - alice -c 'echo $APP_ENV'   # a new login session sees the variable
journalctl -t confman | tail -3      # apply also writes to the system log
```

> `/etc/environment` is read when someone **logs in**, so your current terminal won't show `APP_ENV`. Open a new login (the `su -` line above), or log out and back in.
> In WSL, run `wsl --shutdown` in Windows PowerShell and then reopen Ubuntu.

---

## 6. Check for drift

```bash
sudo ./confman.sh check configs/config.yaml
echo "exit code: $?"         # 0 = no drift
```

You get a table (RESOURCE / EXPECTED / ACTUAL / STATUS). A copy is saved in `logs/drift_<date-time>.txt`.

---

## 7. Create drift, detect it, fix it

```bash
sudo bash demo/break_things.sh               # changes things by hand
sudo ./confman.sh check configs/config.yaml  # shows the DRIFT rows, exit code 1
sudo ./confman.sh apply configs/config.yaml  # fixes them
sudo ./confman.sh check configs/config.yaml  # clean again, exit code 0
```

`break_things.sh` changes six things:
- alice's shell
- alice's group
- `APP_ENV`
- `/etc/motd`
- the mode of `app.conf`
- the `tree` package

Five resources drift, because the shell and group changes are both on `user:alice`. `check` reports all five.

For a changed file, the **Drift details** section shows *which lines* changed, as a diff:

```
  file:/etc/motd
      expected: content sha256:9b1c22f0, mode 644, owner root
      actual:   content sha256:4e7a01d3, mode 644, owner root
        | --- wanted (config)
        | +++ actual (/etc/motd)
        | -Welcome to this server.
        | -This file is managed by confman: do not edit by hand.
        | +Hacked by someone
```

Lines starting with `-` are what the config wants, and lines starting with `+` are what is in the file now.

### Only some sections

```bash
sudo ./confman.sh check configs/config.yaml --only users,env
sudo ./confman.sh apply configs/config.yaml --only files
```

---

## 8. HTML and JSON reports

`check` can save its report in three formats:

```bash
sudo ./confman.sh check configs/config.yaml --format html                 # logs/drift_<time>.html
sudo ./confman.sh check configs/config.yaml --format html --output report.html
sudo ./confman.sh check configs/config.yaml --format json                 # logs/drift_<time>.json
sudo ./confman.sh check configs/config.yaml --format json --output - | python3 -m json.tool
```

- **HTML** is a self-contained web page: summary cards, a coloured table, and the file diffs. Open it in a browser:
  - on Ubuntu desktop: `xdg-open report.html`
  - in WSL: `explorer.exe report.html`, or open `\\wsl$\Ubuntu\home\<you>\confman\report.html` in Windows
- **JSON** is for other programs, scripts and dashboards. `--output -` prints *only* the JSON, so it can be piped:

  ```bash
  sudo ./confman.sh check configs/config.yaml --format json --output - | python3 -c \
    'import json,sys; d=json.load(sys.stdin); print(d["summary"])'
  ```

- `--quiet` prints only a one-line summary plus one line per drifted item, which is useful in scripts.

---

## 9. Removing things: `state: absent`

Any user, package, env variable or file can be marked `state: absent`, and `apply` then **removes** it. `configs/remove_demo.yaml` undoes most of the demo this way:

```bash
cat configs/remove_demo.yaml
sudo ./confman.sh apply configs/remove_demo.yaml --dry-run     # what would be removed
sudo ./confman.sh apply configs/remove_demo.yaml               # remove it
sudo ./confman.sh apply configs/remove_demo.yaml               # again: everything "already absent"
```

Safety rules:
- **Users:** the home folder is kept. confman refuses to remove `root`, system accounts (UID below 1000) and the user who ran `sudo`.
- **Files:** a backup is saved in `/var/backups/confman/` before the file is deleted. Directories are never removed.
- **Packages:** removed with `apt-get remove`, which keeps their config files.

Afterwards, run `sudo ./confman.sh apply configs/config.yaml` to bring everything back.

---

## 10. Services example: a web server

The `services` section starts, stops, enables and disables systemd services. `watch` restarts a service when one of its config files changes during an apply. `configs/webserver.yaml` installs nginx, writes a page and an nginx setting, and keeps nginx running:

```bash
sudo ./confman.sh apply configs/webserver.yaml
curl -s http://localhost | head -3                 # "Hello from confman"
sudo ./confman.sh check configs/webserver.yaml     # service:nginx running, enabled → OK
```

Try the drift and `watch` behaviour:

```bash
sudo systemctl stop nginx
sudo ./confman.sh check configs/webserver.yaml     # service:nginx → DRIFT (stopped)
sudo ./confman.sh apply configs/webserver.yaml     # starts it again

nano configs/webserver.yaml                        # change "server_tokens off;" to "server_tokens on;"
sudo ./confman.sh apply configs/webserver.yaml     # "restarted because /etc/nginx/conf.d/confman.conf changed"
```

Remove it all with `sudo ./confman.sh apply configs/webserver_remove.yaml`.

> **WSL:** services need systemd. Recent Ubuntu versions in WSL turn it on by default. If `ls /run/systemd/system` says *No such file*, enable it:
> 1. Add these lines to `/etc/wsl.conf`:
>    ```
>    [boot]
>    systemd=true
>    ```
> 2. Run `wsl --shutdown` in Windows PowerShell.
> 3. Reopen Ubuntu.
>
> Without systemd, confman says clearly that the services can't be managed, and everything else still works.
> Port 80 must be free. If Apache is installed, stop it first: `sudo systemctl stop apache2`.

---

## 11. Scheduled drift checks (cron)

```bash
sudo ./confman.sh schedule configs/config.yaml --every 15     # check every 15 minutes
cat /etc/cron.d/confman-config                                # the cron job it wrote
```

Each run's output goes to `logs/cron.log`, and the result also goes to the system log:

```bash
journalctl -t confman --since "1 hour ago"
# or:  grep confman /var/log/syslog
```

**Self-healing mode** runs `apply` instead of `check`, so drift is repaired automatically:

```bash
sudo ./confman.sh schedule configs/config.yaml --every 30 --fix
```

To try it out:
1. Run `sudo bash demo/break_things.sh`.
2. Wait for the next run (`--every 1` is handy for a quick test).
3. Run `sudo ./confman.sh check configs/config.yaml`. It is clean again.

Remove the jobs:

```bash
sudo ./confman.sh unschedule configs/config.yaml   # one config
sudo ./confman.sh unschedule                        # all confman jobs
```

`--every` accepts minutes from 1 to 59, or whole hours: `60`, `120`, … up to `1440` (once a day).

> **WSL:** cron may not be running. Start it with `sudo service cron start`. `schedule` warns you if cron isn't running.

---

## 12. Full automatic test on real Ubuntu (recommended)

```bash
sudo bash tests/integration_ubuntu.sh
```

This runs everything for real with *separate* test resources:
- users `cmtest_ann` and `cmtest_ben`
- the package `sl`
- `CONFMAN_TEST_*` variables
- files under `/tmp/confman-it`

It covers:
- validate, dry run, apply, apply again, check
- break things, then check, apply and check again
- JSON and HTML reports, and content diffs
- `--quiet` and `state: absent`
- schedule and unschedule
- services, where systemd and cron are running

It ends with about 60 `PASS` lines, then removes everything it created, even if a test fails. Your demo config is not touched.

---

## 13. Live demo for the presentation

```bash
sudo bash demo/demo.sh
```

The demo pauses before each of its 13 steps; press **Enter** to go on:

| Step | What it shows |
|---|---|
| 1–2 | the config, then validating a good and a broken config |
| 3–5 | dry run, apply, then apply again (idempotency) |
| 6–8 | check, then manual changes ("someone broke the server"), then check showing the drift and diff |
| 9–10 | apply fixes it, then check is clean |
| 11 | HTML report (`/tmp/confman-report.html`) and JSON output |
| 12 | scheduling with cron, then unscheduling |
| 13 | `state: absent` (dry run of `remove_demo.yaml`) |

Run step 14 first if you applied the config earlier, so the demo starts from a clean machine. Open the HTML report from step 11 in a browser during the demo, because it is the most visual part.

---

## 14. Undo everything (cleanup)

```bash
sudo bash demo/cleanup.sh              # asks for confirmation
sudo bash demo/cleanup.sh --packages   # also removes tree and htop
```

This removes:
- users alice and bob, with their home folders
- the group developers
- `APP_ENV` and `APP_PORT`
- `/etc/confman-demo`
- any confman cron jobs

It also restores the original `/etc/motd`, or deletes it if confman created it. Backups stay in `/var/backups/confman/`. If you tried the web server, also run `sudo ./confman.sh apply configs/webserver_remove.yaml`.

> ⚠️ If you already had your *own* user called `alice` or `bob`, don't run the cleanup script. Remove the demo changes by hand instead.

---

## Writing your own config

Copy the demo and edit it:

```bash
cp configs/config.yaml configs/my.yaml
nano configs/my.yaml
./confman.sh validate configs/my.yaml
./confman.sh apply configs/my.yaml --dry-run
sudo ./confman.sh apply configs/my.yaml
```

Format rules:
- Indent with **spaces**, never tabs.
- `- ` starts an item, and the item's other fields line up under its first key.
- Quotes are optional, but put a value in quotes if it contains ` #`.

| Section | Fields (first is required) |
|---|---|
| `users` | `name`, `shell`, `home`, `groups` (comma-separated, e.g. `sudo,docker`), `state` |
| `packages` | `name`, `state` |
| `env` | `key`, `value` (required unless absent), `state` |
| `files` | `path`, plus at least one of `content` (whole file; `\n` = new line) or `line` (one line that must be present), `mode` (e.g. `644`), `owner` (`user` or `user:group`); `state` |
| `services` | `name`, plus `running` (`yes`/`no`) and/or `enabled` (`yes`/`no`), `watch` (comma-separated files) |

`state` is `present` (the default) or `absent`. An absent item may only give its name (`name`, `key` or `path`).

Sections run in this order: **users → packages → env → files → services**. So a package is installed before its config file is written, and the service starts last.

---

## Command reference

```
./confman.sh <command> [config-file] [options]

Commands:  apply | check | validate | schedule | unschedule | help
Options:   -n/--dry-run          -o/--only users,packages,env,files,services
           -f/--format text|json|html   --output FILE|-   --no-report
           -q/--quiet            --every MINUTES   --fix
           -v/--verbose          -h/--help         -V/--version
```

| Exit code | Meaning |
|---|---|
| 0 | success / no drift |
| 1 | `check` found drift |
| 2 | bad arguments or invalid config |
| 3 | needs root (use `sudo`) |
| 4 | some changes failed, or another `apply` is running |

| File | What's in it |
|---|---|
| `logs/confman.log` | a timestamped log of every run, with the output of every command run |
| `logs/drift_*.txt` / `.json` / `.html` | saved drift reports |
| `logs/cron.log` | the output of scheduled runs |
| `/var/backups/confman/` | a copy of each file before confman changed or deleted it (`*.orig` = the very first original; `*.created` = confman made the file) |
| `/etc/cron.d/confman-*` | cron jobs made by `schedule` |
| system log (`journalctl -t confman`) | one line per apply that changed something, and per check |

---

## Troubleshooting

| Problem | Fix |
|---|---|
| `bad interpreter: /bin/bash^M` | Windows line endings: run the `sed -i 's/\r$//' …` command from step 1 |
| `Permission denied` running `./confman.sh` | `chmod +x confman.sh`, or run `bash confman.sh …` |
| `'apply' must be run as root` | put `sudo` in front |
| `package … could not be installed` | check the internet connection; another apt may be running (wait for it, or for `unattended-upgrades` to finish); check the package name with `apt-cache policy <name>` |
| `Another confman apply is already running` | wait for it to finish; the lock is freed automatically when it exits |
| A variable doesn't appear in my shell | `/etc/environment` is read at login: log out and in again, or `sudo su - <user> -c 'env'` |
| `logs/confman.log` belongs to root | runs under `sudo` create it as root. Later runs without sudo still work but skip writing the log. Fix with `sudo chown -R $USER logs` |
| `service …: systemd is not running` | see the WSL note in step 10, or leave out the `services` section |
| `unit nginx.service not found` | the service's package isn't installed; put it in `packages:` (packages run before services) |
| nginx doesn't start | `sudo systemctl status nginx` and `sudo nginx -t`; port 80 may already be in use |
| The scheduled check never runs | start cron with `sudo service cron start`; check `cat /etc/cron.d/confman-*` and `logs/cron.log` |
| `user … not removed: it is a system account` | on purpose: confman never removes root, users with UID below 1000, or the user running sudo |
| How to see what went wrong | add `--verbose`, and read `logs/confman.log` |
| The new users can't log in | confman creates accounts without a password. Set one with `sudo passwd alice` |
