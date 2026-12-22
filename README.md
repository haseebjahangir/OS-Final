# confman: a Configuration Management Tool in Bash

![Bash](https://img.shields.io/badge/language-Bash-4EAA25)
![Platform](https://img.shields.io/badge/platform-Ubuntu%20%7C%20Debian-E95420)
![Area](https://img.shields.io/badge/area-Infrastructure%20as%20Code-1f6feb)

**confman** (short for *configuration manager*) reads a YAML-like file that describes how a Linux machine should look, makes the machine match it, and reports **configuration drift**: anything that no longer matches.

It is written in pure Bash, with no extra software to install. It was built as an Operating Systems Lab project.

## Contents

- [The problem it solves](#the-problem-it-solves)
- [Features](#features)
- [Quick start](#quick-start)
- [How to use it](#how-to-use-it)
- [Writing a config file](#writing-a-config-file)
- [Sample output](#sample-output)
- [How it works](#how-it-works)
- [Project structure](#project-structure)
- [Testing](#testing)
- [Guided demo](#guided-demo)
- [Command reference](#command-reference)
- [Troubleshooting](#troubleshooting)
- [Limitations](#limitations)
- [More documentation](#more-documentation)

## The problem it solves

Setting up a Linux server by hand means typing many commands: create users, install packages, set variables, edit files. That is slow, hard to repeat and easy to get wrong. Later, people change things by hand, and the server slowly moves away from its intended setup. This is **configuration drift**.

With confman, you write the intended setup once, in a file:

- `apply` makes the machine match the file.
- `check` tells you what has changed since.

This approach is called **Infrastructure as Code**. Ansible, Puppet and Chef are professional tools based on the same idea.

## Features

**Manages five kinds of settings**

| Section | What it manages |
|---|---|
| `users` | user accounts, login shells, home folders and groups |
| `packages` | installed software, through apt, dnf or yum |
| `env` | system-wide variables in `/etc/environment` |
| `files` | file content, single lines, permissions and ownership |
| `services` | systemd services: running, enabled at boot, restarted when a config file changes |

**Reports drift clearly**
- A table of expected and actual values, with the exact lines that changed in a file
- Reports in text, JSON or HTML
- Scheduled checks with cron, and optional automatic repair

**Safe to run**
- **Idempotent:** it checks before it changes, so a second run changes nothing
- **Validates first:** a config with mistakes is rejected before anything is touched
- **Dry run:** shows what would change, without root
- **Backups** of every existing file before it is edited or deleted
- **Atomic writes**, so a file is never left half written
- **Locking**, so two applies cannot run at once
- **Safe removal:** it never removes root, system accounts or the user running `sudo`

## Quick start

You need Ubuntu or Debian, Bash 4.4 or newer, `sudo` rights, and internet access for installing packages.

```bash
git clone https://github.com/haseebjahangir/OS-Final.git confman
cd confman
chmod +x confman.sh tests/*.sh demo/*.sh

./confman.sh validate configs/config.yaml          # 1. check the config file
./confman.sh apply configs/config.yaml --dry-run   # 2. see what would change
sudo ./confman.sh apply configs/config.yaml        # 3. make the changes
sudo ./confman.sh check configs/config.yaml        # 4. check for drift
```

> **What the demo config changes:** it adds the users `alice` and `bob`, the group `developers`, the packages `curl`, `tree` and `htop`, two variables in `/etc/environment`, and the files `/etc/motd` and `/etc/confman-demo/app.conf`.
>
> Undo it with `sudo bash demo/cleanup.sh`. **The cleanup deletes the users `alice` and `bob` with their home folders**, so don't use the demo on a machine that has real users with those names. A virtual machine is best.

## How to use it

### See drift detection in action

```bash
sudo ./confman.sh apply configs/config.yaml    # set everything up
sudo bash demo/break_things.sh                 # change things by hand
sudo ./confman.sh check configs/config.yaml    # finds 5 drifted items, exit code 1
sudo ./confman.sh apply configs/config.yaml    # repairs them
sudo ./confman.sh check configs/config.yaml    # clean again, exit code 0
```

### Save a report

```bash
sudo ./confman.sh check configs/config.yaml --format html                 # saved in logs/
sudo ./confman.sh check configs/config.yaml --format json --output -      # printed on screen
```

### Handle only some sections

```bash
sudo ./confman.sh check configs/config.yaml --only users,env
```

### Check automatically

```bash
sudo ./confman.sh schedule configs/config.yaml --every 15          # check every 15 minutes
sudo ./confman.sh schedule configs/config.yaml --every 30 --fix    # repair drift automatically
sudo ./confman.sh unschedule configs/config.yaml                   # stop
journalctl -t confman                                              # see the results
```

### Set up a web server

```bash
sudo ./confman.sh apply configs/webserver.yaml           # nginx with a page at http://localhost
sudo ./confman.sh apply configs/webserver_remove.yaml    # remove it
```

## Writing a config file

```yaml
users:
  - name: alice
    shell: /bin/bash
    groups: developers
  - name: olduser
    state: absent              # make sure this user does not exist

packages:
  - name: nginx

env:
  - key: APP_ENV
    value: production

files:
  - path: /etc/nginx/conf.d/site.conf
    content: "server_tokens off;"
    mode: 644
    owner: root

services:
  - name: nginx
    running: yes
    enabled: yes
    watch: /etc/nginx/conf.d/site.conf    # restart nginx when this file changes
```

| Section | Required | Optional |
|---|---|---|
| `users` | `name` | `shell`, `home`, `groups` (comma-separated), `state` |
| `packages` | `name` | `state` |
| `env` | `key`, `value` | `state` |
| `files` | `path` and at least one setting | `content` (whole file) or `line` (one line), `mode`, `owner`, `state` |
| `services` | `name`, and `running` or `enabled` | `watch` |

Rules:
- Indent with spaces, never tabs. Line up an item's fields under its first one.
- `state` is `present` (the default) or `absent`. An absent item gives only its name, key or path.
- In `content`, write `\n` for a new line.
- Put a value in quotes if it contains ` #`.

Always run `validate` and a dry run before applying a new config.

## Sample output

A second `apply` changes nothing:

```text
== Environment variables (2) in /etc/environment ==
[OK]      env APP_ENV is already "production"
[OK]      env APP_PORT is already "8080"

== Files (1) ==
[OK]      file /etc/motd is already correct

== Summary ==
[INFO]    3 already correct, 0 changed, 0 failed
```

After someone edits things by hand, `check` shows what changed:

```text
Total: 3 checked, 1 compliant, 2 drifted

Drift details:
  env:APP_ENV
      expected: "production"
      actual:   "staging"
  file:/etc/motd
      expected: content sha256:96b23962
      actual:   content sha256:3507295d
        | --- wanted (config)
        | +++ actual (/etc/motd)
        | @@ -1,2 +1 @@
        | -Welcome to this server.
        | -This file is managed by confman.
        | +Hacked by someone
```

A broken config is rejected, with line numbers:

```text
[ERROR]   configs/broken.yaml: line 5: invalid user name 'Alice' (lowercase letters, digits, _ or -; max 32)
[ERROR]   configs/broken.yaml: line 6: shell for 'Alice' must be an absolute path, got 'bin/bash'
[ERROR]   configs/broken.yaml: line 8: bad indentation: expected 4 spaces, found 5
```

## How it works

```mermaid
flowchart LR
    A[Config file] --> B[Read and validate]
    B -->|mistakes found| X[Stop, exit code 2]
    B -->|valid| C[Compare with the real system]
    C --> D["apply: ensure_* functions"]
    C --> E["check: check_* functions"]
    D --> F[System matches the config]
    E --> G[Drift report]
```

1. **Read.** The parser reads the file line by line, matches each line with regular expressions, and stores the values in an associative array, such as `CFG["users.0.name"]="alice"`.
2. **Validate.** Names, paths, modes and duplicates are checked. Every mistake is listed, and nothing is changed if there is one.
3. **Compare.** Each module reads the real state with standard Linux commands.
4. **Fix or report.** `ensure_*` functions change only what differs. `check_*` functions only record it. Both use the same comparison, so they always agree.

| Resource | Reads the state with | Changes it with |
|---|---|---|
| User | `getent`, `id` | `useradd`, `usermod`, `groupadd`, `userdel` |
| Package | `dpkg-query` or `rpm` | `apt-get`, `dnf` or `yum` |
| Variable | reading `/etc/environment` | `awk`, then `mv` |
| File | `cmp`, `grep`, `stat` | temporary file and `mv`, `chmod`, `chown` |
| Service | `systemctl is-active`, `is-enabled` | `systemctl start`, `stop`, `enable`, `disable`, `restart` |

Sections always run in this order: users, packages, env, files, services. A package is installed before its config file is written, and its service starts last.

## Project structure

```text
confman.sh                   main script: commands, options, order of work
lib/
  parser.sh                  reads and validates the config file
  users.sh                   users and groups
  packages.sh                packages
  env.sh                     environment variables
  files.sh                   files
  services.sh                systemd services
  drift.sh                   drift results and reports (text, JSON, HTML)
  common.sh                  dry run, backups, counters, system log
  logger.sh                  coloured output and log file
configs/
  config.yaml                demo config
  remove_demo.yaml           removes most of the demo with 'state: absent'
  webserver.yaml             nginx example with a service
  webserver_remove.yaml      removes the nginx example
  broken.yaml                invalid on purpose, to show validation
  test_integration.yaml      used by the integration test
demo/
  demo.sh                    guided demo in 13 steps
  break_things.sh            creates drift on purpose
  cleanup.sh                 undoes the demo
tests/
  run_all.sh                 runs every unit test
  test_*.sh                  unit tests, one file per module
  integration_ubuntu.sh      full test with real system commands
logs/                        log file and saved reports
```

## Testing

**Unit tests** need no root and change nothing on the machine:

```bash
bash tests/run_all.sh
```

There are about 290 tests in 8 files. In Bash, a function is used before a program with the same name. The tests use this to replace `useradd`, `apt-get`, `systemctl` and others with fake versions that work on temporary files.

**Integration test**, with real users, packages and files:

```bash
sudo bash tests/integration_ubuntu.sh
```

It uses its own test names (`cmtest_*`), covers applying, drift, repair, reports, removal and scheduling, and removes what it created. The last line shows how many checks passed and failed.

## Guided demo

```bash
sudo bash demo/demo.sh       # press Enter to move through 13 steps
sudo bash demo/cleanup.sh    # undo everything afterwards
```

## Command reference

```text
./confman.sh <command> [config-file] [options]
```

| Command | What it does | Root? |
|---|---|---|
| `validate` | checks the config file only | no |
| `apply` | makes the system match the config | yes, except with `--dry-run` |
| `check` | reports drift and changes nothing | yes |
| `schedule` | runs `check` automatically with cron | yes |
| `unschedule` | removes the cron job | yes |
| `help` | shows the help | no |

| Option | Meaning |
|---|---|
| `-n`, `--dry-run` | show what `apply` would change |
| `-o`, `--only SECTIONS` | handle only these sections, separated by commas |
| `-f`, `--format FORMAT` | report format: `text`, `json` or `html` |
| `--output FILE` | save the report to this file; `-` prints it |
| `--no-report` | do not save a report |
| `--every MINUTES` | how often a scheduled job runs (default 30) |
| `--fix` | the scheduled job repairs drift |
| `-q`, `--quiet` | print only warnings, errors and a short summary |
| `-v`, `--verbose` | show more detail |

| Exit code | Meaning |
|---|---|
| 0 | success, or no drift |
| 1 | drift found |
| 2 | wrong arguments or an invalid config |
| 3 | root is needed |
| 4 | some changes failed, or another `apply` is running |

## Troubleshooting

| Problem | Fix |
|---|---|
| `Permission denied` | `chmod +x confman.sh tests/*.sh demo/*.sh` |
| `bad interpreter: /bin/bash^M` | Windows line endings: `sed -i 's/\r$//' confman.sh lib/*.sh tests/*.sh demo/*.sh configs/*.yaml` |
| `'apply' must be run as root` | put `sudo` in front of the command |
| A package cannot be installed | check the internet connection, or wait for another apt to finish |
| A variable is empty in the terminal | `/etc/environment` is read at login, so log out and in again |
| `systemd is not running` | the `services` section needs systemd |
| Anything else | read `logs/confman.log`, or add `--verbose` |

## Limitations

- Supports only a small part of YAML, without nested structures
- Creates users without a password
- Installs packages one at a time, without choosing versions
- Needs systemd to manage services

## More documentation

- [HOW_TO_RUN.md](HOW_TO_RUN.md): a detailed guide to running every feature
- [HOW_IT_WORKS.md](HOW_IT_WORKS.md): the design, each module and the operating system concepts
- [PROJECT_REQUIREMENTS.md](PROJECT_REQUIREMENTS.md): the assignment
- [PROJECT_PLAN.md](PROJECT_PLAN.md): the build plan
