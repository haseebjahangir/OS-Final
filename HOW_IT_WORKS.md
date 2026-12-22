# How confman Works

This document explains what the project does, the ideas behind it, how the code is organised, and what happens step by step when you run it. It also lists the operating-system and shell concepts the project uses, which is useful for the viva.

---

## 1. What the project is

**confman** is a configuration management tool written in pure Bash. It is a small version of tools like Ansible, Puppet or Chef, and belongs to the **Infrastructure as Code** area.

Instead of typing commands by hand (`useradd …`, `apt install …`, editing files, `systemctl start …`), you **describe how the machine should look** in a config file. confman then makes the machine look like that:

```yaml
users:
  - name: alice
    shell: /bin/bash
packages:
  - name: nginx
services:
  - name: nginx
    running: yes
```

Its commands:

| Command | What it does |
|---|---|
| `validate` | Reads the config and reports every mistake, with line numbers |
| `apply` | Makes the system match the config: creates or removes users, installs or removes packages, sets environment variables, writes or deletes files, starts or stops services |
| `check` | Compares the system with the config and reports **drift**, meaning everything that no longer matches. It changes nothing. The report can be saved as text, JSON or HTML |
| `schedule` / `unschedule` | Set up (or remove) a cron job that runs `check`, or `apply` with `--fix`, automatically |

### The key ideas

1. **Desired state (declarative).** The config says *what* you want ("alice exists with bash", "telnet is not installed"), not *how* to do it ("run useradd"). confman works out the how.
2. **Present and absent.** Every item is either `present` (the default) or `absent`. Describing what must *not* be on a machine is just as important as describing what must.
3. **Idempotency.** Running `apply` once or ten times gives the same result. Before every change confman checks the current state, and it changes only what is different. A second run reports `0 changed`.
4. **Configuration drift.** Over time people change servers by hand: someone edits a file or stops a service. The system then *drifts* away from its intended state. `check` finds those differences, even showing which lines of a file changed, and `apply` puts them right. A scheduled job can do this automatically ("self-healing").
5. **Safety.** It validates before acting, has a dry-run mode, backs up files before editing or deleting them, writes files atomically, refuses to remove system accounts, allows only one run at a time, logs everything (including to the system log), and uses clear exit codes.

---

## 2. Project layout

```
confman.sh               entry point: options, commands, order of work
lib/
  logger.sh              coloured output, quiet mode, log file
  parser.sh              reads and validates the YAML-like config
  common.sh              run_cmd (dry run), counters, backups, syslog, helpers
  drift.sh               collects check results; text / JSON / HTML reports
  users.sh               users section    (ensure_user / check_user)
  packages.sh            packages section (ensure_package / check_package)
  env.sh                 env section      (ensure_env / check_env)
  files.sh               files section    (ensure_file / check_file)
  services.sh            services section (ensure_service / check_service)
configs/
  config.yaml            demo desired state
  remove_demo.yaml       undoes the demo with 'state: absent'
  webserver.yaml         nginx + web page + service with 'watch'
  webserver_remove.yaml  undoes webserver.yaml
  broken.yaml            invalid config with 12 planted mistakes
  test_integration.yaml  used by the Ubuntu integration test
tests/
  run_all.sh             runs all unit tests, prints totals
  helpers.sh             shared test setup and assertions
  test_*.sh              unit tests (no root, fake system commands)
  test_cli.sh            runs the real confman.sh against temp files
  integration_ubuntu.sh  real end-to-end test on Ubuntu (sudo)
demo/
  demo.sh                guided 13-step presentation
  break_things.sh        creates drift on purpose
  cleanup.sh             undoes the demo config
logs/                    confman.log, cron.log and drift_* reports
```

The main script only handles options and the order of work. Each kind of resource lives in its own module, and every module has the same shape:

```
ensure_<thing> INDEX   →  make one item match the config   (used by apply)
check_<thing>  INDEX   →  record whether it matches         (used by check)
apply_<section>        →  loop over all items, calling ensure_*
check_<section>        →  loop over all items, calling check_*
```

`ensure_*` and `check_*` share the same "read current state" and "compare" functions, so **apply and check can never disagree** about what is wrong.

---

## 3. What happens when you run it

