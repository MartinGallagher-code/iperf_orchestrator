# iperf-orchestrator

[![PyPI version](https://img.shields.io/pypi/v/iperf-orchestrator.svg)](https://pypi.org/project/iperf-orchestrator/)
[![Python versions](https://img.shields.io/pypi/pyversions/iperf-orchestrator.svg)](https://pypi.org/project/iperf-orchestrator/)
[![CI](https://github.com/MartinGallagher-code/iperf_orchestrator/actions/workflows/ci.yml/badge.svg)](https://github.com/MartinGallagher-code/iperf_orchestrator/actions/workflows/ci.yml)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue.svg)](https://www.gnu.org/licenses/gpl-3.0.html)
[![REUSE status](https://api.reuse.software/badge/github.com/MartinGallagher-code/iperf_orchestrator)](https://api.reuse.software/info/github.com/MartinGallagher-code/iperf_orchestrator)
[![Documentation Status](https://readthedocs.org/projects/iperf-orchestrator/badge/?version=latest)](https://iperf-orchestrator.readthedocs.io/en/latest/)

A bash orchestrator for running full-mesh iperf2 throughput tests across a list of servers, collecting per-host CPU samples during the run, and producing a CSV, pivot table, and heatmap + bar chart visualization of the results.

Built primarily for **network fabric stress testing**: load every link in both directions simultaneously and find out what breaks or degrades. Also useful for one-off "is the network healthy" surveys of a fleet.

<!-- docs:end -->

📖 **Full documentation:** [iperf-orchestrator.readthedocs.io](https://iperf-orchestrator.readthedocs.io/en/latest/) — the same content as this README, split into pages and searchable.

---

<!-- docs:installation -->
## Installation

### With pip (recommended)

```bash
pip install iperf-orchestrator
```

This puts an `iperf-orchestrator` command on your PATH and installs the Python
libraries the heatmap step needs (`numpy`, `matplotlib`). Requires
`bash` and Python 3.6+ on the orchestrator host. Everywhere below, wherever you
see `./iperf_orchestrator.sh`, you can use the `iperf-orchestrator` command
instead — e.g. `iperf-orchestrator --servers servers.txt all`. `python -m
iperf_orchestrator` also works.

When run as the installed command, results are written to `./results/` in your
current working directory (and a `./servers.txt` there is picked up
automatically if you don't pass `--servers`). Both are only the defaults, in
place of the script's own directory: a plan's `output=` and its host lines
still win over them, as do `--output` / `RESULTS_BASE` and `--servers` /
`IPERF_SERVERS`. Up to 2.13.2 the installed command set `RESULTS_BASE` and
`IPERF_SERVERS` itself, so a plan's `output=` never took effect, and a plan
named with `--plan` or `IPERF_PLAN` in a directory that also held a
`servers.txt` was run on the hosts in `servers.txt`.

### From a source checkout

The orchestrator itself is a single self-contained bash script; you can run it
directly without installing anything:

```bash
./iperf_orchestrator/iperf_orchestrator.sh --servers servers.txt all
```

The analysis steps need Python 3.6+. Only `make-heatmap` needs third-party
packages (`numpy` and `matplotlib`); `make-pivot`, `parse-cpu`,
`collect-results` and `results-summary` are stdlib-only. Run `doctor` to check.

<!-- docs:end -->
---

<!-- docs:quick-start -->
## Quick Start

```bash
# 1. List your servers, one IP or hostname per line ('#' for comments)
cat > servers.txt <<EOF
10.0.0.10
10.0.0.11
10.0.0.12
10.0.0.13
EOF

# 2. Make sure key-based SSH to every host is already set up, e.g.
#    for h in $(grep -v '^#' servers.txt); do ssh-copy-id "$h"; done

# 3. Write the plan file once: hosts + every setting in one artifact.
#    Every later command reads it, so no flag needs repeating.
./iperf-orchestrator.sh gen --servers servers.txt

# 4. Run everything end-to-end (start + summarize + stop + clean)
./iperf-orchestrator.sh run
```

Or drive it step by step with the six core commands (mirroring
[`matrix_orchestrator`](https://github.com/MartinGallagher-code/matrix_orchestrator)'s
workflow):

| Command | What it does |
|---|---|
| `gen` | Build `iperf_plan.conf` from your server list — hosts + settings in one file. |
| `start` | Start the iperf2 daemons everywhere and run the tests. |
| `status` | One line per host: probes, daemons, and live test progress. |
| `summarize` | Collect results; render CSV, pivot, heatmap; print the summary and what to do next. |
| `stop` | Stop the daemons (test logs stay on the hosts). |
| `clean --yes` | Stop, then delete the remote work dir everywhere — verified gone. It asks first: without `--yes` it prompts on a terminal and refuses anywhere else. It deletes only the files this tool writes there and then the empty directory, and refuses a `--remote-dir` that cannot be the tool's own (empty, `/`, `~`, a home directory, a directory holding anything else); see **Shared-FS safety**. |

**Ctrl-C stops the run on the hosts too** (since 2.8.3). Ctrl-C, or a SIGTERM, during `start`, `run-tests`, `all` or `run` does four things:

1. It ends the orchestrator's own ssh jobs.
2. On every host, it stops what is still running for this run: the run script (or rolling loop), the iperf clients it started, and its CPU sampler.
3. It stops the daemons.
4. It exits with status 130.

This holds from the first step of each: in `start`, also while it is still starting the daemons. Once the stop has begun, a second Ctrl-C or SIGTERM does not cut it short: it prints a line saying the stop is still going on, and the stop finishes. It ends once every host has answered, or ssh has given up on it (after `ConnectTimeout`, 10 seconds in the default `SSH_OPTS`). `kill -9` still ends it at once, and leaves running whatever it had not stopped yet.

A real ssh does not end a remote command when its client dies. Before 2.8.3, those scripts ran on to the end of the round (in rolling mode, to the end of `--total-time`) and then wrote `DONE`. Each host's part is found through the session id it records as it starts: `iperf_run_<host>_<run-id>.sid` in `REMOTE_DIR`, removed again when it finishes. It is stopped only if that session still belongs to this run. `status` then shows the host as `INTERRUPTED`.

Not sure what to ask for? `./iperf-orchestrator.sh hints` turns a goal into
the command that gets you there. The classic one-liner still works too:
`./iperf-orchestrator.sh --servers servers.txt all`.

Each invocation that produces results creates a fresh timestamped run directory under `./results/<run-id>/`, and a `./results/latest` symlink is updated to point at it. Analysis subcommands default to following `latest`; pass `--run-id <id>` to address an older run. One exception: `run-tests` without `--run-id`, when `latest` names a run that `create-scripts` staged and whose round has not begun, runs that run (it logs `Run ID: <id> (staged by create-scripts)`) and writes and copies its scripts again with its own settings, so `create-scripts`, `distribute-scripts`, `run-tests` make one run. A run staged and never run is picked up by the next `run-tests`, under its old timestamp.

Results in `./results/<run-id>/`:
- `iperf_results.csv` — every test, both directions, fully parsed
- `cpu_summary.csv` — per-host CPU peaks during the run
- `iperf_pivot.txt` — text pivot table of throughput
- `iperf_heatmap.png` — heatmap + sorted bar chart with CPU annotations
- `iperf_overlay.tsv` — datacenter layout overlay samples (`export-overlay`, or `--overlay`)

<!-- docs:end -->
---

<!-- docs:requirements -->
## Requirements

### On the orchestrator host (where you run the script)
- bash 4.2+
- ssh, scp
- Python 3.6+ (stdlib only), plus `numpy` and `matplotlib` for the heatmap step
- tar, gzip

### On every server in the mesh
- **iperf2** (binary name `iperf`, *not* `iperf3`)
- **sysstat** providing `mpstat` (recommended) — falls back to `/proc/stat` sampling if missing
- **coreutils `timeout`** (recommended) — enforces the per-test time limit; without it a wedged client can stall its round
- **iproute2 `ip`** — only with `--bind` / `--server-bind`, which resolve their pattern against `ip -o -4 addr show`
- ssh access from the orchestrator

The script's `check-iperf` subcommand verifies both iperf2 and mpstat before you start. It prints one line per host: `INSTALLED` (its `iperf` is iperf2), `WRONG_VERSION` (an `iperf` that is not iperf2, usually iperf3 under iperf's name), `MISSING` (the host has no `iperf` command), or `UNREACHABLE` (ssh could not log in: refused, no route, timed out), then `mpstat=yes`, `no`, or `?` for a host not reached. The "iperf2 + mpstat" table of `status` says the same. Up to 2.13.2 a host without iperf showed as `WRONG_VERSION` (the shell's "command not found" was read as an answer) and a host ssh could not reach as `MISSING`.

### Why iperf2 and not iperf3
iperf3's server is single-threaded and accepts only one client at a time. A full mesh of N hosts would need N iperf3 servers per host on different ports just to function, plus a port-assignment scheme, plus N times the firewall holes. iperf2's multi-threaded server handles concurrent clients on a single port — one daemon per host on port 5001 and you're done.

<!-- docs:end -->
---

<!-- docs:subcommands -->
## Subcommands

Key-based SSH to every host must already be configured (the orchestrator
connects non-interactively with `BatchMode=yes`).

```
PLAN WORKFLOW (each verb reads the plan file, so flags never repeat):
  gen [MODE] [--grid]    Write iperf_plan.conf: host list + settings in one file;
                         --grid writes the hosts as a src\dst pair grid
  start [MODE] [--keep-going]
                         start-servers + run-tests in one verb
  status [--watch N]     Probes, daemons, and a live progress line per host;
                         --watch redraws every N seconds until ctrl-c
  summarize              process + pivot + results-summary (with what-next hints)
  stop                   stop-servers, plus the next steps spelled out
  clean [--yes]          stop + remove $REMOTE_DIR everywhere, then verify
                         (asks first; --yes skips the question)
  run [MODE] [--for N] [--keep-going]
                         all + results-summary; --for pins total-time (rolling)
                         or per-test duration (other modes)
  hints                  What you want to know -> the command that gets you there

SETUP:
  check-iperf            Verify iperf2 + mpstat presence on every host
  check-servers          Check which hosts run the iperf daemon start-servers started

EXECUTION:
  start-servers          Start iperf2 -s on every host (--port, default 5001) and
                         wait until it listens
  run-tests [MODE] [--keep-going]
                         Run the tests. Auto-runs create-scripts and
                         distribute-scripts for non-rolling modes, and stops if
                         distribution failed on a host unless --keep-going. MODE is
                         parallel | sequential-host | sequential-pair | rolling.
                         Without --run-id, runs the run create-scripts staged
                         if its round has not begun; else starts a new run.
  collect-results        Pull logs back as a tar archive per host
  stop-servers           Stop the iperf daemons start-servers started, no others
  cleanup --yes          Remove $REMOTE_DIR on every host (its own files only)

ANALYSIS:
  parse-csv              Parse iperf2 CSV logs into iperf_results.csv (2 rows per test)
  parse-cpu              Parse mpstat samples into cpu_summary.csv
  make-pivot             Text pivot table at iperf_pivot.txt
  make-heatmap           Heatmap + bar chart at iperf_heatmap.png
  process                = collect-results + parse-csv + parse-cpu + make-pivot + make-heatmap
  results-summary        P50/P95/min/mean/max throughput + 5 slowest pairs
  export-overlay         Render the run as datacenter layout viewer overlays:
                         throughput, relative-to-median, pair asymmetry,
                         per-host success rate and CPU

INTERNAL (run-tests calls these for you; available standalone if needed):
  create-scripts         Generate per-host client run scripts locally
  distribute-scripts     Push each host's script out

CONVENIENCE:
  all [MODE] [--keep-going]  Run the full sequence end-to-end
                             (start + run-tests + process + stop)
  status                     Probe hosts live + list available runs
  doctor                     Check local prerequisites
  help                       Common commands and flags (also -h, --help)
  help-advanced              Every command, every flag, every env var
                             (also --help-advanced)
  version                    Print the version and licence (also --version)
```

`-h`, `--help`, `--help-advanced` and `--version` work anywhere on the line
before a `--`, after a command too: `stop --help` prints the help and stops
nothing, and `start-servers --version` prints the version and contacts no host.
(2.13.2 and earlier handed the word to the command instead: `stop --help`
stopped every daemon, and `run --help` was refused as an unknown argument.)
After a `--` they are the command's own arguments.

A command takes only the arguments shown above, and refuses anything else
before it contacts a host or writes a file, with exit status 1: a host name,
a stray word, or a global flag misspelt after the command.
`stop-servers node03` stops with `stop-servers: unknown argument: node03
(stop-servers takes no arguments)`, and `check-iperf --typo` names the
command as well as the flag. `run-tests` takes one mode at most, so
`run-tests parallel rolling` and `run-tests parallel --for 60` (`--for`
belongs to `run`) are refused too. `help`, `help-advanced` and `version` run
whatever follows them. (2.13.2 and earlier dropped such words unseen and did
the whole job: `stop-servers node03` stopped the daemon on every host.)

The orchestrator is **stateless**: nothing persists between invocations except the contents of the results directory. `status` derives state by probing hosts directly. Server lists are passed via `--servers`/`IPERF_SERVERS`/`./servers.txt` — or carried by the plan file. Each pipeline run creates a fresh `<results>/<run-id>/` directory; `<results>/latest` is updated to point at the most recent one.

### The plan file

`gen` writes a single plan file (default `./iperf_plan.conf`; `--plan FILE`
or `$IPERF_PLAN` override) that every other command reads, so a run is
reproducible from one artifact and no flag needs repeating:

```text
# iperf-orchestrator plan v1 -- one file drives every command
# mode=parallel
# port=5001 duration=10 streams=1 host_flows=1 total_time=300
# bandwidth= length= window= mss= no_nagle=0
# bind= server_bind=
# ssh_user=root remote_dir=/tmp/iperf_orchestrator
10.0.0.10
10.0.0.11
10.0.0.12
```

Hosts are plain lines (the plan doubles as the server list); settings are
the `#` lines made only of `key=value` words (a `key=` with nothing after it
counts, and sets nothing). Any other `#` line is a comment, so a note such as
`# node02 moved to port=5003 last week` sets nothing; since a known key in it
looks like a setting, the tool warns that it is not read. A key the tool does
not know (a misspelling such as `duraton=60`, or a per-run choice with no
plan key) is reported with its line, and a key given twice is reported with
both lines, the later value being the one used, so a line added at the end
of the plan changes it. Up to 2.13.2 every `key=value` word of every `#`
line was read, unknown keys were passed over in silence and the first of
two values was used. Edit either by hand and just re-run. Precedence
is `CLI flag > env var > plan file > built-in default`, so a one-off
`--duration 60` still wins without touching the plan, and re-running `gen`
preserves any setting you don't override. An environment variable that is set
but empty counts as unset, so the plan's value applies (`IPERF_DURATION=$DUR`
with `$DUR` unset runs the plan's duration, and an empty `SSH_USER` or
`REMOTE_DIR` keeps the plan's user and directory); up to 2.13.2 it dropped the
plan's value for the built-in default. The iperf values and the binds
(`IPERF_BANDWIDTH`, `IPERF_LENGTH`, `IPERF_WINDOW`, `IPERF_MSS`, `IPERF_BIND`,
`IPERF_SERVER_BIND`) are the exception: there an empty variable clears the
plan's value for that command.

Re-running `gen` on a plan that holds its own hosts (no `--servers`) changes
only its settings lines: the new ones go where the first one was, and every
other line stays as it was, in its order: your comments, hosts you commented
out (`# node06  (PSU fault)`), the hosts, and a grid's blanked cells; `--grid`
turns a plain plan's host lines into a grid in place. With `--servers` the
plan is written afresh from that list, and `gen` warns, naming each line of
the old plan it did not carry over (its comments, and how many host lines
the new list replaced). Either way a key `gen` does not know is not carried
over, and it says so. Up to 2.13.2 `gen` wrote every plan afresh and dropped
all of these without a word.

Four more keys are read if you add them by hand: `ssh_jobs=`, `start_delay=`,
`output=` (the results directory; it beats the installed command's
`./results` default too) and `allow_shared_remote_dir=` (`1` is
`--allow-shared-remote-dir`, see **Shared-FS safety**; up to 2.13.2 it had no
plan key). `gen` writes them, on a line of their own, when the
plan it read, a flag or a variable set them, so re-running it keeps them; it
leaves them out when they are only the built-in defaults (up to 2.13.2 it
never wrote them, so re-running it lost them). Values cannot contain
whitespace.

A `mode=` (or `IPERF_MODE`) that is not one of the four modes is refused by
`gen`, `start`, `run`, `all` and `run-tests` before they contact a host:
`start: unknown mode 'paralel' from IPERF_MODE / mode= in the plan
./iperf_plan.conf (expected parallel, sequential-host, sequential-pair or
rolling)`. A mode given on the command line wins over the plan's, so
`gen parallel` writes a plan with it repaired. (2.13.2 and earlier did not
check it when the plan was read: `gen` copied it into the plan it wrote, `run`
and `all` refused it as `cmd_all: unknown argument`, and `start` started every
daemon before it stopped at the tests.)

**When a plan is loaded.** Every command loads `./iperf_plan.conf` from the
current directory whenever that file exists, unless `--plan FILE` or
`$IPERF_PLAN` names another plan. Its settings then apply like flags you
typed, `remote_dir=` and `ssh_user=` included. Since 2.12.0 a plan picked up
this way is announced on stderr, by every command but `help` and `version`:
`Using plan ./iperf_plan.conf from the current directory (--plan FILE or
IPERF_PLAN picks another)`. `--quiet` hides that line, and a plan you name is
not announced. Still, run commands in a directory whose plan you know:
`clean --yes` in a directory that holds someone else's plan deletes that
plan's `remote_dir=`, on that plan's hosts, as that plan's user (only if it
holds nothing but this tool's files: see **Shared-FS safety**). So `clean`,
`cleanup`, `all` and `run` say, before deleting, which of `remote_dir=`,
`ssh_user=`, `allow_shared_remote_dir=` and the host list came from the plan,
and which plan:
`... (remote_dir=, ssh_user= and the host list from the plan
./iperf_plan.conf)`. A setting you gave as a flag (`--remote-dir`,
`--ssh-user`, `--servers`) is not attributed to the plan, even when it gives
the plan's own value (up to 2.13.2 such a flag was put down to the plan). `status` prints the plan it loaded. `--test-timeout`, `--single-server`, `--python`,
`--run-id` and the `--overlay-*` flags are per-run choices, not plan
settings: pass them (or their environment variables) each time.

**Partial mesh.** `gen --grid` writes the hosts as an mx-style pair grid
instead of a plain list — rows send, columns receive, and a non-empty cell
tests that directed pair:

```text
src\dst,10.0.0.10,10.0.0.11,10.0.0.12
10.0.0.10,,x,x
10.0.0.11,x,,x
10.0.0.12,,x,
```

Blank a cell to skip a direction (here `10.0.0.12` never sends to
`10.0.0.10`); blank both cells to drop the pair entirely. Every mode —
parallel, sequential, and rolling — honors the grid, `status` shows each
host's own expected test count, `hints` sizes its estimates from the
enabled edges, and re-running `gen` on a grid plan keeps your blanked
cells. A plain host list simply means full mesh, and plain `servers.txt`
files keep working everywhere.

### Configuration

Every setting can be supplied either as an environment variable or as a CLI flag. The CLI flag wins when both are set. Flags accept both `--flag value` and `--flag=value` forms, and may appear before the subcommand:

```bash
./iperf-orchestrator.sh --duration 60 --ssh-jobs 32 all
./iperf-orchestrator.sh -d 60 -j 32 all parallel
IPERF_DURATION=60 ./iperf-orchestrator.sh all          # env var still works
```

| Env var | Flag | Default | Purpose |
|---|---|---|---|
| `IPERF_PLAN` | `--plan` | `./iperf_plan.conf` when it exists | plan file written by `gen` |
| `IPERF_MODE` | *(plan `mode=` key)* | `parallel` | default run mode when none is passed; `gen`, `start`, `run`, `all` and `run-tests` refuse one that is not `parallel`, `sequential-host`, `sequential-pair` or `rolling` before contacting any host (exit 1). A mode on the command line wins, so `gen parallel` repairs a plan with a bad `mode=` |
| `IPERF_SERVERS` | `--servers`, `-s` | plan hosts, else `<script-dir>/servers.txt` (`./servers.txt` for the installed command) | server list path |
| `RESULTS_BASE` | `--output`, `-o` | plan `output=`, else `<script-dir>/results` (`./results` for the installed command) | base directory for run subdirs |
| `IPERF_RUN_ID` | `--run-id` | auto-timestamp on write; `latest` symlink on read | which run subdir to address: letters, digits, `.`, `_` and `-` (see **Values that are refused**) |
| `IPERF_PORT` | `--port` | `5001` | iperf2 listening port |
| `IPERF_DURATION` | `--duration`, `-d` | `10` | seconds per test |
| `IPERF_TEST_TIMEOUT` | `--test-timeout` | `duration + 30` | hard cap per iperf -c, enforced with coreutils `timeout` on the remote host; `0` disables; otherwise it must be longer than the duration (see **Run modes**) |
| `IPERF_SINGLE_SERVER` | `--single-server` | *(unset)* | sequential-host mode only: one all→one round against this host instead of the host-at-a-time sweep; `run`, `all` and `start` refuse it with another mode, or for a host not in the list, before any host is contacted |
| `IPERF_STREAMS` | `--streams`, `-P` | `1` | parallel TCP streams within each test (iperf2 `-P`) |
| `IPERF_SSH_JOBS` | `--ssh-jobs`, `-j` | 4×cores, capped at 32 | max concurrent SSH/SCP fan-out (capped concurrency) for every step that reaches the hosts; the round (`run-tests`) opens its sessions this many at a time |
| `IPERF_TOTAL_TIME` | `--total-time` | `300` | rolling mode wall-time (seconds) |
| `IPERF_HOST_FLOWS` | `--host-flows` | `1` | concurrent iperf processes per directed edge (parallel/sequential) or per-host concurrency cap (rolling) |
| `IPERF_BANDWIDTH` | `--bandwidth`, `-b` | *(unset)* | cap each stream's target rate (iperf2 `-b`), e.g. `100m`, `1g` — lowercase for Mb/s and Gb/s; see **Rate units** below |
| `IPERF_LENGTH` | `--length`, `-l` | *(unset)* | TCP read/write buffer size, e.g. `128K` (iperf2 `-l`) |
| `IPERF_WINDOW` | `--window`, `-w` | *(unset)* | TCP window / socket buffer (iperf2 `-w`) |
| `IPERF_MSS` | `--mss`, `-M` | *(unset)* | TCP maximum segment size (iperf2 `-M`) |
| `IPERF_NO_NAGLE` | `--no-nagle`, `-N` | `0` | `1` disables Nagle's algorithm (iperf2 `-N`); `0` or `1` only |
| `IPERF_BIND` | `--bind`, `-B` | *(unset)* | run the tests over the NIC matching this pattern instead of the login address (see the `--bind` section below) |
| `IPERF_SERVER_BIND` | `--server-bind` | the `--bind` pattern | bind each `iperf -s` daemon to its matching NIC too; `any` starts the daemons without `-B`, on every address |
| `IPERF_DRY_RUN` | `--dry-run`, `-n` | `0` | `1` prints SSH/SCP commands (on the error output) instead of executing, and changes nothing under `RESULTS_BASE`; `0` or `1` only |
| `IPERF_VERBOSITY` | `--verbose`/`-v`, `--quiet`/`-q` | `1` | `-v` traces every ssh/scp invocation on the error output; `-q` suppresses non-WARN/ERROR logs |
| `SSH_USER` | `--ssh-user`, `-u` | `$USER` | SSH login user: letters, digits, `.`, `_`, `@` and `-` (see **Values that are refused**) |
| `START_DELAY` | `--start-delay` | `30` | seconds in the future to schedule the synchronized start |
| `REMOTE_DIR` | `--remote-dir` | `/tmp/iperf_orchestrator` | remote working dir; every remote-side file embeds `<host>_<run-id>`, and `cleanup`, `clean`, `all` and `run` delete only those files and then the directory: they refuse an empty value, `/`, a top-level directory, a value starting with `~`, one with a `..` component, the login directory, a home directory, and a directory holding anything the tool did not write (see **Shared-FS safety**); a relative path is relative to the SSH user's login directory. Before writing to it or running a script from it, each host checks that it is a real directory (not a symlink), owned by the SSH user and not writable by group or others, and fails if not; a new one is created mode `700` |
| `IPERF_ALLOW_SHARED_REMOTE_DIR` | `--allow-shared-remote-dir` | plan `allow_shared_remote_dir=`, else `0` | `1` lets `REMOTE_DIR` be group-writable, for a directory a group shares on NFS; the symlink, owner and other-write checks still apply |
| `PYTHON_BIN` | `--python` | `python3` | Python interpreter for analysis steps |
| `SSH_OPTS` | *(env only)* | `-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o ServerAliveInterval=30` | options passed to every `ssh`/`scp` (`BatchMode=yes` is always added) |

The `--overlay-*` flags and their `IPERF_OVERLAY_*` variables are listed with
the overlays they control, under **Datacenter layout overlays**.

#### Rate units: write `-b` in lowercase

iperf2 reads a rate suffix by its **case** — `iperf --help` puts it as "1k =
1000, 1K = 1024, 1m = 1,000,000 and 1M = 1,048,576" — and `-b` is no
exception. Lowercase `k`/`m`/`g` are decimal (10^3/10^6/10^9 bit/s), the units
every throughput figure here is reported in; UPPERCASE `K`/`M`/`G` are binary
(2^10/2^20/2^30):

| You write | iperf2 sends, per stream |
|---|---|
| `--bandwidth 1000m` (plan `bandwidth=1000m`) | 1000 Mb/s |
| `--bandwidth 1000M` (plan `bandwidth=1000M`) | 1048.576 Mb/s — 4.9% more |
| `--bandwidth 1g` | 1000 Mb/s |
| `--bandwidth 1G` | 1073.74 Mb/s — 7.4% more |

So for "1000 Mb/s", write `1000m`. The value is passed to iperf2 exactly as
written either way; the orchestrator never rewrites it. Where it does read the
rate itself — `iperf_achieved` in `export-overlay` — it reads it the way iperf2
does, so a run asked for `1000M` is scored against the 1048.576 Mb/s iperf2
actually aimed at. `-b` caps each of a test's `--streams` separately, so a
test with `-P 4 -b 1000m` was asked for 4000 Mb/s in all.

The rate `iperf_achieved` is scored against is the one the run's tests asked
for, not the `--bandwidth` in force when the export runs: `parse-csv` reads
each test's `-b` from the command its log records (`# cmd: iperf -c ... -b 2g
...`) into the CSV's `bandwidth` column, and `export-overlay` reads it from
there. An export made later needs no `--bandwidth`; one given a different
`--bandwidth` from the run's keeps the run's rate and says so on stderr, and a
run that used no `-b` has no `iperf_achieved` whatever `--bandwidth` says (and
stderr says that too, when one is set). A CSV written before the column existed
has none; run `parse-csv` on that run again to add it, or the export falls back
to its own `--bandwidth`, as it always did.

#### `--bind` and `--server-bind`: testing a separate data-plane NIC

Many fleets are reached over one interface — the management address in
`servers.txt` — and carry their real traffic on another. Without `--bind`,
every test dials the address in the server list, the kernel routes it over the
management interface, and the run measures the wrong NIC. `--bind PATTERN` puts
the traffic on the NIC you name:

```bash
./iperf-orchestrator.sh --bind mlx5 run        # by interface name
./iperf-orchestrator.sh --bind 10.20.0 run     # by address
./iperf-orchestrator.sh gen --bind mlx5        # or make it a plan setting
```

**Matching.** On each host, PATTERN is looked for as it stands in the lines
of `ip -o -4 addr show`, so it can name the interface or part of its address,
and the **first** matching line's IPv4 address is the one used. It is plain
text, not a regular expression (a `.` matches only a dot), and a
pattern that matches more than one line silently takes the first — `eth1` also
matches `eth10`. Check a pattern on a host with
`ip -o -4 addr show | grep -F -- 'PATTERN'` before a large run.

**What it changes.**

- **Before any test starts**, the orchestrator SSHes to every host (over its
  login address, `--ssh-jobs` at a time) and resolves the pattern to that
  host's data-plane address, and `--server-bind`'s too when it has a pattern
  of its own. If any host has no matching interface for either, the run stops
  there and names those hosts, before a mesh of broken tests is launched.
- **Each client binds and dials the data plane.** Every `iperf -c` binds its
  source to its own host's matching address (`-B <ip>`) and connects to the
  *peer's* data-plane address rather than the peer's login address. Results
  are still labelled with the names from the server list; the address actually
  dialled is recorded as `conn_ip=` in each test log's header.
- **The daemons follow.** `--server-bind` defaults to the same pattern, so
  `start-servers` starts each `iperf -s` with `-B` set to that host's matching
  address, and it accepts connections only on that NIC. A connection routed the
  wrong way then fails loudly rather than quietly measuring the management
  network. A host with no matching interface fails `start-servers`. Give
  `--server-bind` its own pattern when the daemons should listen on a different
  NIC from the one the clients send from: each client then dials the peer's
  `--server-bind` address, where its daemon listens, and still binds its
  source to its own `--bind` address (or to none, without `--bind`). Older
  versions had the clients dial the peer's `--bind` address, where no daemon
  listened, so every test was refused. An empty `--server-bind` is one not
  given, and follows `--bind` too.
- **`--server-bind any` keeps the daemons on every address.** With it,
  `start-servers` starts `iperf -p PORT -s` with no `-B`, and the clients still
  bind and dial as `--bind` says. It works the same as `IPERF_SERVER_BIND=any`
  and as `server_bind=any` in the plan. `any` is never matched as a pattern: to
  match an interface whose name holds `any`, give more of the name
  (`anycast`) or part of its address (`10.20.0`).
- **Everything else stays on the login address.** SSH, `scp`, `status`,
  `collect-results` and `cleanup` are unaffected; only iperf traffic moves.

Every mode honours it, `rolling` included. Both are plan settings (`bind=` and
`server_bind=`), so a plan written with `gen --bind PATTERN` applies it to
every later command. `gen` writes `server_bind=` as `--server-bind` was given
(by the flag, the variable or the plan), and leaves it empty when it only
follows `--bind`, so the daemons follow a later `--bind`, or `bind=` edited in
the plan, too. An older `gen --bind PATTERN` also wrote
`server_bind=PATTERN`, which then held the daemons on that pattern; such a
plan keeps it when `gen` runs again, so empty `server_bind=` by hand to have
the daemons follow `bind=`. A pattern can go into the plan only if it contains
no whitespace.

**Where it shows up.** Each host's session log (`logs/run_<host>.log`, or
`logs/rolling_<host>.log` in rolling mode) carries a
`[bind] <host>: 'PATTERN' -> iface=… ip=…` line, and `-v` logs every peer's
resolved address. `iperf_results.csv` records the sending host's NIC in its
`bind_iface` and `bind_ip` columns, `iperf_pivot.txt` ends with a "Source
bindings" list, and `export-overlay` adds the `iperf_bind_iface` overlay, so a
floor plan shows which NIC each rack's traffic actually rode.

#### `--ssh-jobs` and capped-concurrency parallel SSH

Setup and teardown subcommands (`check-iperf`, `check-servers`, `start-servers`, `distribute-scripts`, `collect-results`, `stop-servers`, `cleanup`) fan out to all hosts in parallel, capped at `IPERF_SSH_JOBS` concurrent SSH/SCP sessions. Per-host output is captured in worker buffers and replayed in server-list order so the screen output stays readable.

The default is derived from the orchestrator host's core count (4× cores, floor 4, capped at 32), which keeps its SSH agent and the per-host sshd happy on most fleets. Bump it (e.g. `--ssh-jobs 64`) when you have hundreds of hosts and the orchestrator's CPU/network can absorb it; lower it if `MaxStartups` on your sshds rejects connections.

The round (`run-tests`) caps how many of its sessions are logging in at once, which is what `MaxStartups` counts: a `parallel` round, an all-to-one round (`--single-server`) and `rolling` mode open their sessions at most `--ssh-jobs` at a time, each opening when an earlier one has started its host's part. Every session then stays open until its host's part ends, so all of them are open together during the round. The hosts still start together, at the scheduled moment, as long as `--start-delay` covers the opening; if opening the sessions runs past it, the round says so in a warning naming `--start-delay` (with `--start-delay 0` there is no scheduled moment to miss). Each host's `logs/run_<host>.log` (`rolling_<host>.log`) starts with `iperf-orchestrator: session open`, the line the orchestrator waits for.

#### SSH key setup

The orchestrator does not distribute SSH keys. Configure key-based, non-interactive SSH to every host before running it — for example with `ssh-copy-id`:

```bash
for h in $(grep -v '^#' servers.txt); do ssh-copy-id "$h"; done
```

Every connection uses `BatchMode=yes`, so any host still requiring a password will simply fail rather than prompt.

#### `--keep-going` for `all`, `run`, `start` and `run-tests`

`all --keep-going` continues past per-host failures (a single host failing `check-iperf` or `start-servers` no longer aborts the whole pipeline), prints its report, and exits 1 if any step failed (see **Exit status**). Without it, the first step up to the tests that records per-host failures aborts the pipeline; from the analysis on, a failure is reported at the end instead. `run` passes the flag through to `all`, and `start --keep-going` runs the tests even when some hosts failed to start their daemon. `run-tests` stops when `distribute-scripts` (which it runs first) failed on any host; `run-tests --keep-going` runs the round on the hosts that got their script (since 2.9.0). The banner `all` and `run` open with, which the run's `orchestrator.log` keeps, names `--keep-going` only when it was given: `=== Running full pipeline (run-tests mode: parallel, --keep-going)  ===`. (2.13.2 and earlier named it on every run, given or not.)

When `all` or `run` stops with an error once `start-servers` has begun (a failed step without `--keep-going`, or a stop that `--keep-going` does not go past, such as a `--bind` pattern that matches no interface on a host), it stops this run's work and the daemons on every host it can reach before it exits, and says so in a line of its own. Its exit status stays that of the error, and the files on the hosts stay. `start` leaves its daemons running when it stops at a failed step, as it does when it finishes; `stop` stops them, and a second `start` uses the ones already listening.

#### Exit status

Since 2.9.0 a host failure shows in the exit status, not only in a `WARN` line, so a script or CI job calling the step commands can tell success from failure:

- `start-servers`, `stop-servers`, `distribute-scripts`, `collect-results` and `cleanup` exit **1** when any host failed, after doing what they could on the rest. The `WARN` line names the hosts that failed. `stop` follows `stop-servers`. For `collect-results` a host that holds none of the run's files is not a failure; one whose `tar` failed, whose `REMOTE_DIR` was refused, or whose logs could not all be unpacked here is (since 3.6.3; before, it was reported as having nothing to collect, or not at all).
- `check-iperf` exits **1** when any host is not `INSTALLED` (`UNREACHABLE`, `MISSING` or `WRONG_VERSION`), and `check-servers` when it could not ask a host (`UNREACHABLE`, or `UNKNOWN`: no `/proc` and no `ps` there), after printing every host; the `WARN` line names them. A missing `mpstat` is not a failure, and `RUNNING` and `STOPPED` are answers, not failures. `status` prints the same tables and still exits 0. Up to 2.13.2 both checks exited 0 whatever they found.
- `run-tests` exits **1** without running a round when `distribute-scripts` failed on any host, unless `--keep-going`.
- `start` stops with exit 1 at the first step with a host failure, unless `--keep-going`; `clean` exits 1 when a host still has leftovers.
- `run` and `all` exit **0** only when every step succeeded on every host, `doctor` included; otherwise they exit **1**, and their last line names each step that failed and its hosts, as in `WARN: run: 2 step(s) failed: start-servers (node06); cleanup (node06)`. Up to the tests, a step with a host failure stops them there, unless `--keep-going`: the first is `check-iperf` when a host is not ready, before any daemon is started (up to 2.13.2 the checks never failed, and they stopped a step later, at `start-servers`). From the analysis on (`process`, `stop-servers`, `cleanup`) a failure no longer stops them before their report: they go on with the steps that are left, print the whole report (the pivot, the result files and, for `run`, the throughput summary), and then exit 1. With `--keep-going` they go to the end as before, and exit 1 when any step failed on a host.
- `process` runs every one of its steps (`collect-results`, `parse-csv`, `parse-cpu`, `make-pivot`, `make-heatmap`, and `export-overlay` when asked for) whatever an earlier one did, so that as much as possible is written, and analyses whatever `collect-results` brought back. It then exits **1** if any step failed, a host that could not be collected from included, and its last line names each, as in `WARN: process: 1 step(s) failed: make-heatmap`. `summarize` does the same with `process`'s steps and `results-summary`, after printing the pivot and the summary it could make. A step that cannot go on at all (`make-pivot` with no CSV) still stops them there with exit 1.
- `make-heatmap` exits **1** when its Python cannot import numpy or matplotlib (it exited 2, the status of a refused setting, before), and `process`, which ends with `make-heatmap`, exits 1 with it (it used to exit 0 unless `--overlay` was on).
- A setting refused at startup exits **2**: a number that is not one, a value outside the characters in **Values that are refused**, an unknown flag or command. Anything else refused before a host is contacted (a missing server list, a plan named with `--plan` or `IPERF_PLAN` that does not exist, a host name that cannot be one, a `--remote-dir` the tool will not delete) exits **1**.
- `help`, `help-advanced` and `version` (and `-h`, `--help`, `--help-advanced`, `--version`, and the banner with no command) are the exception: they run whatever is set, a number out of range and a named plan that does not exist included, and exit 0. `help-advanced` shows each setting as it stands, with a `WARN` line for one that every other command would refuse and `(not found)` beside a missing plan. (2.13.2 and earlier stopped them on both.)

#### `--dry-run`, `--verbose`, `--quiet`

`--dry-run` prints every SSH/SCP command without executing — useful for inspecting what `all` would do before unleashing it on a fleet. `--verbose` traces every ssh/scp invocation as it runs, on the error output and in the run's `orchestrator.log`; `--quiet` drops normal INFO logs and keeps only WARN/ERROR.

The trace never goes to the standard output, so it is never read as part of a host's answer: `check-iperf`, `check-servers` and `status` print the same tables with `-v` as without it, and `--bind` looks up the same peer addresses. In a fan-out each host's trace is shown just before that host's lines; in `rolling` mode it goes to the host's session log (`logs/rolling_<host>.log`). Up to 2.13.2 the trace went to the standard output, where those commands took it in: `check-servers` said every host was `RUNNING`, and with `--bind` every run script was given the trace as its peers' addresses.

A dry run contacts no host and changes nothing under `RESULTS_BASE`. Its `DRY-RUN` lines go where `-v`'s trace goes, so no command reads one as a host's answer. `check-iperf`, `check-servers`, `status` and `clean` print `DRY-RUN  not asked (--dry-run)` for each host instead of a verdict, and `clean` ends by saying that nothing was stopped or removed. A command that writes run files (`create-scripts`, `run-tests`, `start`, `all`, `run`) makes no run directory and leaves `latest` where it is: it writes them to a directory of its own under `$TMPDIR` and names it ("this dry run writes its files to …"). With `--bind` no host is asked for its address, so the run scripts it writes connect to the login addresses. `--dry-run all` and `--dry-run run` print the commands of every step, skip the analysis (no test ran) and exit 0. Up to 2.13.2 the `DRY-RUN` lines were read as the hosts' answers (every host `WRONG_VERSION`, `RUNNING`, `CLEAN`), a dry run moved `latest` to an empty run directory, and `run` and `all` ended with "No CSV" and exit 1.

<!-- docs:end -->
---

<!-- docs:run-modes -->
## Run modes

`run-tests` (and therefore `all`) takes a mode argument that controls how the tests are scheduled. In the first three modes every host runs one one-way `iperf -c` against each of its peers, so a pair `{A, B}` is measured as two directed tests, A→B and B→A, each with its own log. `parallel` runs both at once, so every link carries traffic in both directions simultaneously; `sequential-pair` gives each direction a round of its own. `rolling` is structured differently (see below).

| Mode | What runs concurrently | Wall-clock at N=100, DUR=10 | When to use |
|---|---|---|---|
| `parallel` (default) | all hosts launch all of their clients at once after a synchronized start | START_DELAY + DURATION + 4 s (~44s) | fabric stress testing: load everything at once and see what breaks |
| `sequential-host` | one host at a time runs all of its clients in parallel | ~N × (DURATION + 4 s) (~23 min) | clean numbers per host without inter-host interference |
| `sequential-host --single-server HOST` | every *other* host targets just HOST, simultaneously (all→one) | START_DELAY + DURATION + 4 s (~44s) | incast: what one server's inbound looks like with the whole fleet converging on it |
| `sequential-pair` | exactly one connection on the wire at any moment | ~N(N-1) × (DURATION + 4 s) (~38 h 30 min) | cleanest possible per-pair numbers; usually overkill |
| `rolling` | each host independently picks its least-tested peer, runs one short iperf, repeats for `--total-time`; up to `--host-flows` concurrent flows per host | `--total-time`, plus at most one probe | only practical mode at very large N: per-host load is `--host-flows`, independent of fleet size |

In `rolling` mode no probe starts once `--total-time` is up, even when a
slot frees after it: the probes still running then are let finish, so a run
lasts at most `--total-time` plus one probe (`--duration` and the launch
jitter; its test time limit at worst), and each host's CPU sampler runs
until they have. Earlier versions looked at the clock only before waiting
for a free slot, so each host could start one more probe after the end,
and stopped sampling at `--total-time`, before the last probes were done.

Each round lasts at least DURATION + 4 seconds, because every run script
samples the CPU for that long and waits for the sampler before it ends;
`parallel` and `--single-server` rounds also wait START_DELAY (default 30)
for their synchronized start, and sequential rounds start at once. The
figures leave out the time to open each round's SSH sessions. `hints` works
out the same sums for your own fleet and settings.

Every iperf client is additionally wrapped in a hard per-test time limit
(coreutils `timeout` on the remote host, when present): iperf2's `-t` bounds
the send window, but a client that cannot connect or wedges on a dead peer
would otherwise stall the whole round. The default cap is `--duration` + 30
seconds; `--test-timeout SECONDS` overrides it, and `--test-timeout 0`
disables the cap. A test killed by the cap has `# killed by test timeout
after Ns` in its own test log, in every mode, and its row in
`iperf_results.csv` is a `NO_SUMMARY` with `killed by test timeout after Ns`
in the `error` column (and so in the overlays' `err=`). The sender's
`[FAIL]` line in `logs/run_<host>.log` (`logs/rolling_<host>.log` in
`rolling`) says the same. 2.13.2 and earlier said it only in the run
scripts' `[FAIL]` line (`rolling`'s said `exit_status=124`), and the test
log had just `# exit_status: 124`, which `parse-csv` now reads the same way.
iperf2 prints a test's summary only when its `-t` window ends, so a cap that
is not longer than the duration would kill every test before it reports: it
is refused before anything runs, with exit status 2 and a message naming
both settings, against the duration the run will use (`run --for N` sets it,
outside `rolling`). (2.13.2 and earlier accepted it, and every direction
came back `NO_SUMMARY` from a run that exited 0.)

<!-- docs:end -->
---

<!-- docs:how-it-works -->
## How it works

### Synchronized start (`parallel` mode)
The orchestrator computes `start_time = now + START_DELAY` once locally, pushes that epoch timestamp to every host as a script argument, and each remote run-script sleeps until that epoch before launching iperf. All hosts start within a fraction of a second of each other. The sessions that carry it are opened `--ssh-jobs` at a time, so `--start-delay` has to cover opening all of them; the round warns when it did not.

### Per-host run scripts
Generated locally with each host's targets baked in, then distributed once via scp. The remote side has no orchestration logic — it's just a target list, a synchronization barrier, mpstat in the background, and a fan-out of one-way `iperf -c` calls (one per target, or `--host-flows` per target, all backgrounded and `wait`-ed, each under the per-test time limit).

### One test per directed edge
Every host is the client for its own outbound directions. In a full mesh of N
hosts each one runs N-1 one-way `iperf -c` invocations — the fleet runs
N(N-1) tests in all — and every log file carries exactly one direction's
bytes. The two directions of a pair are measured by the two hosts' own clients,
so in `parallel` mode A→B and B→A run at the same moment on two TCP
connections: the link is loaded both ways, and each number is unambiguously
one direction's.

The load is even by construction: every host sends N-1 tests and receives
N-1, so at N=100 each runs 99 clients. A pair grid (`gen --grid`) enables
directions one at a time, and then each host runs exactly the tests its grid
row enables. `create-scripts` logs the resulting client load (min / max /
mean) so you can confirm the fan-out before the run starts.

### CPU sampling
Each host runs `mpstat -P ALL 1 N` in the background, started right before iperf and running for `DURATION + 4` seconds; the run script waits for it, so every round lasts at least that long. The fallback (`/proc/stat` deltas) kicks in if mpstat isn't installed; the parser detects which format it's reading.

Which hosts are sampled, and when:

| Mode | Sampled |
|---|---|
| `parallel` | every host, through the one round (each sends and receives in it) |
| `sequential-host` | in each round, its sender and every host it sends to |
| `sequential-host --single-server HOST` | every sender and `HOST`, through the one round |
| `sequential-pair` | in each round, its sender and its target |
| `rolling` | every host, through `--total-time` and until its last probe has finished (a host with no enabled peers: `--total-time`) |

A host that only receives in a round runs its run script as `<script> <start> '' receive`: it samples its CPU for the same `DURATION + 4` seconds as the sender and starts no client. That costs one more ssh session per receiver in each round (N-1 per round in `sequential-host`), and no round takes longer. Earlier versions sampled only the round's sender, so a receive-side fault (every receive interrupt landing on one core) never showed in the sequential modes, and a `--single-server` target had no CPU log at all.

Each round adds its samples to the host's `cpu_<host>_<run-id>.log`, so in the sequential modes the log holds every round the host took part in, sending or receiving (in `sequential-pair` earlier versions kept only its last round). `parse-cpu` takes its peaks and means over all of them; with the `/proc/stat` fallback it takes deltas within each round, never across the gap between two. Each round's session output is kept the same way, in `logs/run_<host>.log`, after a line naming the round.

The bar chart annotates each host's bar with peak CPU. Three patterns to watch for:

| Pattern | What it usually means |
|---|---|
| `peak_total_pct` low but `peak_softirq_pct` high on one core | RSS isn't spreading NIC IRQs — one core is doing all the packet work |
| `peak_idle_floor_pct` near 0 but `peak_total_pct` low | One specific core is pinned (usually by softirq) while others sit idle |
| `peak_total_pct` near 100 across all hosts | True CPU bound — throughput numbers measure the CPU, not the fabric |

### Result collection
For each host, one ssh + one scp + one local untar — instead of N-1 individual scp calls. At N=100 that's roughly 300 SSH/SCP operations across the whole pipeline instead of 5,000.

### Hostname sanitization in filenames
Server-list entries like `2001:db8::1` or `[fe80::1]` are sanitized when used in filenames (`iperf_test_<src>_to_<dst>_<run-id>.log`, `cpu_<host>_<run-id>.log`, `run_<host>_<run-id>.sh`, the per-host tarballs): colons, slashes, square brackets and whitespace become `_`, so the path is well-formed on every filesystem. The real name travels in each file's header (`# pair_a=…`, `# host=…`) and the parsers read it from there, so the CSV shows hosts exactly as the server list names them, and an IPv6 address no longer produces broken paths or silently dropped logs. Either spelling works for the transfers too: `ssh` is given the bare address (it cannot resolve `[fe80::1]`), and `scp` the bracketed one (it splits `user@2001:db8::1:/path` at the first colon, at host `2001`). Before 2.6.4 a bracketed entry failed at `ssh` and a bare one sent `scp` to the wrong host.

Two entries whose file names would be the same, such as `node:1` and `node_1` (both `run_node_1_<run-id>.sh`), would write over each other's scripts and logs, so a server list holding them is refused before any host is contacted, naming both, and so is a list that names the same host twice. (2.13.2 and earlier only warned about a host listed twice, and the run then failed in `create-scripts`; two entries that shared file names were not noticed at all.)

### Heatmap auto-degradation
Cell annotations, axis labels, and figure size adapt to N:

| N | Cell labels | Axis labels | Bar value labels | Figure size |
|---|---|---|---|---|
| ≤ 30 | yes | every host, 10 pt | yes | scales linearly |
| 31–50 | no | every host, smaller font (8 pt) | yes | scales linearly |
| 51–60 | no | every host, 8 pt | no | capped |
| > 60 | no | every Nth (~30 shown total), 6 pt | no | capped at 36×32 inches |

At N=100 the heatmap renders as a ~280KB PNG in a few seconds, with slow hosts visible as red rows and columns.

<!-- docs:end -->
---

<!-- docs:output-schema -->
## Output schema

### `iperf_results.csv` (one row per directed test)

Columns appear in this order:

| Column | Meaning |
|---|---|
| timestamp | iperf2's reported test time |
| source | sender host for this row's direction |
| target | receiver host for this row's direction |
| status | `OK`, `NO_HEADER`, `NO_SUMMARY`, `DIRECTION_MISSING`, `READ_ERROR` |
| protocol | `TCP` |
| duration_s, parallel_streams | from the run-script header |
| bind_iface, bind_ip | the sending host's interface and address under `--bind`; empty without it |
| bytes_transferred, bps, mbps | the throughput numbers |
| src_port, dst_port | raw from iperf2 |
| pair_a, pair_b | the two hosts named in the log's header; `pair_a` ran the client |
| filename, error | log file and any error text |
| test_start | epoch seconds the run script stamped just before launching iperf; how `make-pivot` and the overlays tell concurrent flows from repeated probes |
| bandwidth | the `-b` rate the test asked iperf2 for, as written (`2g`, `1000M`), from the `# cmd:` line of its log; empty without `--bandwidth`. `export-overlay` scores `iperf_achieved` against it |

A row for a test that failed (`NO_SUMMARY`, `DIRECTION_MISSING`) carries
what its log's header says, as an `OK` row does: `duration_s`,
`parallel_streams`, `bind_iface`, `bind_ip` and `test_start`, so a refused or
timed-out test can be placed in time. 2.13.2 and earlier left them empty on a
`NO_SUMMARY` row, and `test_start` on a `DIRECTION_MISSING` row. Only
`NO_HEADER` and `READ_ERROR` rows, whose log has no header to read, leave them
empty.

With a server list or plan in force, `parse-csv` keeps only the rows whose
two hosts are both in it, so a host commented out of the list drops out of the
analysis without a re-run. It says on stderr how many rows it left out, for
which hosts and which list (`Left out 14 row(s) for host(s) not in the plan
(./iperf_plan.conf): node05`), and its `Wrote` line counts every log it read
and the rows left out. `NO_HEADER` and `READ_ERROR` rows name no host, so the
list cannot rule them out: they are kept, and `results-summary` counts them
as failures; `make-pivot` and `make-heatmap` leave them out, as they have no
cell. When the list leaves no row at all, `parse-csv` says so, writes nothing
and exits 1. 2.13.2 and earlier dropped `NO_HEADER` and `READ_ERROR` rows
under a list, blamed `servers.txt` whichever list was in force, counted only
the logs that still had a row, and said "No log files found" when the list
left nothing.

### `cpu_summary.csv` (one row per host)

| Column | Meaning |
|---|---|
| host | from the log's `# host=` line; for a log without one (emptied, or cut before its first line), the host in its file name `cpu_<host>_<run-id>.log`, in its sanitized form (2.13.2 and earlier kept the `_<run-id>` on it) |
| source | `mpstat` or `proc_stat` (which parser handled it) |
| n_cpus | core count (mpstat only) |
| peak_total_pct | max box-wide `100 - %idle` across samples |
| mean_total_pct | mean box-wide `100 - %idle` |
| peak_softirq_pct | max `%soft` on any single core |
| peak_softirq_cpu | which core (mpstat only) |
| peak_sys_pct | max `%sys` (box-wide) |
| peak_user_pct | max `%usr` (box-wide) |
| peak_idle_floor_pct | lowest `%idle` on any single core |
| filename | the CPU log the row was parsed from |

A CPU log that cannot be parsed still gets a row, with `source` set to
`PARSE_ERROR` and the other measurements blank. With a server list or plan in
force, `parse-cpu` keeps only the hosts in it, and names the ones it left out
and the list, as `parse-csv` does.

Both files end each line with a line feed alone. 2.13.2 and earlier ended
them with a carriage return and a line feed, so a script reading the last
column (`test_start`, `filename`) got a stray `\r`; `make-pivot`,
`make-heatmap`, `results-summary` and `export-overlay` read either.

### Pivot reading
- **Rows = source**, **columns = target**, as in the heatmap.
- The header's mode, duration, port and streams come from the run (its
  `.run_mode` and the CSV), not from the settings in force. `Hosts:` is the
  number of hosts in the grid: `make-pivot` draws every host the CSV names,
  whatever server list is in force (`parse-csv` is the step that filters by
  the list).
- A cell is a rate: each test's Mb/s as iperf2 reported it, over that test's
  own duration. Tests on the same path that overlapped in time are added
  (the flows of `--host-flows`, which ran at once); tests at different times
  are averaged (`rolling`'s repeated probes). Nothing is divided by the run's
  wall time. When a cell has more than one row, the last line
  (`Samples per cell`) counts them; the header says how they were combined.
- The title says `full-mesh` only when every directed pair of the table's
  hosts has a row in the CSV. Otherwise it says how many directions were
  tested, for example `partial mesh: 5 of 6 directions`: a pair grid that
  blanks a direction, a `--single-server` run and a short `rolling` run all
  leave pairs out.
- A cell with no number has one of three marks, and the legend under the
  header names each: `-` is the diagonal (a host does not test itself);
  `n/t` is a pair with no row in the CSV, so not tested (not planned, or its
  log never came back); `-(N)` is a pair with N rows, none with a number (the
  test ran and failed).
- Under the grid, the per-host incoming totals (each column added up) and the
  fleet aggregate (every cell added up) are bandwidth only when their cells
  were measured at once: in `parallel`, and in a `--single-server` run, whose
  one column is its target's. In `sequential-host`, `sequential-pair` and
  `rolling` the cells come from different rounds, so `make-pivot` leaves both
  out and says why. A run whose mode is not recorded keeps them.

### Heatmap reading
- **Rows = source** (sender direction)
- **Columns = target** (receiver direction)
- Cell `(A, B)` is the throughput of A's test to B (in `parallel` mode, measured while B was sending to A at the same time)
- A row that's all red → that host has bad outbound
- A column that's all red → that host has bad inbound
- A cell with no number is light grey on the diagonal, white where the pair
  was not tested, and dark grey where every attempt failed (`-(N)` in the
  pivot); a key above the grid says which is which, and with cell labels each
  carries the pivot's mark. The title says `full-mesh` only when the pivot's
  does.
- The title's mode and duration describe the run (its `.run_mode`, and the
  `duration_s` most of the CSV's rows have), as the pivot's header does, not
  the settings in force when the picture is drawn; `duration=?` when the CSV
  has none. The title is also stored in the PNG's metadata (`Title`).
- The bar chart underneath ranks hosts by mean outgoing Mbps with peak CPU% labeled when available

### `results-summary`
- It works out one value per directed path by the pivot's rule (overlapping
  tests added, tests at different times averaged), so its count of
  "measured directions", its centiles, mean and "Slowest 5" are over the
  pivot's cells, not over CSV rows: a `--host-flows 2` run counts each path
  once, at the sum of its two flows, and a `rolling` run counts each path
  once, at the mean of its probes.
- "errored/missing" counts each path with rows but no number once (its one
  `-(N)` cell in the pivot), and each row that names no host (a log with no
  header, or one that could not be read).
- "What next" turns the numbers into the next command. Directions with no
  measurement send you to `status` and `check-iperf`. A slowest direction
  below half the median (below half the fastest, when fewer than three
  directions were measured) is named, with the advice to run that pair alone
  in `sequential-pair`. A spread under 15% of the median suggests raising the
  load, but only when at least two directions were measured and none failed:
  a run with a failed direction is never called clean. A host whose CPU
  peaked at 85% or more is named as possibly CPU-bound; so is a host whose
  busiest single CPU was saturated (`peak_softirq_pct` at 85% or more, naming
  the CPU, or `peak_idle_floor_pct` at 15% or less) while the host as a whole
  looked idle. The per-core columns come from `mpstat`; a host sampled from
  `/proc/stat` is judged on `peak_total_pct` alone.

<!-- docs:end -->
---

<!-- docs:overlays -->
## Datacenter layout overlays

A mesh test answers "which host is slow"; a floor plan answers "which rack".
`export-overlay` renders a run as overlays for the
[datacenter layout viewer](https://github.com/MartinGallagher-code/datacenter_visualization),
which paints them over a `.dc` floor plan, so the numbers land on the hardware
that produced them.

```bash
./iperf-orchestrator.sh export-overlay          # -> results/latest/iperf_overlay.tsv
./iperf-orchestrator.sh run --overlay           # write it as part of the pipeline
```

Then open the viewer with the layout and the samples:

```
http://localhost:8000/?layout=floor.dc&results=iperf_overlay.tsv
```

### The overlays

| Overlay | Per | What it is |
|---|---|---|
| `iperf_mbps_out` / `iperf_mbps_in` | direction | throughput, credited to the sender and to the receiver |
| `iperf_mbps_duplex` | host | everything that host carried at once, both directions |
| `iperf_gbytes` | host | total data carried; bytes add over time, so this is exact in every mode |
| `iperf_line_util` | direction | throughput as a % of the NIC's line rate (with `--overlay-line-rate`) |
| `iperf_achieved` | direction | throughput as a % of what `-b` asked iperf2 to send: the run's own rate (the CSV's `bandwidth` column, not the export's `--bandwidth`; see **Rate units**) read by iperf2's own suffix rule (`1000M` is 1048.576 Mb/s) times the test's streams |
| `iperf_rel_median` | direction | that direction against the run's own median, in %, credited to the sender |
| `iperf_rel_median_in` | direction | the same score credited to the receiver, so a host that is slow to receive shows too |
| `iperf_asymmetry` | pair | the gap between a pair's two directions, in % of the faster one |
| `iperf_status` | direction | `OK`, or `FAIL` (with the status, error text and log to open) |
| `iperf_fail_kind` | direction | the failures only, coloured by why (`NO_SUMMARY`, `DIRECTION_MISSING`, …) |
| `iperf_ok_pct` | host | how much of that host's mesh actually measured |
| `iperf_peers` | host | how many distinct peers it exchanged data with |
| `iperf_coverage` | host | those peers as a % of the ones it was *planned* to reach |
| `iperf_tests` | host | how many directed tests it took part in |
| `iperf_state` | host | the roll call: `TESTED`, or `NO-DATA` for a host that never answered (it sent no test and none sent to it measured) |
| `iperf_cpu_peak`, `_mean`, `_softirq`, `_sys`, `_user`, `_idle_floor` | host | from `cpu_summary.csv` |
| `iperf_bind_iface` | direction | which NIC the traffic rode, when `--bind` was used |

The three derived overlays are the ones worth opening first, because they say
things the raw Mb/s cannot:

- **`iperf_rel_median`** scores every direction against the median of the run
  it came from, so a bad link stands out at any fabric speed — 100% is normal
  here, 45% is half speed, and you do not have to know what "good" is for this
  hardware. It ships with a diverging palette pinned at 0–200%, so slower-than-
  normal and faster-than-normal read differently rather than as one ramp, and
  aggregates with `median`. That last choice matters on a mesh: every host
  talks to the slow host, so every host's *worst* direction is the one to it,
  and a `min` aggregation paints the whole floor red while hiding the host that
  is actually slow. The median distinguishes "I am slow" (all my directions
  are) from "I have a slow peer" (one is). Switch it to `min` in the viewer
  when you do want the worst link anywhere. It is credited to the sender, as
  `iperf_mbps_out` is, so it finds a host that is slow to *send*. A host that
  is slow to *receive* still sends at full speed and reads about 100% here,
  while its slow directions land on its peers, one each, where their medians
  hide them. **`iperf_rel_median_in`** is the same score credited to the
  receiver, as `iperf_mbps_in` is, with the same palette, range and `median`;
  that is where such a host shows, and the two together say which side of a
  host is slow.
- **`iperf_asymmetry`** is the shape a duplex mismatch, a one-way policer or a
  congested return path makes — a pair whose two directions disagree. It is
  credited to both ends (either NIC can be the cause) and aggregates with
  `median`, for the reason `iperf_rel_median` does not use `min`: on a mesh
  every host shares a pair with a lopsided host, so `max` would paint every
  host with that one pair's gap, the host at fault no different from the
  rest, while the median picks out the host whose pairs are lopsided. A single
  bad pair between two otherwise healthy hosts does not move it; that shows in
  `iperf_mbps_out`/`iperf_mbps_in`, and switching to `max` in the viewer shows
  the most lopsided pair on each host.
- **`iperf_ok_pct`** keeps a mostly-broken host from hiding behind its one good
  link. Sent and received directions are tallied separately and the **worse**
  side is the value, with `sent=`/`recv=` metadata naming which one failed: a
  host that receives fine and cannot send anything reads 0%, not the 50% an
  average of its two halves would suggest. Tallying both sides also means a
  receive-only host in a partial-mesh grid still gets a reading.

Every overlay arrives with units, ramp direction and a short name, and each
percentage states its real `0–100` range — an auto-scaled CPU overlay makes a
30% peak look alarming purely for being the highest number present. Sample
metadata carries the peer, the test's timestamp, which parser produced a CPU
row (`src=mpstat`), how many cores it saw, which core saturated (`core=7`),
and — on a failure — the error text and the log file to open (`err=`, `log=`).
The file header records the run id, its **mode** (a `parallel` run is the whole
fleet under load at once; `sequential-pair` is one link's uncontended maximum;
they are not comparable) and the duration/streams/protocol every sample shared,
so only a row that departs from them pays for saying so.

One measured row becomes one sample: nothing is averaged on the way out, so
the viewer's own aggregation menu does the reducing (`mean` reads as "across
peers", `max` as "the best peer", `min` as "the worst", `stdev` and `range` as
"how steady was it"). `--overlay-reduce` collapses to one median sample per
host per overlay when the raw row count matters.

### Rolling runs, and what "carried at once" means

`iperf_mbps_duplex` is the one figure that cannot be a plain sum. Parallel and
sequential modes fire a round's flows together, so those rates genuinely add;
rolling mode probes the same pair over and over, and adding those reports more
than the NIC can carry. So rows are clustered by overlapping test window,
summed inside a cluster and averaged across clusters — the same rule
`make-pivot` uses on its cells, for the same reason. A CSV with no
`test_start` cannot say what was in flight together, and there the overlay is
left out with a note on stderr rather than guessed at. `iperf_asymmetry`
compares each direction's *median* for the same reason: on a rolling run,
comparing one arbitrary probe against another turns ordinary variance into an
apparent duplex fault.

**A direction that produced no number is never exported as 0 Mb/s.** Zero is a
measurement, and averaging it in makes a broken link read as a slow one. Those
directions leave as `iperf_status=FAIL` and pull their host's `iperf_ok_pct`
down — visible on the rack, absent from the throughput math. The same holds for
blank cells in `cpu_summary.csv` (a `/proc/stat` host has no per-core columns):
skipped, not zeroed.

### Two blind spots this closes

**A host that never reported.** A host that never answered — SSH refused,
iperf2 missing, no daemon, box down — has nothing of its own to paint, and an
element with no data on a floor plan reads as "not part of this test". That is
the one reading that is certainly wrong. In a mesh such a host still has rows,
because every peer's failed test to it names it, but it sent no test and
nothing sent to it measured; a host in the server list may also produce no
rows at all. Either way it is exported as `iperf_state=NO-DATA`, with
`iperf_ok_pct` at 0 and, with a server list, `iperf_coverage` at 0, so it sits
on the same overlays as every other broken host instead of disappearing or
reading `TESTED`, and stderr names it. A host that ran its own tests stays
`TESTED`, even if every one of them failed. (`iperf_status` is per direction:
the failed tests aimed at a silent host are credited to their senders, so it
has no `iperf_status` sample of its own.)

**A fabric that is uniformly slow.** `iperf_rel_median` compares each direction
against the run's own median, which is exactly what you want when one link is
sick — and useless when *everything* is at half speed, because the median is
half speed too and every direction reads a comfortable 100%. The viewer's
auto-scaled colours hide it for the same reason. Tell the export what the NIC
is and both problems go away:

```bash
./iperf-orchestrator.sh export-overlay --overlay-line-rate 25000   # 25 GbE
```

Throughput overlays are then scaled `0..25000` (and duplex `0..50000`) instead
of to whatever this run produced, and `iperf_line_util` gives each direction as
a percentage of line rate. It is never guessed: without the flag the overlay is
absent, because a run cannot tell you what the hardware was capable of.

### Comparing two runs

Every overlay is named with a prefix (`iperf_` by default). Give two exports
different prefixes and they load into one file as separate overlays, so the
viewer shows them side by side instead of averaging them together:

```bash
./iperf-orchestrator.sh --run-id monday export-overlay \
    --overlay-out compare.tsv --overlay-test-prefix before_ --overlay-run before
./iperf-orchestrator.sh export-overlay \
    --overlay-out compare.tsv --overlay-append --overlay-test-prefix after_ --overlay-run after
```

`--overlay-run LABEL` sets the `run=` tag each sample carries, which is what
tells them apart in the inspector when they *do* share an overlay.

### Kinship with `mx export`

[`matrix_orchestrator`](https://github.com/MartinGallagher-code/matrix_orchestrator)
writes overlays into the same results file, and the two tools deliberately
answer the same questions the same way: `iperf_achieved` is `mx_achieved`
against a target rate, `iperf_coverage` is `mx_coverage`, `iperf_tests` is
`mx_intervals`, `iperf_state` is `mx_state`, and both keep per-host and
per-peer values in separate overlays so the two granularities never reduce
into each other. Numbers are written the same way too — four significant
digits, fixed notation, because `%g` turns a host's aggregate into
`1.163e+06`, which is correct and unreadable in a file people grep. Load an
`mx` export and an iperf export together and they read as one system.

### Matching hosts to the layout

Targets are the names this orchestrator tested with, and the viewer resolves
any unique suffix of an element path — so a hostname-shaped layout
(`wr12r06u15`) matches with no mapping at all, and generating `servers.txt`
from the `.dc` file is the way to keep it that way. When the two disagree
(an IP list against a hostname floor plan), map them:

```bash
cat > hosts.map <<'MAP'
10.0.0.10   wr01r01u01      # <host as tested>  <layout element>
10.0.0.11   wr01r01u02
MAP
./iperf-orchestrator.sh export-overlay --overlay-map hosts.map
```

Peers are renamed too, so the inspector stays in one namespace.
`--overlay-prefix DH1/A/` prepends a path instead, for addressing one row of a
bigger floor plan. Hosts missing from a map file keep their own name and are
reported on stderr rather than dropped.

### Appending runs

The viewer's results format is append-only: every sample carries `run=<run-id>`,
and a nightly export into one file accumulates history the viewer can aggregate
(`last` for right now, `min` for the worst night).

```bash
./iperf-orchestrator.sh export-overlay --overlay-out nightly.tsv --overlay-append
```

`--overlay-format ndjson` writes one JSON object per line instead — the same
overlays, for anything that would rather generate JSON than columns (the
extension picks it automatically, so `--overlay-out nightly.ndjson` is enough).
Every line of it is JSON, to a file or to stdout: a `!test` object per overlay,
then a sample object per sample. The `#` header the text format opens with
(the version, the run and its mode, the counts, the run's shape, when the tests
ran, any window, `-b` target or line rate, and the hosts that produced no rows)
is not written into it; it goes to stderr instead, ahead of the export's
counts. A file appended to by an earlier version still opens with that
version's `#` lines, which the viewer skips and a plain NDJSON reader does not.
`--overlay-out -` writes to stdout, and `--overlay-no-meta` omits the `!test`
lines that carry units, ranges, palettes and short names.

### Steady state only: `--overlay-window`

A long rolling run spends its first minutes ramping up, and the steady state is
what belongs on the wall. `--overlay-window SECONDS` keeps only the tests that
started in the last SECONDS of the run, counting back from the last test to
start:

```bash
./iperf-orchestrator.sh export-overlay --overlay-window 600   # the last 10 minutes
```

Failed tests carry their `test_start` too, so the window leaves out an old
failure as it does an old measurement, and a host's `iperf_ok_pct` and `FAIL`
samples describe the window, not the whole run. Rows with no `test_start` (a
log with no header, or a failure in a CSV written by 2.13.2 or earlier, where
failures had none) cannot be placed in time, so they are kept rather than
dropped. The file header records the window and how many earlier tests it left
out.

### Export options

Each flag has an environment variable; the flag wins when both are set.
Passing a flag that names a destination, format, map, prefix, label, window or
line rate is itself a request for the overlay, so `process --overlay-out x.tsv`
needs no separate `--overlay`. The environment variables only configure the
export: to have `process` write it, set `IPERF_OVERLAY=1` as well.

The values are checked when any command starts, with the other settings, from
the flag or the variable: `--overlay-window` must be a whole number (0 or
more), `--overlay-line-rate` a whole number of 1 or more, `--overlay-format`
`tsv` or `ndjson`, and `--overlay-run` must hold no whitespace or `"` (spaces at
its ends are dropped). A bad one stops every command but `help` and `version`
with exit status 2, before any host is contacted. A `--overlay-map` that names
no file is refused at the same point when an overlay was asked for
(`export-overlay`, `--overlay` or `IPERF_OVERLAY=1`). (2.13.2 and earlier
checked them only when `export-overlay` ran, which in a `run` or `all` is
after every test, and `--overlay-window` not at all: a value that was not a
whole number ended in a Python traceback.)

| Flag | Env var | Default | Purpose |
|---|---|---|---|
| `--overlay` | `IPERF_OVERLAY` | `0` | also write the overlay during `process` (and so `summarize`, `run`, `all`) |
| `--overlay-out FILE` | `IPERF_OVERLAY_OUT` | `<run-dir>/iperf_overlay.tsv` | destination; `-` is stdout |
| `--overlay-format FMT` | `IPERF_OVERLAY_FORMAT` | from the extension, else `tsv` | `tsv` or `ndjson` |
| `--overlay-map FILE` | `IPERF_OVERLAY_MAP` | *(unset)* | `<host> <element>` lines renaming tested hosts to layout elements |
| `--overlay-prefix STR` | `IPERF_OVERLAY_PREFIX` | *(unset)* | prepended to every target, e.g. `DH1/A/` |
| `--overlay-test-prefix STR` | `IPERF_OVERLAY_TEST_PREFIX` | `iperf_` | prefix on every overlay name, for comparing runs side by side |
| `--overlay-run LABEL` | `IPERF_OVERLAY_RUN` | the run id | the `run=` tag on every sample |
| `--overlay-window SECONDS` | `IPERF_OVERLAY_WINDOW` | `0` (the whole run) | only tests started in the last SECONDS |
| `--overlay-line-rate MBPS` | `IPERF_OVERLAY_LINE_RATE` | *(unset)* | NIC line rate: absolute throughput scales, plus `iperf_line_util` |
| `--overlay-append` | `IPERF_OVERLAY_APPEND` | `0` | append to the destination instead of replacing it |
| `--overlay-reduce` | `IPERF_OVERLAY_REDUCE` | `0` | one median sample per host per overlay |
| `--overlay-no-meta` | `IPERF_OVERLAY_META=0` | metadata on | omit the `!test` metadata lines |

<!-- docs:end -->
---

<!-- docs:run-directories -->
## Stateless mode and run directories

There is no state file. Each invocation that produces results creates a fresh `./results/<run-id>/` directory (run-id = timestamp), and `./results/latest` is updated to point at it (a `--dry-run` does neither; see `--dry-run`). A run that starts in the same second as one whose directory is already there is given the next free name, `<timestamp>_2`, then `_3` and so on, so two commands started together, or one straight after another that failed part way, each get a run of their own; earlier versions wrote the second into the first one's directory. An explicit `--run-id` or `IPERF_RUN_ID` still names its run as given, existing or not. Read-side commands (`parse-csv`, `parse-cpu`, `make-pivot`, `make-heatmap`, `results-summary`, `export-overlay`) follow `latest` by default, or take `--run-id <id>` to address a specific run. `status` derives state by probing hosts live (running `iperf -v` and `pgrep iperf` on each).

Every subcommand is safe to re-run individually. Common workflows:

```bash
# Full pipeline (creates a new run-id)
./iperf-orchestrator.sh --servers servers.txt all

# Re-run just the analysis on the most recent run
./iperf-orchestrator.sh parse-csv
./iperf-orchestrator.sh parse-cpu
./iperf-orchestrator.sh make-pivot
./iperf-orchestrator.sh make-heatmap

# Re-render the heatmap for an older run
./iperf-orchestrator.sh --run-id 2026-05-05_14-22-01 make-heatmap

# Run two modes back-to-back; each gets its own results subdir
./iperf-orchestrator.sh --servers servers.txt all parallel
./iperf-orchestrator.sh --servers servers.txt all sequential-host
ls results/
```

**`status`'s progress lines.** For the latest run (or `--run-id`), `status` shows one line per host, from the host's status file and its count of test logs: `NOT-STARTED` (its own tests have not begun), `RUNNING n/N tests` with the last line its status file holds, `DONE n/N tests`, `INTERRUPTED`, or `UNREACHABLE`. `N` is what the run gives the host in its mode: its directed pairs (a pair grid's row) times `--host-flows`, and `--host-flows` for a `--single-server` sender. A `sequential-pair` host's status file ends in `DONE` after each of its rounds, so until its last round is in, or the run has ended, it shows `WAITING n/N tests (between its rounds)`. The `--single-server` target sends nothing and shows `TARGET    receiving from K host(s)` (`received` once the run has ended). A `rolling` host has no count to reach, so no `/N`: it shows `RUNNING n tests so far` until its loop ends, then `DONE n tests` (the rolling loop writes the status file's `START` and `DONE` lines as the run scripts do; earlier versions wrote none, and a rolling run read `RUNNING` until its work directory was removed). `run-tests` records the run's mode and target in `.run_start` in the run directory as the run starts, and `.run_mode` when it ends; a run with no `.run_start` (made by an earlier version) is read as `parallel`. Earlier versions read every run that way, so a `sequential-pair` host read `DONE 1/2 tests` between its rounds, a `--single-server` sender `DONE 1/2 tests`, and the target `NOT-STARTED` throughout.

### Shared-FS safety on the remotes

`REMOTE_DIR` (default `/tmp/iperf_orchestrator`) can point at a shared filesystem (NFS home, GPFS, etc.) while a run is in flight. Every remote-side file the orchestrator creates embeds both the sanitized hostname and the run-id, so hosts sharing the directory, and simultaneous or back-to-back runs, never overwrite each other's files.

**Each run touches only its own files** (since 2.8.4). `distribute-scripts` clears out the files of an earlier attempt at the same run, `collect-results` lists the files to fetch, and `status` counts each host's logs so far. All three select exactly this run's test logs. A test log counts only if its name is `iperf_test_<src>_to_<dst>_<run-id>.log`, with `_f<N>` (a flow number) or `_<N>` (a rolling sequence number) before the run id where those apply. `<src>` and `<dst>` must be hosts in the server list. Status files and CPU logs are taken by their exact names, one per host. Before 2.8.4 these steps used globs such as `iperf_test_*_<run-id>.log`, which also match another run whose id ends in `_<run-id>`. A run `baseline` sharing a directory with a run `tuned_baseline` deleted that run's logs when it distributed its scripts, and collected them as its own.

**Cleanup is not scoped by run.** `cleanup`, `clean`, and the last step of `all` and `run` remove every file the tool writes in `REMOTE_DIR` (any run's) and then the directory. `all` and `run` leave out a host whose results they could not collect (since 3.6.3; before, they deleted the only copy): its files stay, the run exits 1 and names it, and once the cause is fixed `iperf-orchestrator --run-id <run-id> process` fetches them and `clean --yes` then removes them. When hosts share the directory, none of them empties it in that case. On a shared filesystem that removes the directory for everyone, including the files of any other run still using it. Give concurrent runs their own `--remote-dir`, or use `start` / `summarize` / `stop` and clean up once every run sharing the directory has finished.

**What exactly is deleted, and what is refused** (since 2.8.0). Before 2.8.0 these commands ran `rm -rf "$REMOTE_DIR"` and nothing checked the value: `--remote-dir /home/alice clean` deleted a home directory. Now:

- **They ask.** `cleanup` and `clean` need `--yes`; on a terminal `clean` asks instead (`y` to go on), and anywhere else it refuses without contacting a host. `all` and `run` say at the start which directory they will delete at the end.
- **Refused before any host is contacted:** an empty `REMOTE_DIR`; `/` (or `//`, `/./`); a top-level directory such as `/tmp` or `/home`; anything starting with `~` (the hosts get the value quoted, so `~` is never expanded); a value with a `..` component; the login directory itself (`.`); a home directory by its shape (`…/home/<user>`, `…/Users/<user>`, `/root`, `/var/root`); and this machine's `$HOME` or a directory above it. The command fails with the reason and exits non-zero.
- **Refused on the host, removing nothing there:** a `REMOTE_DIR` that fails the ownership checks below (a symlink, another user's, writable by others); one that is, or holds, the SSH user's home directory; and one holding anything the tool does not write there (which a home directory always does, so another user's is refused too). No other account is looked up on the host (since 2.13.2): 2.8.0 to 2.13.1 listed every account in the host's password database and entered each home directory, which could hang `cleanup` on hosts whose accounts come from LDAP or whose homes are automounted. The tool's own names are `run_iperf_*.sh`, `.run_iperf_*.tmp`, `iperf_test_*.log`, `iperf_run_*.status`, `iperf_run_*.sid`, `iperf_server_*.log`, `iperf_daemon_*.pid`, `iperf_daemon_*.log`, `cpu_*.log`, `_results_*.tar.gz` and `_iperf_files_*.list`, as plain files or symlinks (a symlink is removed, never followed). The error lists what else is there; move it out, or pick another `--remote-dir`. A pid file whose iperf daemon is still running stops the removal too (since 2.13.0): `stop-servers` stops only the daemons it has a pid file for, so the daemon would be left running with no way for the tool to stop it. Run `stop-servers` first, as `clean`, `all` and `run` do.
- **Otherwise** those files are removed and then the empty directory (`rmdir`), so nothing the tool did not write can be deleted. A `REMOTE_DIR` that does not exist is left alone. `clean` then checks that the directory is gone and reports `LEFTOVER` (and fails) on any host where it is not.

Before 2.6.4 a quote in the value could also break out of it on the host; now it cannot (see **What reaches the hosts**).

**On a host other people use**, the default `/tmp/iperf_orchestrator` is a name anyone can create first. If another user owned that directory (or could write to it), they could replace a run script before it ran, or leave a symlink where `distribute-scripts` writes, so that the SSH user's file at the other end of it was overwritten. Since 2.7.0 every host checks `REMOTE_DIR` first:

- `start-servers` (and so `start`), `distribute-scripts`, `run-tests` in every mode and `collect-results` each check it on every host before writing to it or running a script from it. It must be a real directory (not a symlink, and not a path ending in `/` that leads through one), owned by the SSH user (`id -u` on the host), and not writable by its group or by others. If it is not, that host fails with an error naming the directory, its owner and its mode, and nothing is written there or run from it. The other hosts go on, as with any per-host failure (`all` and `start` stop unless `--keep-going`).
- A `REMOTE_DIR` that does not exist yet is created with `mkdir -m 700`, so only the SSH user can use it. Its parent directories, if any are missing, get the login shell's umask, as before.
- A run script is copied to a temporary name in `REMOTE_DIR` and then renamed over its real name, after anything already standing at that name is removed, so a symlink planted there is replaced, never followed.

If another user already holds `/tmp/iperf_orchestrator` on a host, that host now fails instead of being used: pick a `--remote-dir` of your own (one in the SSH user's home is safest), or remove the directory. A directory that was made group- or world-writable by hand needs `chmod go-w`. **On a shared filesystem** where `REMOTE_DIR` is deliberately group-writable (an NFS directory a team shares), pass `--allow-shared-remote-dir` (or set `IPERF_ALLOW_SHARED_REMOTE_DIR=1`, or put `allow_shared_remote_dir=1` in the plan): it lifts the group-write check only. `gen --allow-shared-remote-dir` writes the key, so the later commands need no flag, `stop-servers` and `stop` included; up to 2.13.2 the flag had to be given again to every command, and a `stop-servers` without it refused that host's directory and left its daemon running. `clean`, `cleanup`, `all` and `run` name `allow_shared_remote_dir=` when it came from the plan. The directory must still be the SSH user's own, not a symlink, and not writable by others, and anyone in the group can still swap a script, so use it only with a group you trust.

### The iperf daemons

Since 2.13.0 the tool stops only the iperf daemons it started, and makes sure the ones it starts are listening:

- **`start-servers`** starts `iperf -p PORT -s` on each host (with `-B` for `--server-bind`, but not for `--server-bind any`), in the background with hang-ups ignored so that it outlives the ssh session, as `-D` did. It records the daemon's pid in `REMOTE_DIR/iperf_daemon_<host>_<port>.pid`, and what the daemon prints goes to the `.log` beside it. Then it waits up to 5 seconds for that pid to hold a listening socket on the port. It looks with `ss -ltnp`; without `ss`, through `/proc/net/tcp`; with neither, it settles for no bind error in the daemon's log after a second. If the daemon is not listening, `start-servers` stops it and fails for that host, quoting the last line this start wrote to the log. It adds the advice about a taken port (stop what holds it, or pick another `--port`) only when this start's log says the port is taken; for any other cause it names the log file on the host instead. A host with no `iperf` command is told "iperf2 is not installed", and one whose `iperf -v` says iperf 3 is told it has iperf3, before any daemon is started; up to 2.13.2 both got the advice about the port. Before 2.13.0 it ran `iperf -s -D`, which detaches before it binds: on a port someone else held, it printed "Running Iperf Server as a daemon", exited 0, and the daemon was gone a moment later. A daemon of the tool's own already listening on the port is left as it is. `collect-results` brings each host's daemon log (`iperf_daemon_<host>_<port>.log`, for the port in force) back into the run directory, whole and under its own name: it is per host and port, not per run, and every daemon started on that port appends to it, so it holds earlier runs' lines too. 2.13.2 and earlier never fetched it; they looked instead for an `iperf_server_<host>_<run-id>.log` that nothing writes, and the `-v` line said "server log" whatever came back. That line now names what each host's tarball brought back (client logs, daemon log, CPU log, status).
- **`stop-servers`** (and so `stop`, `clean`, `all`, `run` and an interrupted run) reads that pid file. It stops the pid only while that pid is still `iperf -p PORT`, which it checks through `/proc`, or `ps` without it. A daemon that is already gone, or a pid that now belongs to something else, only loses its pid file. Before 2.13.0 it ran `pkill -f '^iperf -p PORT '`, which also killed any iperf daemon on that port that someone else had started. A host with neither `/proc` nor `ps` fails rather than guesses. `pkill` and `pgrep` are no longer needed.
- **`check-servers`** (and the Daemons part of `status`) reports `RUNNING pid N: …` only for that daemon on `--port`. Before 2.13.0 it reported any iperf process at all, on any port. `STOPPED` means the host answered and has no such daemon; `UNKNOWN`, that it has neither `/proc` nor `ps` to look at the recorded pid; `UNREACHABLE`, that ssh could not log in, so the host was not asked (its daemon may well be running). Up to 2.13.2 a host ssh could not reach was reported `STOPPED`.
- A host without `ip` is told so when `--server-bind` or `--bind` needs it, instead of being told that the pattern matched no interface.

The pid file lives in `REMOTE_DIR` and is named after the port, so a `stop-servers` with another `--remote-dir` or `--port` does not find it. **A daemon that a version before 2.13.0 started has no pid file**, and `stop-servers` leaves it running. Its port is then taken, and `start-servers` says so. Stop it by hand on the host: `pkill -f '^iperf -p 5001 '`.

### What reaches the hosts

Every value the orchestrator puts into a command a host runs — host names, `--remote-dir`, `--run-id`, `--bind` / `--server-bind`, the `-b` / `-l` / `-w` / `-M` values, and the same settings from a plan file — is quoted so it arrives as the literal value it is. A quote, `;`, `$(...)`, a backtick or a newline in one is part of the value, never a second command. (Before 2.6.4 they were pasted in unquoted, and any of those ran on every host.) Since 2.11.0 a value that can never be valid is also refused before any host is contacted (**Values that are refused**, below); the quoting stays, for a `--bind` pattern, which is not checked, and for anything a host itself prints. A value made only of ordinary characters is sent exactly as before, and an iperf value with spaces in it is still split into words, as it always was. This holds with bash 4.2 to 5.2 on the orchestrator and on the hosts, and in multibyte locales such as GBK. A remote path that holds characters a shell would read (`$`, quotes, spaces, …) is copied over `ssh` + `cat` instead of `scp`, because `scp` before OpenSSH 9.0 hands the remote path to the remote shell.

The SSH destination always comes after `--`, so an `--ssh-user` that starts with `-` cannot be read by `ssh` as an option. `collect-results` keeps only regular files from each host's tarball: this run's test logs, and that host's own daemon log, status and CPU files. Anything else in it (a symlink, a directory, another host's CPU file, a file such as `iperf_pivot.txt`) is left out, with a warning. A tarball left in `REMOTE_DIR` by an earlier collect is deleted before a new one is built, so it is never fetched again.

### Values that are refused

Since 2.11.0 a value that can never be a run id, a path, a user name, an iperf value or a host is refused before any command runs and before any host is contacted. Until then every value was accepted and quoted, so none of these could run anything on a host, but some did harm or failed late: `--run-id ../../x` wrote its run two levels above `--output` and pointed `latest` at it, an empty `--remote-dir=` was taken, and a host name with a quote or a space failed only when `ssh` tried it.

| Value | Set by | Accepted |
|---|---|---|
| run id | `--run-id`, `IPERF_RUN_ID` | letters, digits, `.`, `_` and `-`; not `.` or `..` |
| remote work dir | `--remote-dir`, `REMOTE_DIR`, plan `remote_dir=` | anything but empty or a control character (a newline, a tab, …) |
| SSH user | `--ssh-user`, `SSH_USER`, plan `ssh_user=` | letters, digits, `.`, `_`, `@` and `-`; not starting with `-` |
| iperf values | `--bandwidth`, `--length`, `--window`, `--mss`, their `IPERF_*` variables and plan keys | letters, digits, `.`, `,`, `:`, `+` and `-`, in words separated by spaces (split into words, as always) |
| host | server-list and plan host lines, `--single-server` | letters, digits, `.`, `_`, `:`, `%` and `-`; an IPv6 address may be in one pair of `[ ]` (`[fe80::1%eth0]`) |
| on/off setting | `IPERF_NO_NAGLE` and plan `no_nagle=`, `IPERF_DRY_RUN`, `IPERF_ALLOW_SHARED_REMOTE_DIR`, `IPERF_OVERLAY`, `IPERF_OVERLAY_APPEND`, `IPERF_OVERLAY_REDUCE`, `IPERF_OVERLAY_META` | `0` or `1` (empty is the default). Up to 2.13.2 anything else, `yes`, `true` and `on` included, was silently off: `no_nagle=yes` ran without `-N`, and `IPERF_DRY_RUN=true` ran for real |
| overlay values | `--overlay-window`, `--overlay-line-rate`, `--overlay-format`, `--overlay-run`, `--overlay-map` and their `IPERF_OVERLAY_*` variables | a whole number (0 or more) for the window, 1 or more for the line rate; `tsv` or `ndjson`; a run label with no whitespace or `"`; a map file that exists, when an overlay is asked for (see **Export options**) |

A refused setting stops the command with exit status 2 and names the value and every place it can be set. So does a number that is not one or is out of range (`--port`, `--duration`, `--streams`, `--host-flows`, `--total-time`, `--ssh-jobs`, `--start-delay`); when it came from the plan, the message names the plan's key and the plan file too: `IPERF_STREAMS / --streams / streams= in the plan ./iperf_plan.conf must be a non-negative integer (got 'four')` (up to 2.13.2 it named only the flag and the variable). A refused host stops every command that contacts hosts (`status` included) with exit status 1 and lists every entry it refused; `gen` writes no plan from such a list. A server list (or a pair grid's header) that holds the same entry twice, or two entries that would share file names (see **Hostname sanitization in filenames**), is refused the same way, with each such entry named. `--bind` and `--server-bind` are patterns matched against `ip addr` output, not values, and are not checked. `help` and `version` still run whatever is set.

A run that an earlier version made with an id outside the set (`--run-id 'nightly run'`) can still be followed through `latest`, but no longer named with `--run-id`: rename its directory under `results/` to address it.

<!-- docs:end -->
---

<!-- docs:design-decisions -->
## Design decisions and lessons learned

This section documents *why* the script is shaped the way it is. Most of these were arrived at by hitting a real problem and fixing it.

### iperf3 was the wrong tool for full-mesh testing
The first version of this script used iperf3 with JSON output. iperf3 has nicer reporting (TCP retransmits, CPU utilization in the output, structured JSON), but its server is single-threaded and accepts one client at a time. At 100 hosts, every other host trying to connect to one server simultaneously would mostly fail with "the server is busy running a test." Working around this means running 100 iperf3 daemons per host on 100 ports, plus a port-assignment scheme, plus 100× the firewall config. We switched to iperf2 and the architecture got dramatically simpler.

### One-way tests per directed edge, not `--full-duplex`
Earlier versions measured each pair with iperf2's `--full-duplex`: one TCP socket carrying both directions, both numbers from one test, half the test count. It did not survive iperf2's CSV output. The `-y C` reports label per-direction rows and SUM rows inconsistently across iperf2 builds and `-P` values, so the same cell could read one direction, the other, or both added together depending on which iperf2 a host had. The orchestrator now runs one unidirectional `iperf -c` per directed edge and has the two hosts of a pair test their own outbound direction at the same moment. In `parallel` mode the link still carries both directions at once, and every log holds exactly one direction's bytes whatever the iperf2 build.

### Client assignment: from the parity rule to every host a client
With one full-duplex test per pair, somebody had to be the client, and "lex-smaller host is always the client" was pathologically imbalanced — lex-first ran N-1 clients, lex-last ran 0. A parity rule on host indices fixed that (49 or 50 clients each at N=100). Moving to one test per directed edge removed the question: every host is the client for its own outbound directions, so every host runs N-1 clients and the load is even by construction.

### Per-host iperf parallelism
A subtle bug in early versions: `parallel` mode synchronized the *start* of each host but each host then ran its iperf3 calls in a serial `for` loop. So all hosts started at T+0, but A→B finished before A→C started. The whole point of parallel mode is to load the wire all at once; we were missing it. Fixed by backgrounding each `iperf` call with `&` and `wait`-ing for the whole batch on each host.

### CPU sampling has to run on every host, including the no-client one
In a full mesh every host has client work, but a pair grid can leave a host with no outbound tests at all (a blank grid row). That host's CPU is still doing real work, terminating every inbound flow, so it still needs to be sampled. The run-script keeps the mpstat sampler running even when its target list is empty. The sequential modes need the same for the hosts receiving in each round, which send nothing in it: their run scripts run as `receive`, sampling only (see **CPU sampling**).

### Synchronized barrier instead of locks/coordination
The first design considered something like a GPIO-style "everyone signal ready" barrier. Vastly simpler: pick a future epoch timestamp, push it to every host, each host sleeps until then. No coordination, no failure modes around partial-readiness, no protocol to debug. Just a number.

### Tar-batched result collection
N-1 sequential scp calls per host at N=100 is ~80 minutes of pure SSH handshake overhead. One tar + one scp + one local untar per host is closer to a few minutes. Same data, ~17× faster, and the tarball naming naturally namespaces server-side log files (which were originally going to collide on extract).

### Embedded Python for analysis
The bash script runs locally only; on remote hosts the only assumption is iperf2 (and ideally mpstat). The CSV parser, pivot generator, and matplotlib renderer are embedded as heredoc Python in the orchestrator. This keeps it one file you can scp and run, no `pip install -e .` ceremony. Each heredoc starts by taking the current directory off `sys.path` (and so do `doctor`'s module probes), so a `glob.py` or `csv.py` in the directory you run the tool from is never imported in place of the standard library's (since 2.8.1); a `PYTHONPATH` you set is still honoured.

### Fail open, not closed, on individual hosts
`set -e` is intentionally **not** set. The orchestrator tracks failures per host and per step, warns about them, and keeps going so one bad host doesn't abort a 100-host run. Each step's success criterion is "did *enough* of it work to make the next step useful," not "did every single host succeed."

### What CPU sampling reveals
The most common surprise on first runs: the heatmap shows a host with low throughput, you assume the network is bad, then `cpu_summary.csv` shows that host pegged at 100% CPU during the test. The throughput number was measuring the CPU, not the fabric. The peak %CPU annotation on the bar chart exists to surface this immediately rather than letting you misread the heatmap.

A second common surprise: `peak_total_pct` is 30% but `peak_softirq_pct` is 100% on core 0. The box-wide CPU looks fine, but RSS is hashing every flow to the same core. This is invisible without per-core data, which is why `mpstat -P ALL` is preferred over the `/proc/stat` fallback; with it, `results-summary`'s "What next" names such a host and its CPU.

<!-- docs:end -->
---

<!-- docs:limitations -->
## Limitations and known gaps

- **No automatic retry on transient SSH failures.** If `start-servers` fails on one host, the orchestrator reports it and moves on (`all` aborts unless `--keep-going` is passed). Re-run the subcommand to pick up stragglers.
- **`sequential-pair` at N=100 takes ~38.5 hours.** The cleanest mode is also the slowest: it runs all `N(N-1)` directed tests one at a time. If you want sequential-pair-quality numbers in less time, the right approach is round-robin tournament scheduling (pack the `N(N-1)` directed edges into ~N-1 rounds where every host sends at most one flow and receives at most one per round). Not implemented; would be moderate complexity.
- **Heatmap above 30 hosts loses the numbers in its cells.** This is by design — they're unreadable at that density — but it means you have to read the colormap or the CSV for exact values.
- **Asymmetric NIC speeds aren't auto-handled.** If half your fleet is 1G and half is 10G, the heatmap colormap is dominated by the 10G hosts and the 1G hosts all look very red. Acceptable for our use case ("uniform fleet"); for a heterogeneous fleet you'd want per-pair expected-bandwidth normalization.
- **No UDP testing.** Fabric stress testing usually wants TCP because that's what real workloads do; if you specifically need UDP loss/jitter measurements, the iperf invocation in the generated run script needs `-u` and the parser needs to read different CSV columns.

> **Resolved**: setup/teardown fan-out is now capped-concurrency parallel SSH (see `--ssh-jobs`).

<!-- docs:end -->
---

<!-- docs:troubleshooting -->
## Troubleshooting

**`check-iperf` says `WRONG_VERSION`.** Some distributions ship `iperf` as a symlink to `iperf3`. Verify with `iperf -v` on the host and install the actual iperf2 package (`apt install iperf` on Debian/Ubuntu, where `iperf` is iperf2 and `iperf3` is iperf3).

**`check-iperf` says `MISSING`.** The host answered and has no `iperf` command on the SSH user's `PATH`. Install iperf2 there (`apt install iperf`, `dnf install iperf`), or check the `PATH` a non-interactive ssh login gets (`ssh HOST 'command -v iperf'`).

**`check-iperf` or `check-servers` says `UNREACHABLE`.** ssh itself failed for that host: the login was refused, there is no route, or it timed out, so nothing about its iperf or its daemon is known. Try `ssh -o BatchMode=yes HOST true` from the orchestrator host (see **SSH key setup**).

**`start-servers` says "iperf -s is not listening on port 5001" and that the port may be taken.** Something else holds the port on that host: its log line says so ("listener bind failed: Address already in use"). It may be an iperf daemon someone started by hand, or one an iperf-orchestrator before 2.13.0 started, which has no pid file. Since 2.13.0 `stop-servers` stops only the daemons `start-servers` started, so stop that one by hand (`pkill -f '^iperf -p 5001 '` on the host), or pick another `--port`.

**`start-servers` says "iperf -s is not listening on port 5001" and names the daemon's log.** The daemon failed for some other reason; the quoted line is the last one it wrote, and the whole of what it wrote is in that log file on the host (`REMOTE_DIR/iperf_daemon_<host>_<port>.log`).

**`start-servers` says "iperf2 is not installed" or "the iperf on this host is iperf3".** Install iperf2 on that host (`check-iperf` names every host that lacks it); iperf3 is a different program, which the tool cannot use.

**`run-tests` finishes but logs are full of "the server is busy" errors.** Confirms an iperf3 instance is still listening on port 5001. `pkill -x iperf3` and re-run `start-servers`.

**One host's row is all NaN in the pivot.** Either it failed to start its iperf2 server, or it failed to run its client script. Check `./results/latest/logs/run_<host>.log` and `./results/latest/iperf_run_<host>_<run-id>.status`.

**Heatmap shows surprisingly low numbers everywhere.** Look at `cpu_summary.csv`. If `peak_total_pct` is near 100%, you're CPU-bound, not network-bound. Possible fixes: bigger hosts, more cores, RSS tuning, or run in `sequential-host` mode to see what each host can do without contention.

**`make-heatmap` errors out with `Missing Python package` (exit 1).** `pip install matplotlib numpy` (or your distro's equivalent). Only the `make-heatmap` step needs these — the other steps work without them. Run `./iperf-orchestrator.sh doctor` to get a single report of every missing local prerequisite plus install hints.

**Every host fails with a password prompt or `Permission denied`.** The orchestrator connects with `BatchMode=yes` and never distributes keys itself. Set up key-based SSH first, e.g. `for h in $(grep -v '^#' servers.txt); do ssh-copy-id "$h"; done`.

**A run aborted halfway and I want to pick up where it left off.** There is no resume: the orchestrator keeps no state, and `all` always starts a fresh run. Every step is a subcommand you can re-run on its own, though. If the tests finished but the analysis did not, `summarize` (or `process`) collects and analyses the latest run, and `--run-id ID` addresses an earlier one. If the failure was one flaky host, re-run with `--keep-going` to barrel past it.

<!-- docs:end -->
---

<!-- docs:file-layout -->
## File layout

### Local: `<script-dir>/results/<run-id>/`

```
results/
  latest -> 2026-05-05_14-22-01    # symlink to most recent run
  2026-05-05_14-22-01/
    .run_start                     # mode=... (and single_server=HOST), written as the run starts
    .run_mode                      # parallel | sequential-host | sequential-pair | rolling,
                                   # written when the run's tests end
    scripts/
      run_<host>_<run-id>.sh       # generated per-host run scripts (not rolling)
    logs/
      orchestrator.log             # everything the orchestrator did this run
      run_<host>.log               # stdout/stderr of each host's run-tests session
                                   # (sequential modes: every round the host sent
                                   #  or received in, each after a line naming it,
                                   #  "=== <time> <senders> -> <receivers> ===")
      rolling_<host>.log           # rolling mode's per-host session instead
    iperf_test_<src>_to_<dst>_<run-id>.log    # raw iperf2 CSV with header
                                              # (_f<N> per flow with --host-flows > 1,
                                              #  _<seq> per probe in rolling mode)
    iperf_run_<host>_<run-id>.status          # per-host status timeline
    cpu_<host>_<run-id>.log                   # mpstat or proc_stat samples
    iperf_results.csv                          # parsed throughput data
    cpu_summary.csv                            # parsed CPU data
    iperf_pivot.txt                            # text pivot
    iperf_heatmap.png                          # heatmap + bar chart
    iperf_overlay.tsv                          # layout-viewer overlay samples
                                               # (export-overlay / --overlay only)
```

### Remote: `$REMOTE_DIR/` (default `/tmp/iperf_orchestrator/`)

```
run_iperf_<host>_<run-id>.sh          # the run script, as distributed
iperf_test_<src>_to_<dst>_<run-id>.log
iperf_run_<host>_<run-id>.status
cpu_<host>_<run-id>.log
```

Hostnames are sanitized: `:`, `/`, `[`, `]`, whitespace are replaced with `_` so bracketed-IPv6 names like `[fe80::1]` produce safe filenames. The unsanitized name is preserved inside file headers (`# pair_a=...`, `# host=...`). On the wire, `ssh` gets an IPv6 address bare and `scp` gets it in brackets, whichever way the server list writes it.

<!-- docs:end -->
---

<!-- docs:completions -->
## Shell completions

Tab-completion stubs for the subcommand and global flags live in `completions/`.
They complete both the installed `iperf-orchestrator` command and
`iperf_orchestrator.sh` (up to 2.13.2 only the script's name, so Tab did
nothing for the installed command):

```bash
# bash
source completions/iperf_orchestrator.bash
# or install system-wide:
sudo cp completions/iperf_orchestrator.bash /etc/bash_completion.d/

# zsh
fpath+=("$PWD/completions")
autoload -Uz compinit && compinit
```

`pip install` does not put these files on your machine: the wheel carries
only the command. They are in the repository's `completions/` directory and
in the source distribution on PyPI, which you can fetch for the version you
have, then use as above from the directory it unpacks:

```bash
v=$(iperf-orchestrator --version | awk 'NR == 1 { print $2 }')
python3 -m pip download --no-deps --no-binary :all: "iperf-orchestrator==$v"
tar -xzf "iperf_orchestrator-$v.tar.gz" "iperf_orchestrator-$v/completions"
cd "iperf_orchestrator-$v"
```

<!-- docs:end -->
---

<!-- docs:tests -->
## Tests

The repository ships an extensive bash-based test suite under `tests/` covering pair assignment, parallel fan-out, the generated remote run-script, all parsers, the run-tests modes, the `doctor` command, the `--keep-going` semantics on `all`, and a long tail of edge cases.

```bash
./tests/run_tests.sh                           # everything
./tests/test_pair_assignment.sh                # one suite
```

<!-- docs:end -->
---

<!-- docs:documentation -->
## Documentation

The rendered documentation lives at
[iperf-orchestrator.readthedocs.io](https://iperf-orchestrator.readthedocs.io/en/latest/)
and is rebuilt by Read the Docs on every push to `main` (configuration in
`.readthedocs.yaml`).

The site has no prose of its own. Every page pulls its body straight out of
this README with a MyST `include` directive, sliced on the invisible
`<!-- docs:* -->` HTML comments that sit above each section, so there is one
copy of the text and the site cannot drift from the repository. `CHANGELOG.md`
and `PUBLISHING.md` are included whole.

To build it locally:

```bash
pip install -r docs/requirements.txt
python -m sphinx -b html -W docs docs/_build/html
```

`-W` matches the `fail_on_warning: true` that Read the Docs and CI both use.
When you add a section to this README, give it a `<!-- docs:slug -->` marker
and include the slice from a page under `docs/` — `tests/test_docs_sources.sh`
fails if you forget, and the docs build fails if a marker an include names
goes missing.

<!-- docs:end -->
---

<!-- docs:utility-scripts -->
## Utility scripts

`merge.sh` bundles a directory tree into a single text file and `split.sh`
expands it again — handy for moving the tree through a channel that only
carries plain text.

**They no longer live here.** The canonical copies are in
[shared_tools](https://github.com/MartinGallagher-code/shared_tools), under
`scripts/`. This repository used to carry its own pair, which is how the two
copies that once existed drifted apart in the first place — one repository's
copy gained features the others never saw. Use the shared ones:

```bash
git clone https://github.com/MartinGallagher-code/shared_tools
shared_tools/scripts/merge.sh bundle.txt some/dir   # bundle a tree
shared_tools/scripts/split.sh bundle.txt restored/  # expand it
```

When a transport caps the size of a single file, `-m` keeps every part under
a limit:

```bash
merge.sh -m 390K bundle.txt some/dir   # bundle-part1-of-N.txt, ...
split.sh bundle-part1-of-3.txt out/    # expand the parts in any order
```

> **Note:** the copy that used to live here took `-n PARTS` and produced
> `bundle.part1of2.txt`. The canonical version takes `-m SIZE` instead and
> names parts `bundle-part1-of-N.txt`. A size limit is the more useful knob,
> because the constraint is nearly always "the upload is refused above N
> bytes" rather than a part count — but any script or muscle memory using
> `-n` needs updating.

Parts are cut on entry boundaries, so no file is ever chopped in half and
each part is a complete, independently valid bundle with its own header and
checksums.

The bundle format inlines text files verbatim and base64-encodes binaries
(and any text file whose content would collide with the section markers).
Permissions, symlinks, empty directories and missing trailing newlines are
preserved; every file carries a sha256 that `split.sh` verifies on expansion,
and the header entry count catches a bundle truncated mid-transfer.
`split.sh` refuses bundles containing absolute or `..` paths and never passes
bundle-controlled strings to a shell.

`bundle.txt` is generated, not committed — rebuild it whenever you need one.

<!-- docs:end -->
---

<!-- docs:contributing -->
## Contributing

Contributions are welcome. So that they can be offered under both the
project's licence and commercial licences, each pull request needs its
author's agreement to the
[contributor licence agreement](https://github.com/MartinGallagher-code/iperf_orchestrator/blob/main/CLA.md);
you keep the copyright in your work.
[CONTRIBUTING.md](https://github.com/MartinGallagher-code/iperf_orchestrator/blob/main/CONTRIBUTING.md)
says how.

<!-- docs:end -->
---

<!-- docs:license -->
## License

Copyright (C) 2026 Martin J. Gallagher

This program is free software: you can redistribute it and/or modify it under
the terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with
this program. If not, see <https://www.gnu.org/licenses/>.

Full text: the `LICENSE` file at the repository root, or
<https://www.gnu.org/licenses/gpl-3.0.html> — SPDX identifier
`GPL-3.0-or-later`. This repository follows the
[REUSE Specification](https://reuse.software/): source files carry SPDX
copyright and licence headers, and the licence text lives in `LICENSES/`.

Contributions are welcome and, by submitting them, you agree that they will be
licensed under the same GPL-3.0-or-later terms.
