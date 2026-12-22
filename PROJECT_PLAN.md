# Configuration Management Tool — Build Plan

> Bash · Infrastructure as Code · 25 marks
> Requirements: [PROJECT_REQUIREMENTS.md](PROJECT_REQUIREMENTS.md)

## Status: all 10 phases built

| Phase | Status |
|---|---|
| 1 Setup | ✅ `confman.sh`, `lib/logger.sh` |
| 2 Parser | ✅ `lib/parser.sh`, `configs/broken.yaml` |
| 3 Users | ✅ `lib/users.sh` |
| 4 Env vars | ✅ `lib/env.sh` |
| 5 Packages | ✅ `lib/packages.sh` |
| 6 Files | ✅ `lib/files.sh`, with backups in `lib/common.sh` |
| 7 Drift report | ✅ `lib/drift.sh` |
| 8 Polish | ✅ dry run, `--only`, `--verbose`, `flock` lock, traps, exit code 4 |
| 9 Testing | ✅ unit tests (`tests/run_all.sh`) + `tests/integration_ubuntu.sh` |
| 10 Docs and demo | ✅ `README.md`, `HOW_TO_RUN.md`, `HOW_IT_WORKS.md`, `demo/` |

## Version 2 additions (the "extras" from section 11, and more)

| Addition | Where |
|---|---|
| `state: absent` for users, packages, env and files, with removal safety rules | `lib/parser.sh`, every module, `configs/remove_demo.yaml` |
| `services` section: systemd running/enabled, `watch` restarts | `lib/services.sh`, `configs/webserver.yaml` |
| Line-by-line diff for changed file content in drift details | `lib/files.sh`, `lib/drift.sh` |
| JSON and HTML reports, `--output`, `--quiet` | `lib/drift.sh`, `confman.sh` |
| `schedule` / `unschedule` cron jobs, self-healing `--fix`, syslog | `confman.sh`, `lib/common.sh` |
| 288 unit tests in 8 files, including a CLI test; extended integration test; 13-step demo | `tests/`, `demo/` |

Changes made while building:
- Sections are applied in the order users → packages → env → files → services.
- Backups go to `/var/backups/confman/`.
- The demo config edits `/etc/confman-demo/app.conf` instead of `sshd_config`, so it is safe to run on your own machine.
- Exit code 4 was added for "some changes failed".
- `apply --dry-run` does not need root.

The rest of this document is the original plan.

## 1. What we are building

A command-line tool, `confman`, that:

- reads a desired-state file (`config.yaml`, written in a simple YAML-like format),
- **applies** it: creates users, sets environment variables, installs packages and edits files,
- **checks** it: reports *drift*, meaning each place where the real system no longer matches the config,
- is **idempotent**: running `apply` twice changes nothing the second time, because every function checks the current state before it acts.

```
sudo ./confman.sh apply  config.yaml     # make the system match the config
sudo ./confman.sh check  config.yaml     # report drift, change nothing
     ./confman.sh validate config.yaml   # syntax check only
sudo ./confman.sh apply  config.yaml --dry-run   # show what would change
```

## 2. Environment

Bash system tools (`useradd`, `apt`, `/etc/environment`) need **Linux**. This PC runs Windows, so we will use one of:

- **WSL (Ubuntu)**, recommended: `wsl --install -d Ubuntu`
- or an Ubuntu VirtualBox VM (safer for demos, because the tool really creates users and installs packages)

Test on a VM or WSL only, never on a machine you care about.

## 3. Config file format (YAML-like)

We parse a *restricted* YAML subset in pure Bash, with no `yq` or Python dependency. Sections, then `- ` list items, then `key: value` pairs.

```yaml
# config.yaml: desired system state

users:
  - name: alice
    shell: /bin/bash
    groups: sudo
  - name: bob
    shell: /bin/sh

env:
  - key: APP_ENV
    value: production
  - key: JAVA_HOME
    value: /usr/lib/jvm/default-java

packages:
  - name: curl
  - name: tree
  - name: htop

files:
  - path: /etc/motd
    content: "Welcome — managed by confman"
    mode: 644
    owner: root
  - path: /etc/ssh/sshd_config
    line: "PermitRootLogin no"      # make sure this line is present
```

**Parser rules:** skip comments and blank lines; a line with no indent ending in `:` starts a section; a line starting with `- ` starts a new item; indented `key: value` lines add fields to the current item; strip surrounding quotes. The parser fills Bash arrays (`USERS_NAME[i]`, `USERS_SHELL[i]`, …) or an associative array keyed `section.index.field`.

## 4. Project structure

```
os project/
├── confman.sh              # entry point: argument parsing and dispatch
├── lib/
│   ├── logger.sh           # log_info / log_ok / log_warn / log_error, colours, log file
│   ├── parser.sh           # parse_config, validate_config
│   ├── users.sh            # ensure_user, check_user
│   ├── env.sh              # ensure_env, check_env
│   ├── packages.sh         # ensure_package, check_package
│   ├── files.sh            # ensure_file, ensure_line, check_file
│   └── drift.sh            # drift collection and the report
├── configs/
│   ├── config.yaml         # main demo config
│   └── broken.yaml         # invalid file to demo validation
├── tests/
│   └── test_confman.sh     # automated tests
├── logs/                   # confman.log written here
├── PROJECT_REQUIREMENTS.md
├── PROJECT_PLAN.md
└── README.md               # usage and report
```

## 5. Function design

Every resource type gets a matched pair of functions: **`ensure_*`** (apply) and **`check_*`** (drift). Both use the same test, so `apply` and `check` always agree.