```
./confman.sh apply configs/config.yaml
        │
        ▼
 main ─ set traps (EXIT → log "finished" + time, INT/TERM → clean message)
        │
        ▼
 parse_args ── command, file, --dry-run / --only / --format / --output /
        │      --quiet / --every / --fix / --verbose (all checked here)
        ▼
 init_log ──── open logs/confman.log
        │
        ▼
 cmd_apply
   ├─ require_config   file given, exists, readable?          else exit 2
   ├─ load_config      parse_config + validate_config          else exit 2
   ├─ require_root     (skipped for --dry-run)                 else exit 3
   ├─ acquire_lock     flock on /run/lock/confman.lock         else exit 4
   ├─ apply_users      ─┐
   ├─ apply_packages    │  in this order: packages before files,
   ├─ apply_env         │  because config files often belong to a
   ├─ apply_files       │  package; services last, so they start with
   ├─ apply_services   ─┘  their package installed and config written
   ├─ Summary          "N already correct, N changed, N failed (Ns)"
   └─ syslog           one line in the system log if anything changed/failed
                       exit 4 if anything failed, else 0
```

`check` follows the same path, but calls the `check_*` functions. Then `drift_report` prints the table, saves the report (`logs/drift_<time>.txt|json|html`), writes a syslog line, and exits 1 if anything drifted.

### Inside one ensure function (example: a user)

```
ensure_user 0
  1. _user_read_config 0    → W_NAME=alice  W_SHELL=/bin/bash  W_GROUPS=(developers)
     state: absent?         → _ensure_user_absent (see below) and stop
  2. _user_read_state alice → getent passwd alice / id -nG alice
                              U_EXISTS  U_UID  U_SHELL  U_HOME  U_GROUPS
  3. _user_compare          → D_SHELL  D_HOME  D_MISSING_GROUPS
  4. nothing different?     → [OK] "user alice is already correct"   (no command run)
  5. user missing?          → run_cmd useradd -m -s /bin/bash -G developers alice
     user exists, differs?  → run_cmd usermod -s … / usermod -d … -m / usermod -aG …
  6. report                 → [CHANGED] …   or   [ERROR] … (counted as failed)
```

Every command that changes the system goes through **`run_cmd`**:
- In a dry run it does nothing, and the message says "would be …".
- Otherwise it runs the command and saves the command's output to the log.
- If the command fails, it shows the error and returns failure, and the caller counts the item as failed. confman then carries on with the remaining items instead of stopping.

---

## 4. The config parser (`lib/parser.sh`)

YAML is a big language. Bash has no YAML library, and the project must be pure Bash, so confman reads a **small, strict subset** of it:

```yaml
# comment
section:                 ← no indent, ends with ':'
  - key: value           ← '- ' starts a new item
    key: "value"         ← more fields, lined up under the first key
```

**How it reads the file:** `parse_config` reads it line by line with `while IFS= read -r line`, and matches each line against regular expressions with Bash's `[[ $line =~ regex ]]`:

| Pattern | Meaning |
|---|---|
| `^name:$` | a section header |
| `^( +)- key:(.*)$` | a new list item |
| `^( +)key:(.*)$` | another field of the current item; its indent must equal the item's indent + 2 |
| blank / `# …` | ignored |
| anything else | a syntax error, with its line number |

Values may be "double-quoted", 'single-quoted' or bare. A ` # comment` after a bare value is removed. Windows line endings (`\r`) are stripped.

**Where the data goes:** Bash has no nested data structures, so the parser flattens everything into **associative arrays** with keys of the form `section.index.field`:

```
CFG["users.0.name"]="alice"      CFG_LINE["users.0.name"]=8   ← line, for messages
CFG["users.0.shell"]="/bin/bash" CFG_COUNT["users"]=2
```

Modules never touch these arrays directly. They use four accessor functions:
- `cfg_count users`
- `cfg_get users 0 shell [default]`
- `cfg_has users 0 shell`
- `cfg_state users 0`, which returns `present` or `absent`

**The schema** is two tables at the top of the file:
- `CFG_FIELDS` lists each section's allowed fields. The first field identifies the item.
- `CFG_PRESENT_ONLY` lists the fields that make no sense together with `state: absent`.

**Validation in two passes:**
1. Syntax (in `parse_config`): tabs, indentation, unknown sections or fields, a field given twice, an unclosed quote.
2. Meaning (in `validate_config`):
   - the required first field is present, and nothing is listed twice
   - `state` is `present` or `absent`, and an absent item gives only its name
   - user, variable, package and service names are valid
   - paths (including `watch` paths) are absolute
   - modes are octal numbers, and owners look like `user` or `user:group`
   - a file entry doesn't set both `content` and `line`
   - `running` and `enabled` are `yes` or `no`
   - env values contain no `"`

All problems are collected in `CFG_ERRORS`, sorted by line number and shown together, so you can fix them all in one go. Validation runs **before** anything is changed. A broken config therefore never half-applies.

---

## 5. How each resource is handled

| Resource | How the current state is read | How it is changed | With `state: absent` |
|---|---|---|---|
| **User** | `getent passwd NAME` gives the UID, home and shell (fields 3, 6, 7); `id -nG NAME` gives the groups | `useradd -m -s -d -G`; `usermod -s`, `usermod -d -m`, `usermod -aG`; `groupadd` for missing groups | `userdel NAME` (home kept). Refused for root, UID < 1000, and `$SUDO_USER` |
| **Package** | apt: `dpkg-query -W -f='${Status}'` (expects "ok installed"); dnf/yum: `rpm -q` | `apt-get update` (once per run), then `apt-get install -y` with `DEBIAN_FRONTEND=noninteractive`; or `dnf install -y` | `apt-get remove -y` / `dnf remove -y` |
| **Env var** | read `/etc/environment` and find the `KEY=` lines, removing any quotes | rewrite the file with one `KEY="value"` line: temp file, then `mv` | every `KEY=` line deleted (temp file, then `mv`) |
| **File content** | `cmp` the desired text against the file; `diff -u` for the report | write a temp file in the same folder, then `mv` it over the old one | backed up, then `rm`. Directories are refused |
| **File line** | `grep -qxF` (exact whole-line match) | append the line, adding a new line first if the file doesn't end with one | (same as above) |
| **File mode/owner** | `stat -c '%a'` / `stat -c '%U[:%G]'` | `chmod`, `chown` | (same as above) |
| **Service** | `systemctl cat` (does the unit exist?), `systemctl is-active`, `systemctl is-enabled` | `systemctl enable/disable`, `start/stop`, and `restart` when a `watch`ed file changed in this run | use `running: no` / `enabled: no` |

### How `watch` works (services)

During an apply, every file that `ensure_file` actually changes is recorded with `record_changed_path` (in the `CHANGED_PATHS` array in `common.sh`). Services run last. For each service:
- If it is already running and one of its `watch` paths is in `CHANGED_PATHS`, confman runs `systemctl restart`, so the program loads its new config.
- If the service was just started in this run, it isn't also restarted.
- If no watched file changed, nothing happens.

This is the same idea as Ansible "handlers" or Puppet "notify".

Design decisions worth knowing:
- **Groups are additive.** confman adds a user to missing groups but never takes them out of others.
- **Only what you list is removed.** Packages, users and files that aren't in the config are left alone; only items marked `state: absent` are removed.
- **`content` vs `line`.** With `content` confman owns the whole file. With `line` it only guarantees that one line is present, which is useful for big system files you don't want to take over.
- **Environment variables** go in `/etc/environment`. The `pam_env` module reads that file when a user logs in, so new logins see them, but already-open shells don't.

---

## 6. Drift detection and reports (`lib/drift.sh`)

Each `check_*` function adds one record per resource:

```
drift_ok    "user:bob"       "present, shell /bin/sh"
drift_found "user:alice"     "present, shell /bin/bash" "present, shell /bin/sh"
drift_found "file:/etc/motd" "content sha256:9b1c…" "content sha256:4e7a…" "<diff -u output>"
```

The records are held in five parallel arrays: resource, expected, actual, status and detail. The detail is a unified diff (`diff -u`, first 30 lines) when a file's text changed, so you see *which lines* changed, not just that the hash differs.

`drift_report` then prints, and optionally saves, the report in one of three formats:

| Format | Made by | For |
|---|---|---|
| **text** (default) | `_drift_render_text` | people at a terminal: column widths fitted to the data (shortened with `...` past 38 characters), coloured OK/DRIFT, a details section with the diffs, totals, and a fix hint |
| **JSON** | `_drift_render_json` | programs, scripts and dashboards: `{"summary": {...}, "resources": [...]}`. Strings are escaped by `json_escape` (`\` `"` new lines tabs) |
| **HTML** | `_drift_render_html` | the demo or an email: one self-contained page with summary cards, a coloured table and the diffs in `<pre>` blocks. Text is escaped by `html_escape` |
| short (`--quiet`) | `_drift_render_short` | cron: one summary line, plus one line per drifted item |

`--output -` prints *only* the chosen format to stdout. It turns on quiet mode, so no other text gets mixed in, and the output can be piped into `jq` or `python3`.

The exit code (0 = clean, 1 = drift) lets other scripts act on the result.

### Scheduling (`schedule` / `unschedule`)

`schedule` writes a file in `/etc/cron.d/` named after the config. For example, for `configs/config.yaml` it writes `/etc/cron.d/confman-config`:

```
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/15 * * * * root bash /home/me/confman/confman.sh check /home/me/confman/configs/config.yaml --quiet >> /home/me/confman/logs/cron.log 2>&1
```

How it works:
- `--every N` becomes `*/N` minutes, or `0 */H` hours.
- `--fix` writes `apply` instead of `check`, which makes the job **self-healing**.
- Paths are quoted with `printf %q`, so folders with spaces work.
- cron ignores `cron.d` files with dots in their names, so the name is cleaned to `[A-Za-z0-9_-]`.

Every scheduled run also writes one line to the **system log** through `logger -t confman`. Read them with `journalctl -t confman` or `grep confman /var/log/syslog`.

---

## 7. Safety features

| Feature | How it works |
|---|---|
| Validate first | `apply`, `check` and `schedule` load and validate the whole config before touching anything |
| Dry run | `run_cmd` skips the command when `DRY_RUN=1`; messages become "would be …"; no root needed |
| Root check | `id -u` must be 0 for `apply`, `check` and `schedule` |
| Safe removal | `state: absent` never removes root, system accounts (UID < 1000) or the user running sudo; never deletes directories; keeps home folders; backs up files before deleting them |
| Backups | `backup_file` copies a file to `/var/backups/confman/<path>.<time>` before any edit or delete. The first copy is also kept as `.orig`. Files confman creates get a `.created` marker, so an undo knows to delete them |
| Atomic writes | the new content is written to a temp file **in the same folder**, then renamed with `mv`. A rename within one file system is atomic, so other programs see either the old file or the new one, never half of it |
| Keeping mode and owner | the temp file is made with `cp -p` from the original first, then overwritten |
| One run at a time | `flock -n` on `/run/lock/confman.lock`, using file descriptor 9. The kernel releases the lock when the process exits, even if it crashes |
| Strict mode | `set -euo pipefail`: stop on unexpected errors and unset variables, and catch failures inside pipelines |
| Traps | `trap on_exit EXIT` logs the final exit code and run time; `trap on_interrupt INT TERM` handles Ctrl+C cleanly |
| Logging | every message and every command's output goes to `logs/confman.log` with a timestamp; results also go to syslog |
| Exit codes | 0 OK · 1 drift · 2 config error · 3 not root · 4 failures or locked |

---

## 8. Operating-system concepts used

| OS concept | Where in confman |
|---|---|
| User and group accounts: `/etc/passwd`, `/etc/group`; UID 0 = root, UIDs below 1000 = system accounts | users.sh, `require_root`, the removal safety rules |
| File permissions: octal modes, owner/group | files.sh (`stat`, `chmod`, `chown`) |
| Privilege and least privilege | apply/check need root; validate and dry-run don't |
| Package management: dpkg database, apt repositories | packages.sh |
| System-wide environment, PAM (`pam_env`) | env.sh, `/etc/environment` |
| **Init system and services: systemd units, boot-time enabling** | services.sh (`systemctl`) |
| **Job scheduling: cron, `/etc/cron.d`** | `schedule` / `unschedule` |
| **System logging: syslog / journald** | `syslog_msg` → `logger -t confman` |
| Processes and exit status | every function returns 0/1; the script's exit codes |
| Signals (SIGINT, SIGTERM) | `trap on_interrupt INT TERM` |
| File descriptors and redirection | `exec 9> lockfile`, `2>&1`, `>> log` |
| File locking (advisory) | `flock -n 9` |
| Atomic operations | temp file + `rename()` through `mv` |
| Subshells and command substitution | `$(…)`; `run_cmd` captures a command's output |
| Standard streams | messages to stdout, errors and warnings to stderr; `--output -` keeps stdout for data only |

## 9. Shell programming techniques used

- **Functions** with `local` variables, return codes and global result variables (e.g. `PARSED_VALUE`, used so that errors recorded inside a function aren't lost in a `$(…)` subshell)
- **Conditionals**: `if`, `[[ … ]]`, `case`, `&&` / `||`
- **Loops**: `for ((i=0; i<n; i++))`, `for x in …`, `while read`
- **Arrays and associative arrays** (`declare -A`), including parallel arrays for the drift records
- **Regular expressions** with `=~` and `BASH_REMATCH`
- **Parameter expansion**: `${var%%pattern}`, `${var//a/b}`, `${var:-default}`
- **Here-documents** (help text, HTML page), **process substitution** `< <(…)`, **here-strings** `<<<`
- `printf %q` for safe quoting in generated cron lines; `printf %*s` for table columns
- `awk`, `sed`, `grep`, `cut`, `sort`, `cmp`, `diff` and `sha256sum` used as small tools
- Modules loaded with **`source`**

> **A Bash 5.2 detail found while building this:** in `${var//pattern/replacement}`, an unquoted `&` in the replacement now means "the matched text". So `${s//</&lt;}` gives `<lt;` instead of `&lt;`. That is why `html_escape` uses `sed`.

---

## 10. How it is tested

| Test | What it covers | Needs |
|---|---|---|
| `tests/test_parser.sh` (53) | values, quotes, comments, every syntax and validation error, `state`, services | nothing |
| `tests/test_users.sh` (52) | create, idempotency, drift, fix, dry run, groups, home, failures, removal and its safety rules | nothing |
| `tests/test_env.sh` (28) | set, change, duplicates, quote styles, missing file, dry run, removal | nothing |
| `tests/test_packages.sh` (24) | detection, install, apt-get update once, failure, dry run, removal | nothing |
| `tests/test_files.sh` (37 + 4 on Linux) | content, line, folders, mode, owner, backups, `.orig`/`.created`, dry run, deletion, diffs, changed-path tracking | nothing |
| `tests/test_services.sh` (25) | start/stop/enable/disable, idempotency, drift, `watch` restarts, unknown units, no systemd, dry run | nothing |
| `tests/test_drift.sh` (30) | counting, table, shortening, details, diffs, JSON (checked with a real JSON parser), HTML escaping, quiet mode | nothing |
| `tests/test_cli.sh` (39) | the real `confman.sh`: commands, option errors, exit codes, apply/check cycle, reports, `--output -`, quiet, absent, schedule/unschedule | nothing |
| `tests/integration_ubuntu.sh` (~60) | everything above for real on Ubuntu, then cleanup | sudo, internet |

`bash tests/run_all.sh` runs the eight unit test files and prints the totals: **288 passing** here, and a few more on Linux, where the file-mode tests also run.

**How the unit tests run without root.** In Bash a **function takes priority over a program with the same name**. The tests define functions called `useradd`, `userdel`, `getent`, `id`, `apt-get`, `dpkg-query`, `systemctl` and `chown`. These act on fake files in a temp folder, so the real code runs unchanged but never touches the real system. Environment and file tests point `ENV_FILE` and their paths at temp files.

`test_cli.sh` runs the real script as a separate process instead. A fake `id` program earlier in `PATH` says the user is root, and `ENV_FILE`, `BACKUP_DIR` and `CRON_DIR` point into a temp folder.

---

## 11. Extending it

To add a new section, for example `cronjobs`:
1. In `parser.sh`:
   - add `[cronjobs]="name schedule command state"` to `CFG_FIELDS`
   - add `[cronjobs]="schedule command"` to `CFG_PRESENT_ONLY`
   - add a `_validate_cronjob` function and a `case` line for it
2. Create `lib/cronjobs.sh` with:
   - `ensure_cronjob` / `check_cronjob`, which write or compare `/etc/cron.d/<name>`
   - `apply_cronjobs` / `check_cronjobs`
3. In `confman.sh`:
   - `source` the new file
   - add `cronjobs` to `APPLY_ORDER` and to both `case` blocks
4. Add `tests/test_cronjobs.sh`, and list it in `tests/run_all.sh`.

## 12. Limitations

- Supports only a subset of YAML: no nested maps, multi-line strings (use `\n` instead), anchors or flow style (`[a, b]`).
- Groups can't be managed on their own; they are created only when a user needs them.
- Users are created without passwords.
- Packages are installed one at a time, which is clear but slower than a single `apt-get install a b c`. No version pinning.
- `/etc/environment` values apply only to new login sessions.
- Services need systemd. Without it they are reported as failed, and the other sections still work.