| Resource | Detect current state | Apply (`ensure_*`) |
|---|---|---|
| User | `id -u "$name"`, `getent passwd` (shell), `id -nG` (groups) | `useradd -m -s`, `usermod -s`, `usermod -aG` |
| Env var | `grep "^KEY=" /etc/environment` | append the line, or replace it with `sed -i` |
| Package | `dpkg -s "$pkg"` (or `rpm -q`, chosen by `detect_pkg_manager`) | `apt-get install -y` / `dnf install -y` |
| File content | `cmp` / `sha256sum` against the desired content | write the content to a temp file, then `mv` |
| File line | `grep -qxF "$line" "$path"` | `echo "$line" >> "$path"` |
| File mode/owner | `stat -c '%a %U'` | `chmod`, `chown` |

Each `ensure_*` prints and logs one of: `[OK] already correct` · `[CHANGED] fixed` · `[FAILED] error`.
Each `check_*` records a drift entry: `resource | expected | actual`.

**Shared helpers:** `require_root`, `detect_pkg_manager`, `run_cmd` (honours `--dry-run`), `backup_file` (copies to `file.bak.<timestamp>` before an edit), and `trap` cleanup for temp files.

## 6. Drift report

`check` writes a table and exits with a code that scripts can use:

```
=== Configuration Drift Report — 2026-12-17 14:02 ===
RESOURCE              EXPECTED                 ACTUAL            STATUS
user:alice            exists, /bin/bash        exists, /bin/sh   DRIFT
user:bob              exists                   exists            OK
env:APP_ENV           production               staging           DRIFT
package:htop          installed                missing           DRIFT
file:/etc/motd        sha 3fa1…                sha 9c2e…         DRIFT
-----------------------------------------------------------------
Total: 5 checked · 1 compliant · 4 drifted
```

Exit codes: `0` no drift · `1` drift found · `2` config error · `3` not run as root.
Optionally the report is also saved to `logs/drift_<timestamp>.txt`.

## 7. Build phases

| # | Phase | Output | Done when |
|---|---|---|---|
| 1 | **Setup** | WSL or VM, folder skeleton, `logger.sh`, `confman.sh` with `usage` and `case` dispatch | `./confman.sh --help` prints usage |
| 2 | **Parser** | `parser.sh` with `parse_config` and `validate_config`, sample configs | `validate` accepts `config.yaml` and rejects `broken.yaml` with a line number |
| 3 | **Users** | `ensure_user` / `check_user` | `apply` creates alice and bob; a second run reports all OK |
| 4 | **Env vars** | `ensure_env` / `check_env` | variables appear in `/etc/environment`, with no duplicate lines |
| 5 | **Packages** | `ensure_package` / `check_package`, `detect_pkg_manager` | missing packages install, installed ones are skipped |
| 6 | **Files** | `ensure_file`, `ensure_line`, `check_file`, backups | content, line, mode and owner enforced; a backup is made before each change |
| 7 | **Drift report** | `drift.sh`, `check` command, exit codes | change something by hand, and `check` flags exactly that |
| 8 | **Polish** | `--dry-run`, `--verbose`, colours, log file, error handling (`set -euo pipefail`, `trap`) | all flags work, errors are clear |
| 9 | **Testing** | `tests/test_confman.sh` | all tests pass (see section 8) |
| 10 | **Docs and demo** | README, screenshots, demo script | ready to present |

## 8. Testing plan

| Test | Steps | Expected |
|---|---|---|
| Fresh apply | apply on a clean VM | every item `[CHANGED]` |
| Idempotency | apply a second time | every item `[OK]`, nothing changed |
| Drift: user | `sudo usermod -s /bin/sh alice`, then check | 1 drift on `user:alice` |
| Drift: env | edit `/etc/environment` by hand | drift on that key |
| Drift: package | `sudo apt remove tree`, then check | drift on `package:tree` |
| Drift: file | `echo hacked > /etc/motd`, then check | drift on the file |
| Fix drift | apply after the drift tests | the following check exits `0` |
| Dry run | `apply --dry-run` with drift present | prints the planned changes, changes nothing |
| Bad config | `validate broken.yaml` | error with a line number, exit `2` |
| Not root | apply without sudo | clear message, exit `3` |

Check the scripts with `shellcheck` too (`sudo apt install shellcheck`).

## 9. Mapping to the marks (25)

| Criterion (likely) | Where we cover it |
|---|---|
| Shell functions and modular code | `lib/*.sh`, `ensure_*` / `check_*` pairs |
| Config file parsing | `parser.sh`, validation with line numbers |
| Conditionals and state checks | every function checks before it acts (idempotency) |
| System settings applied (users, env, packages, files) | phases 3 to 6 |
| Drift detection and reporting | `check` command, report table, exit codes |
| Automation and robustness | one-command apply, `--dry-run`, logging, backups, error handling |
| Testing, documentation and demo | test script, README, live demo |

## 10. Live demo script (about 5 minutes)

1. Show `config.yaml` and explain the desired state.
2. `validate` the good file, then the broken one.
3. `apply --dry-run`, then `apply`: show the changes.
4. `apply` again: everything is `[OK]` (idempotency).
5. Break things by hand (change alice's shell, remove a package, edit `/etc/motd`).
6. `check`: the drift report shows exactly those three items.
7. `apply`: drift fixed; `check` is clean, with exit code `0`.

## 11. Extras if time allows

- `remove` / `state: absent` support (delete users, uninstall packages)
- Services section (`systemctl enable/start`)
- HTML or JSON drift report
- Scheduled drift checks with `cron`
