# Changelog

All notable changes to this project are documented here. The format is based
on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [3.6.5] - 2026-12-30

The README describes `--bind` as it has worked since 3.6.4 (shared_tools
ticket IO-081).

### Fixed

- **The README still called a `--bind` pattern a regular expression**, and
  said to match an interface whose name holds `any` with `'an[y]'`, which has
  matched nothing since 3.6.4. A pattern is plain text: give more of the name,
  or part of the address.

## [3.6.4] - 2026-12-23

Three small faults (shared_tools ticket IO-080).

### Fixed

- **`--bind` and `--server-bind` match their pattern as it stands.** The help
  calls it a substring, but it went to `grep` as a regular expression, so
  the dots of `10.0.0` matched any character and could pick another
  interface. A pattern written as a regular expression (`eth[01]`) no longer
  matches; name the part the interfaces share, such as `eth`.
- **README asks for bash 4.2**, which the script needs (`declare -g`), not
  bash 4.
- **The bash and zsh completions offer `process`.**

## [3.6.3] - 2026-12-23

`run` and `all` no longer delete logs they could not collect (shared_tools
ticket IO-079).

### Fixed

- **A host whose results could not be collected keeps them.** `run` and
  `all` end by deleting `REMOTE_DIR` on every host, and did so even where
  `collect-results` had just failed (a failed scp, a full disk here), so the
  only copy of that host's logs went. Now that host's directory is kept, and
  so is one that hosts share; `cleanup` counts as failed there, the run
  still exits 1, and its report says how to fetch the logs (`--run-id ID
  process`) and remove them after (`clean --yes`). `cleanup` and `clean`
  themselves are unchanged.
- **`collect-results` no longer calls a failure "nothing to collect".** A
  host whose `tar` failed or is missing, whose disk had no room for the
  tarball, or whose `REMOTE_DIR` was refused by the ownership checks was
  reported as empty and counted as a success. It now fails, with the host's
  own message, and `collect-results` exits 1. A host that holds none of the
  run's files is still no failure.
- **Logs that could not be unpacked here are not deleted from the host.** The
  tarball was removed on both sides whether or not its files had come out
  whole. Both copies now stay, and the host counts as failed.

## [3.6.2] - 2026-12-17

Docs only; the tool is unchanged (shared_tools ticket ST-049).

### Changed

- **`CLAUDE.md` no longer links the owner's ticket board.** The board is
  private, and only public things are linked from this repository; the
  line that linked it now says so instead.

## [3.6.1] - 2026-12-15

Docs only; the tool is unchanged (shared_tools ticket IO-076).

### Added

- **A contributor licence agreement.** iperf-orchestrator is
  GPL-3.0-or-later and may also be offered under commercial licences, so
  every pull request now needs its author's agreement to `CLA.md`, which
  lets a contribution be offered both ways; contributors keep their
  copyright. `CLA.md` is shared_tools' `templates/CLA.md`, unchanged. A new
  `CONTRIBUTING.md` says how to agree, and how a change is made here; a
  pull request template carries the line that agrees; README has a
  *Contributing* section (on the docs site's *Development* page). The sdist
  ships `CLA.md` and `CONTRIBUTING.md` beside `LICENSE` and the README.

## [3.6.0] - 2026-12-15

A run's daemons, interrupts, report and exit status, fixed (shared_tools
tickets IO-024, IO-041, IO-042, IO-045, IO-046 and IO-077, found while
writing the book on iperf-orchestrator). **These change what worked
before**, as a major version would; they come as 3.6.0 because 3.0.0, the
first major version of this series, has not been published: `run` and
`all` exit 1 when a step failed on any host, where `--keep-going` (and,
for a host's part of the round or a step of the analysis, even without
it) let them exit 0; and `process` and `summarize` exit 1 when one of
their steps failed. Also: `run` and `all` stop the daemons when they stop
at a failed step, Ctrl-C protects `start` from its first step, the round
opens its ssh sessions at most `--ssh-jobs` at a time, and `run-tests`
runs the run `create-scripts` staged.

### Changed

- **`run` and `all` exit 1 when a step failed, and their last line names
  each step and its hosts** (IO-045). With `--keep-going` they went on
  past a failed step and exited 0, so a script or CI job could not tell a
  clean run from one that lost hosts. They still go on, but exit 1 at the
  end, after the report, and the last line says what failed, e.g.
  `WARN: run: 2 step(s) failed: start-servers (node06); cleanup (node06)`.
  Without `--keep-going`, a failed stop-servers or cleanup no longer
  stops the run before its report (it prints the pivot and summary, then
  exits 1), and a failed step of the analysis, which the run passed over,
  now counts. Up to the round, a failed step still stops the run, as
  before.
  Exit 0 now means every step succeeded on every host. What exited 0 and
  now exits 1:
  - `run --keep-going` / `all --keep-going` when start-servers,
    distribute-scripts, a host's part of the round, collect-results,
    stop-servers or cleanup failed on a host, or doctor failed;
  - `run` / `all` without `--keep-going` when a host's part of the round
    ended in an error, collect-results failed on a host, or parse-csv,
    parse-cpu, make-pivot or make-heatmap failed (`run` exited with
    results-summary's status, `all` with 0).
  `run-tests`' own exit status is unchanged. `--help-advanced` and
  README ("Exit status", `--keep-going`) say so.
- **`process` and `summarize` exit 1 when one of their steps failed**
  (IO-077). `process` ran collect-results, parse-csv, parse-cpu,
  make-pivot and make-heatmap without looking at their statuses, and
  ended on a test that is true without `--overlay`, so it exited 0 when a
  host was never collected from or make-heatmap failed for want of numpy
  (with `--overlay`, it took export-overlay's status). `summarize` took
  results-summary's. Every step still runs whatever an earlier one did;
  each failure is recorded, and the last line names them
  (`WARN: process: 1 step(s) failed: make-heatmap`). What exited 0 and
  now exits 1:
  - `process` when collect-results failed on a host, or parse-csv,
    parse-cpu, make-pivot or make-heatmap failed (with `--overlay`: when
    one of those failed and export-overlay did not);
  - `summarize` when one of those failed and results-summary did not.
  A step that cannot go on at all (make-pivot with no CSV) still stops
  them, as before. README ("Exit status") says so.
- **`run-tests` runs the run `create-scripts` staged** (IO-046). Without
  `--run-id` it always started a new run, so `create-scripts`,
  `distribute-scripts`, `run-tests` made two runs: one with scripts and
  nothing else, whose scripts stayed on every host until cleaned, and the
  one that ran. When `latest` names a run with run scripts whose round has
  not begun, `run-tests` (and `start`, which calls it) now runs that run,
  logging `Run ID: <id> (staged by create-scripts)`, and still writes and
  copies its scripts again with its own settings. After a round, or with
  `--run-id`, it works as before. `--help-advanced` and README say so.

### Fixed

- **`run` and `all` stop the daemons when they stop at a failed step**
  (IO-024). A step that ended the run with an error (a gate without
  `--keep-going`, a host the bind check could not resolve, a step of the
  analysis that could not go on) left the iperf daemons running on every
  host until someone ran `stop`. From start-servers until stop-servers has
  run, such an exit now stops this run and its daemons first, and keeps
  its exit status; the files on the hosts stay.
  `--single-server` with another mode, or naming a host not in the list,
  is refused by `run`, `all` and `start` before any host is contacted
  (it was found after the daemons were up). `start` still leaves its
  daemons running when it stops, and now says so in its error.
- **Ctrl-C protects `start` from its first step, and a second Ctrl-C does
  not cut the stop short** (IO-041). `start` installed its handler only
  when the round began, so a Ctrl-C or SIGTERM while it was starting the
  daemons ended it (143) with the ones already up left running; it now
  stops them and exits 130. Once the stop has begun, a second Ctrl-C or
  SIGTERM no longer kills it halfway: it says the stop is still going
  (and that `kill -9` ends it at once, leaving the rest running) and
  finishes it. README says so.
- **The round opens its ssh sessions at most `--ssh-jobs` at a time**
  (IO-042). A `parallel` round, an all-to-one round (`--single-server`)
  and `rolling` mode opened a session to every host at the same moment,
  whatever `--ssh-jobs` said, so a jump host's sshd refused the logins
  beyond its `MaxStartups` and those hosts lost their tests. A session now
  opens only while fewer than `--ssh-jobs` are still logging in (each
  first prints `iperf-orchestrator: session open`, which starts its
  `logs/run_<host>.log`); all stay open together during the round. The
  hosts still start together at the scheduled moment when `--start-delay`
  covers the opening; when it did not, the round warns, naming
  `--start-delay`. The sessions that start the receiving hosts' sampling
  in the sequential modes go through the same limit, and a host whose part
  of the round failed is named rightly when the receivers' sessions are in
  the round too. The help, the settings table, the `--ssh-jobs` section
  and "How it works" say so.

## [3.5.0] - 2026-12-15

The run script in the sequential and rolling modes, and `status`, fixed
(shared_tools tickets IO-054, IO-055, IO-061, IO-073, IO-074 and IO-078,
found while writing the book on iperf-orchestrator): the sequential modes
keep every round's CPU samples and run log and sample the receiving hosts
too, `status` reads right for `sequential-pair`, `--single-server` and
`rolling`, a rolling run starts no probe after `--total-time`, and a run
started in the same second as another gets a directory of its own.

### Added

- **The sequential modes sample the receiving hosts' CPU** (IO-055). A
  host's CPU was sampled only while its own run script ran, and in
  `sequential-host` and `sequential-pair` only the round's sender runs it,
  so no host was sampled while it received: a receive-side fault (every
  receive interrupt on one core) never showed in these runs' CPU table,
  and a `--single-server` target had no CPU log at all. Each host that
  only receives in a round (the target, or each host the sender sends to)
  now runs its run script as `<script> <start> '' receive`: it starts no
  client, leaves the status file to its own rounds, and samples its CPU
  for the same `DURATION + 4` seconds as the sender. That is one more ssh
  session per receiver in each round; no round takes longer. README's CPU
  sampling section has a table of which hosts are sampled, and when, in
  each mode.

### Fixed

- **Every `sequential-pair` round's CPU samples and run log are kept**
  (IO-054). A host's run script runs once per round, and each round
  replaced its `cpu_<host>_<run-id>.log` and its `logs/run_<host>.log`, so
  `cpu_summary.csv` described its last test only and a `[FAIL]` line from
  an earlier round was lost. Each round now adds its samples to the CPU
  log, and its session to the run log under a line naming the round
  (`=== <time> <senders> -> <receivers> ===`); `distribute-scripts` removes
  the run's CPU logs by name, so a re-run of a run id starts afresh.
  `parse-cpu` reads every mpstat run in a log (it stopped at the first
  `Average:`), and the `/proc/stat` fallback takes deltas within each
  sampling run, never across the gap between two.
- **`status` reads `sequential-pair` and `--single-server` runs right**
  (IO-074). It read every run as `parallel`, so a `sequential-pair` host
  read `DONE 1/2 tests` between its rounds, a `--single-server` sender
  `DONE 1/2 tests` after its one test, and the target `NOT-STARTED`
  throughout. `run-tests` now records the run's mode (and target) in
  `.run_start` in the run directory as it starts; a `sequential-pair`
  host between its rounds shows `WAITING n/N tests (between its rounds)`,
  a sender owes `--host-flows` tests, and the target shows `TARGET
  receiving from K host(s)` (`received` once the run has ended). A run
  with no `.run_start` (an earlier version's) is read as `parallel`, as
  before.
- **`status` shows a finished `rolling` run as `DONE`** (IO-061). The
  rolling loop wrote no status file, so each host read `RUNNING n tests
  so far` until its work directory was removed, long after the run. The
  loop now writes `START` and `DONE` lines as the run scripts do, and a
  rolling host shows `RUNNING n tests so far`, then `DONE n tests`, with
  no `/N`.
- **A `rolling` host starts no probe after `--total-time`** (IO-073). The
  loop looked at the clock before waiting for a free slot, not after, so
  each host could start one more probe after the window had closed, and
  the CPU sampler, which ran for exactly `--total-time`, missed the
  probes at the end. The loop now looks again after the wait, a run lasts
  at most `--total-time` plus the probes in flight at its end, and each
  host's sampler runs until its last probe has finished. The start line
  no longer calls the hosts' loops "probes". A short rolling run starts
  fewer probes than before.
- **Two runs started in the same second get a directory each** (IO-078).
  A write-side command with no `--run-id` named its run after the clock,
  to the second, and made the directory with `mkdir -p`, so a second
  command in the same second (or straight after one that failed part
  way) wrote into the first's run and `latest` pointed at the mix. The
  run now takes the first free name of `<timestamp>`, `<timestamp>_2`,
  `_3`, ..., claimed atomically, so two commands started together cannot
  both have one. An explicit `--run-id` or `IPERF_RUN_ID` names its run as
  before. A `--dry-run` claims no name: it still creates nothing under the
  results directory (3.1.0).

### Tests

- `tests/test_parse_cpu.sh` (IO-054): a log holding two mpstat runs, and
  two `/proc/stat` runs, is read whole, never taking a delta across the gap;
  `tests/test_run_tests_modes.sh` keeps every `sequential-pair` round's
  run-log lines, and `tests/test_distribute_scripts.sh` checks this run's
  CPU logs are removed by name.
- Two sandbox tests (IO-055): a receive-only host's CPU is sampled in the
  sequential modes and in `--single-server`; the dispatch counts in
  `tests/test_run_tests_modes.sh` count senders and receivers apart.
- `tests/test_status_progress_and_hints.sh` (IO-074, IO-061): `WAITING`
  between a `sequential-pair` host's rounds, the `--single-server` target's
  `TARGET` line and its senders' expected counts, and a rolling host's
  `RUNNING n tests so far` then `DONE n tests`.
- Two sandbox tests (IO-073): no probe starts after `--total-time`, one
  probe log per host in the ticket's case, and the sampler runs until the
  last probe has finished.
- `tests/test_path_flags.sh` (IO-078): two runs in the same second (a
  stand-in `date`) get `<ts>` and `<ts>_2`, with `latest` and `status`
  naming the second; four `create-scripts` started at once get a directory
  each; an existing explicit run id is used as is; and a `--dry-run` with no
  run id creates nothing under the results directory.
- Two IO-001 mutation records in `tests/test_adversarial_mutations.sh`
  follow the lines they cover.

## [3.4.0] - 2026-12-15

`--bind` and `--server-bind`, fixed (shared_tools tickets IO-033, IO-039
and IO-040, found while writing the book on iperf-orchestrator):
`--server-bind any` keeps the daemons on every address while `--bind`
binds the clients, clients dial the address a peer's daemon listens on
when `--server-bind` has a pattern of its own, and `gen` writes
`server_bind=` only as it was given.

### Added

- **`--server-bind any` keeps the daemons on every address while `--bind`
  binds the clients** (IO-033). With `--bind` set and `--server-bind` not
  given, the daemons follow `--bind` and listen only on the data-plane
  address. The script's comment said `--server-bind=''` opts out, but an
  empty value is exactly what gets filled in, `IPERF_SERVER_BIND=` the
  same, a flag cannot be given an empty value and the plan reader skips an
  empty key, so there was no way to do it. `--server-bind any`,
  `IPERF_SERVER_BIND=any` and `server_bind=any` in the plan now start each
  daemon as `iperf -p PORT -s`, with no `-B`, and the clients still bind
  and dial as `--bind` says. `any` is never matched as a pattern (match an
  interface whose name holds it with `'an[y]'`). Without it, `--server-bind`
  follows `--bind` as before. README, `--help-advanced` and the script's
  comment say so.

### Fixed

- **With `--server-bind` given a pattern of its own, the clients dial the
  address the peer's daemon listens on** (IO-039). Each daemon listened on
  the address its host's `--server-bind` pattern found, but every client
  dialled the address the `--bind` pattern found on the peer, so with two
  patterns every connection was refused, every row of `iperf_results.csv`
  was `NO_SUMMARY` and the run exited 1. The up-front resolution, before
  `create-scripts` and before `rolling`, now gives each client the peer's
  `--server-bind` address to dial, while the source is still bound with
  `--bind`; `conn_ip=` in each test log records it. When the two patterns
  differ, both are checked on every host, and one that matches nothing
  stops the run before any test, naming the hosts and the flag. With
  `--server-bind` following `--bind`, or `any`, nothing changes.
  `--server-bind` alone, without `--bind`, now has the clients dial that
  address too (they dialled the login address, which worked only when the
  two were the same). README and `--help-advanced` say what is dialled.
- **`gen` writes `server_bind=` only as it was given** (IO-040).
  `--server-bind` follows `--bind` when not given, and that copy was made
  before `gen` wrote the plan, so `gen --bind ens2f1` wrote
  `server_bind=ens2f1` as if it had been asked for; a later `--bind`, or
  `bind=` edited in the plan, then moved the clients and left the daemons
  on the old pattern. `gen` now writes `--server-bind` as the flag, the
  variable or the plan gave it, and leaves `server_bind=` empty when it
  only followed `--bind`. A plan an earlier `gen --bind` wrote keeps its
  `server_bind=` when `gen` runs again; README says to empty it by hand to
  have the daemons follow `bind=` again.

### Tests

- `tests/test_own_daemons.sh` (IO-033, on the sandbox ssh): with
  `--bind eth0 --server-bind any`, `check-servers` shows each daemon as
  `iperf -p 5001 -s` and the clients still bind and dial the eth0
  addresses; with `--bind eth0` alone the daemons have `-B` and their eth0
  address; `server_bind=any` in a plan and `IPERF_SERVER_BIND=any` give
  the same (both tests fail on 2.14.0).
- `tests/test_own_daemons.sh` (IO-039): with `--bind mlx5 --server-bind
  eth0`, each run script's `TARGET_CONN_IPS`, the clients' `iperf -c`
  (parallel and rolling), and the test log's `conn_ip=` are the peer's
  eth0 address, the source is bound to the host's own mlx5_0 address, and
  the pivot's "Source bindings" shows it (fails on 2.14.0); with a host that
  has no eth0, `run-tests parallel`, `run-tests rolling` and
  `run --keep-going` stop before any test naming `--server-bind 'eth0'` and
  the host (fails on 2.14.0), `run` stops at that host's `start-servers`,
  and an unmatched `--bind` stops `run-tests` the same way. The sandbox's
  `ip` stand-in (`tests/test_helper.bash`) now gives eth0, bond0 and
  mlx5_0 addresses of their own.
- `tests/test_plan_and_verbs.sh` (IO-040): `gen --bind eth1` writes
  `# bind=eth1 server_bind=`, and with that plan `--bind eth2` (or `bind=`
  edited to eth3) shows `IPERF_SERVER_BIND=eth2` (eth3) (fails on 2.14.0);
  `gen --bind eth1 --server-bind` eth0, eth1 or any writes it as given;
  `gen` over a plan with `server_bind=eth1` keeps it.
- 4 new records in `tests/test_own_daemons_mutations.sh`; the record for
  `test_server_bind_quote_reaches_host_literally` in
  `tests/test_adversarial_mutations.sh` moves with the line it reverts.

## [3.3.0] - 2026-12-15

Command-line handling and the values checked at startup, fixed (shared_tools
tickets IO-023, IO-031, IO-032, IO-034, IO-035, IO-037, IO-038 and IO-066,
found while writing the book on iperf-orchestrator). **These change what
worked before**, as a major version would; they come as 3.3.0 because
3.0.0, the first major version of this series, has not been published:
commands now refuse what 2.13.2 accepted and ran. A word a command does
not take (`stop-servers node03` stopped every daemon) and a second mode to
`run-tests` exit 1; a server list that names a host twice, which only
warned, exits 1; a bad `mode=` exits 1 in `gen`, which wrote it into the
plan; a `--test-timeout` not longer than the duration exits 2, where the
run exited 0; and a bad `--overlay-*` value exits 2 at startup in any
command (`export-overlay` exited 1). Also: `--help`, `--help-advanced` and
`--version` work after a command, `help`, `help-advanced` and `version` run
whatever the settings hold, and the `run` and `all` banner names
`--keep-going` only when it was given.

### Changed

- **A command refuses arguments it does not take** (IO-035). The commands
  that take none (`stop`, `stop-servers`, `check-iperf`, `make-pivot`,
  `doctor`, `export-overlay` and the rest) dropped any word after them
  unseen and did the whole job: `stop-servers node03` stopped the daemon on
  every host. They now stop with exit status 1 before contacting a host or
  writing a file: `stop-servers: unknown argument: node03 (stop-servers
  takes no arguments)`. `run-tests` takes one mode at most, so
  `run-tests parallel rolling` and `run-tests parallel --for 60` are
  refused too; `run-tests parallel --keep-going` works as before. `help`,
  `help-advanced` and `version` still run whatever follows them.
- **A run mode that is none of the four is refused before any host is
  contacted, naming where it came from** (IO-023). A `mode=paralel` in the
  plan (or `IPERF_MODE`) was copied by `gen` into the plan it wrote,
  refused by `run` and `all` as `cmd_all: unknown argument`, and reached
  by `start` only after every daemon was up. `gen`, `start`, `run`, `all`
  and `run-tests` now stop with exit status 1 before contacting a host:
  `start: unknown mode 'paralel' from IPERF_MODE / mode= in the plan
  ./iperf_plan.conf (expected parallel, sequential-host, sequential-pair or
  rolling)`. A mode on the command line still wins, so `gen parallel`
  writes the plan repaired. A stray word after `run` or `all` names the
  command (`all: unknown argument: foo`), not `cmd_all`.
- **A `--test-timeout` that is not longer than the duration is refused**
  (IO-066). iperf2 prints a test's summary only when its `-t` window ends,
  so `--duration 10 --test-timeout 5` killed every test before it reported:
  every direction came back `NO_SUMMARY` and the run exited 0. It now stops
  before anything runs with exit status 2, naming both settings. `run`
  checks it against the duration `--for N` gives it (outside `rolling`).
  `0` (no limit) and an unset timeout (duration + 30) work as before.
- **The `--overlay-*` values are checked when any command starts** (IO-037).
  `export-overlay` checked the format, run label and map itself, after it
  had logged where it was writing, which in a `run` or `all` is after every
  test; `--overlay-window` was not checked at all (a Python traceback). Now
  `--overlay-window` (a whole number, 0 or more), `--overlay-line-rate` (1
  or more), `--overlay-format` (`tsv` or `ndjson`) and `--overlay-run` (no
  whitespace or `"`) are refused with the other settings, exit status 2,
  before any host is contacted, and so is a `--overlay-map` naming no file
  when an overlay was asked for (`export-overlay`, `--overlay`,
  `IPERF_OVERLAY=1`). `export-overlay` with a bad format or run label now
  exits 2, not 1.
- **A server list that names a host twice, or two entries that would share
  file names, is refused** (IO-038). A host listed twice was only warned
  about, and the run then failed in `create-scripts`; `node:1` and `node_1`
  (both `run_node_1_<run-id>.sh`) wrote over each other's scripts and logs
  unnoticed. Every command that contacts hosts, and `gen`, now stops with
  exit status 1 before contacting one, naming each such entry: `the same
  entry more than once: 'host-a' (2 times)`, `entries that would share
  file names: 'node:1', 'node_1' (both 'node_1' in file names)`.

### Fixed

- **`--help`, `--help-advanced` and `--version` work after a command**
  (IO-031). They were handed to the command: `stop --help` stopped every
  daemon, `start-servers --version` started them, and `run --help` was
  refused as an unknown argument. Before a `--` they now print the help or
  the version, contact no host and exit 0, wherever they are on the line.
  After a `--` they are still the command's own arguments.
- **`help`, `help-advanced` and `version` run whatever the settings hold**
  (IO-034). A number out of range (`--port 70000`, `streams=four` in the
  plan in the current directory) or a `--plan` naming no file stopped them,
  so the help could not be read to fix it, and `IPERF_VERBOSITY=x` printed
  `integer expression expected`. They now run and exit 0; `help-advanced`
  shows the settings as they stand, with a `WARN` line for one every other
  command would refuse and `(not found ...)` beside a missing plan. Every
  other command still refuses them as before (exit 2; a missing named plan
  exit 1).
- **The `run` and `all` banner names `--keep-going` only when it was
  given** (IO-032). `=== Running full pipeline (run-tests mode: parallel,
  --keep-going)  ===` was printed, and kept in the run's
  `orchestrator.log`, on every run, given or not.

### Tests

- `tests/test_help_and_dispatch.sh`: the help flags after a command (`stop
  --help` stops nothing, `start-servers --version` starts nothing, `run
  --help`, `check-servers --help-advanced`; `cleanup -- --help` is still
  the command's), help and version with a bad number, a bad plan value and
  a missing plan, and the commands that take no arguments refusing one
  (IO-031, IO-034, IO-035).
- `tests/test_plan_and_verbs.sh`: a plan with `mode=paralel` stops
  `start` before any daemon, and `run`, `all`, `run-tests` and `gen`
  refuse it naming `mode=`; `gen parallel` repairs it (IO-023).
- `tests/test_cmd_all.sh`: the banner with and without `--keep-going`
  (IO-032).
- `tests/test_value_checks.sh` and its mutations: the overlay values are
  refused at startup and a run with one contacts no host (8 new mutations,
  and one for the values still accepted) (IO-037).
  `tests/test_export_overlay.sh` expects exit 2 for a bad format and run
  label, and checks a window and line rate still work.
- `tests/test_create_scripts.sh`: a `--test-timeout` equal to or shorter
  than the duration is refused (also against `run --for`), `0` and a longer
  one are accepted (IO-066).
- `tests/test_audit_fixes.sh`: a host listed twice and two entries sharing
  file names are refused before any host is contacted (IO-038).
- The tests that probed the number checks through `help` or
  `help-advanced` (`test_audit_fixes.sh`, `test_extreme_values.sh`,
  `test_flag_parsing.sh`, `test_helper_functions.sh`,
  `test_misc_edge_cases.sh`, `test_env_vars.sh`) now probe them through
  `hints`, which still refuses them. `test_plan_announce_mutations.sh`
  follows the announcement's verbosity test, which now discards the
  error of a non-number, and `test_run_tests_modes.sh` the new message for
  an unknown word after `run-tests`.

## [3.2.0] - 2026-12-15

The pivot, the heatmap, `results-summary` and `hints`, fixed (shared_tools
tickets IO-047, IO-050, IO-051, IO-052, IO-053, IO-056, IO-057, IO-058,
IO-060, IO-063 and IO-072, found while writing the book on
iperf-orchestrator). **These change what worked before**, as a major
version would; they come as 3.2.0 because 3.0.0, the first major version
of this series, has not been published: `process` exits 1 where it exited
0 when its Python cannot import numpy or matplotlib, and `make-heatmap`
exits 1 there, not 2; and a script that reads the pivot's "full-mesh"
title, its incoming totals in a sequential or rolling run, or
`results-summary`'s count of measured directions on a `--host-flows` or
rolling run sees other text or numbers. Also: untested cells have a mark
of their own, the pivot's header and totals say what was computed,
`results-summary` counts paths as the pivot does and its hints work on
small runs and on one saturated CPU, and run-time estimates count the CPU
sampler's tail.

### Changed

- **`make-heatmap` exits 1, not 2, when numpy or matplotlib is missing**
  (IO-060), with the same `Missing Python package` message and no PNG: 2 is
  the status of a setting refused at startup, and the command line was
  fine. `process`, which ends with `make-heatmap`, now exits 1 in that case
  too; it exited 0 before (unless `--overlay` was on), because its last
  statement was the `if` around `export-overlay`. It returns
  `make-heatmap`'s and `export-overlay`'s failures, nothing else yet.
  README's "Exit status" says so.
- **The pivot leaves out sums of cells measured at different times**
  (IO-063). Under the grid it added each column up as "Per-host incoming
  bandwidth (total Mbps received)" and every cell as "Fleet aggregate
  bandwidth", whatever the mode, so a `sequential-pair` run reported a host
  receiving about four times what its NIC carries. In `sequential-host`,
  `sequential-pair` and `rolling` both sections are now left out, with a
  line saying why. `parallel`, a run with no recorded mode, and a
  `--single-server` run (recorded as `sequential-host`, but with one target
  column, measured at once) keep them. README ("Pivot reading") says so.
- **`results-summary` counts and ranks paths, as the pivot does, not CSV
  rows** (IO-051). With `--host-flows 2` each path has two rows, so a
  56-path mesh reported 110 "measured directions", centiles of single flows
  (half the pivot's cells) and could list a path twice in "Slowest 5"; a
  `rolling` run counted every probe. It now works out one value per
  directed path by `make-pivot`'s rule (overlapping tests added, tests at
  different times averaged, with the same code), and its count, centiles,
  mean, "Slowest 5" and hints are over those paths. A path with rows but no
  number counts once as errored/missing, like its one `-(N)` pivot cell; a
  row that names no host still counts once, and the hint says where those
  came from. Runs with one row per path are unchanged.

### Fixed

- **Untested pivot and heatmap cells are told apart from the diagonal**
  (IO-047). The pivot printed `-` on the diagonal and in any cell the CSV
  had no row for (a direction a pair grid blanks, a `--single-server` run,
  a short `rolling` run, a log that never came back), and its legend
  explained only the diagonal. Such a cell now reads `n/t` (not tested),
  and the legend names all three marks: `-`, `n/t` and `-(N)`. The heatmap
  draws the diagonal light grey, untested cells white and cells with no
  number (`-(N)`) dark grey, with a key above the grid, and labels them
  with the pivot's marks. Both titles say "full-mesh" only when every
  directed pair of the table's hosts has a row, otherwise "partial mesh:
  5 of 6 directions". The heatmap's title is also stored in the PNG's
  metadata (`Title`). "Not planned" and "planned, but no log came back" are
  not told apart: both are `n/t`. README ("Pivot reading", "Heatmap
  reading") says so.
- **The pivot header states the rule `make-pivot` applies** (IO-050). It
  said each cell was "total bytes (source -> target) * 8 / run wall-time",
  and with more than one row per cell its last line said "(cells reflect
  mean of N samples)", wrong for `--host-flows`, whose flows are added. It
  now says each cell is each test's rate in Mb/s as iperf2 reported it,
  tests on the same path that overlapped in time are added, and tests at
  different times are averaged; the samples line counts the rows behind
  each cell and refers to the header for how they were combined. The cells
  do not change.
- **The pivot's `Hosts:` counts the hosts in its grid** (IO-058), not the
  server list in force (or 0 without one): `make-pivot` draws every host
  the CSV names, and `parse-csv` is the step that filters by the list.
- **The What next hints work on runs of one or two directions** (IO-052).
  With two directions the nearest-rank median is the slower one, so the
  slowest-path hint could never fire on a one-pair run, the very run it
  recommends; with fewer than three directions the slowest is now compared
  with the fastest. The uniform hint ("the fabric is clean") needs at least
  two measured directions and none without a measurement. Runs of three or
  more directions with no failures get the same hints as before.
- **`results-summary` flags a host with one saturated CPU** (IO-053). Its
  CPU hint read only `peak_total_pct` (85% or more), so a host whose
  receive interrupts all land on one CPU (that CPU near 100%, the host
  near 20%) was never named. A host whose `peak_softirq_pct` is 85% or more
  (named with its CPU, `peak_softirq_cpu`) or whose `peak_idle_floor_pct` is
  15% or less now gets a hint of its own, worded "may be", like the
  whole-host one, which is unchanged. A `/proc/stat` host, which has no
  per-core columns, is judged on the whole host only.
- **The heatmap title's duration comes from the run's CSV** (IO-056), the
  `duration_s` most rows have, as in the pivot's header, not from the
  `--duration` in force when the picture is drawn; `duration=?` when no row
  has one.
- **`hints` counts the CPU sampler's 4 seconds in every round** (IO-072).
  Every run script samples the CPU for `--duration` + 4 seconds and waits
  for it, so a round lasts at least that long: 8 hosts in
  `sequential-pair` take at least 13m4s, not the 9m20s `hints` gave. It now
  counts a round as `--duration` + 4 s (plus `--start-delay` for
  `parallel`), shows the round length, and says the figures leave out SSH
  time. The 4 seconds are one value, `CPU_SAMPLE_TAIL`, which the run
  script and `hints` share. README's mode table gives the same sums for 100
  hosts (`parallel` ~44 s, `sequential-host` ~23 min, `sequential-pair`
  ~38 h 30 min).
- **README on the heatmap's labels and `cpu_summary.csv`'s host column**
  (IO-057). The auto-degradation table now gives the axis-label sizes the
  script uses (10 pt to 30 hosts, 8 pt from 31 to 60, 6 pt above); the
  limitations entry says the cells lose their numbers above 30 hosts, not
  ~60; and `host` comes from the log's `# host=` line, from the file name
  only for a log without one. The script is unchanged.

### Tests

- `tests/test_pivot_rendering.sh` (IO-047): hosts a, b and c with no row
  for c -> a print `n/t` there, a legend naming `n/t` and a "partial mesh:
  5 of 6 directions" title; with every pair the title says "full-mesh".
  `test_pivot_missing_data_renders_as_dash`, which counted dashes in an
  untested row, is now `test_pivot_missing_data_renders_as_not_tested`.
- `tests/test_make_pivot_and_heatmap.sh`: the heatmap's title, read from
  the PNG, says "partial mesh" for that CSV (IO-047) and `duration=10s`
  when drawn with `--duration 60`, `duration=?` with no duration (IO-056);
  two flows at once are added under a header without "run wall-time" or
  "mean of N samples" (IO-050); `sequential-pair`, `sequential-host` and
  `rolling` leave out the incoming totals and fleet aggregate, `parallel`
  keeps them, and an all-to-one run keeps its target's total (IO-063);
  `Hosts: 3` with a list of two and with none (IO-058); `make-heatmap` and
  `process` with a Python started with `-S` exit 1 with the message and no
  PNG (IO-060).
- `tests/test_results_summary.sh` (IO-051): two flows at once per path
  give 2 measured directions, 1 errored/missing and a min of 200; three
  probes an hour apart give one direction at their mean; a row naming no
  host still counts; the pivot's, heatmap's and summary's copies of the
  cell rule are the same code.
- `tests/test_status_progress_and_hints.sh`: a pair at 4885 and 13966
  names the slower (IO-052); a pair with one failed direction is not
  called clean (IO-052); one CPU at 97.77% softirq is named with its CPU,
  and a 40% `/proc/stat` host gets no CPU hint (IO-053).
- `tests/test_plan_and_verbs.sh` (IO-072): four hosts give 12 rounds of
  14 s (2m48s) and a 44 s parallel round, and the run script's sampler
  uses the same value.
- `tests/test_docs_sources.sh` (IO-057): README's heatmap table and
  limitations entry name the host counts in the script's `annotate_cells`
  and `heat_fontsize`.
- `tests/test_no_cwd_imports_mutations.sh`: the IO-010 mutations for
  `make-pivot` and `make-heatmap` anchor on their heredocs' new argument
  lines, which no longer pass the host count (IO-058) or the duration
  (IO-056).

## [3.1.0] - 2026-12-15

The host checks, `--verbose` and `--dry-run`, fixed (shared_tools
tickets IO-018 to IO-021, IO-030 and IO-036, found while writing the book
on iperf-orchestrator). **These change what worked before**, as a major
version would; they come as 3.1.0 because 3.0.0, the first major version
of this series, has not been published: `check-iperf` and
`check-servers` exit 1 for a host that is not ready or could not be
asked, where they exited 0, so `all` and `run` stop a step earlier; and
`--verbose`'s trace goes to the error output, not the standard output.
Also: a host that cannot be reached is `UNREACHABLE`, not `MISSING` or
`STOPPED`; `--dry-run` asks no host anything and writes nothing under the
results directory; and `start-servers` says what is wrong with iperf on a
host before it blames the port.

### Changed

- **`check-iperf` and `check-servers` exit 1 when a host is not ready**
  (IO-020). Both exited 0 whatever they found. `check-iperf` now exits 1
  when any host is `UNREACHABLE`, `MISSING` or `WRONG_VERSION`, and
  `check-servers` when it could not ask a host (`UNREACHABLE`, or
  `UNKNOWN`: neither `/proc` nor `ps` there), after printing every host;
  the `WARN` line names them. A missing `mpstat` is not a failure, and
  `RUNNING` and `STOPPED` are answers, not failures. `status` prints the
  same tables and still exits 0. `all` (and so `run`) now stops at
  `check-iperf`, before any daemon is started, instead of a step later at
  `start-servers`; `--keep-going` goes on past it as before.
- **`--verbose` traces on the error output, never in a host's answer**
  (IO-030). The trace of each ssh/scp invocation went to the standard
  output, where the commands that read a host's answer took it in:
  `-v check-servers` said every host was `RUNNING`, `-v check-iperf`
  and `-v status` misreported hosts, and `-v --bind` gave every run
  script the trace as its peers' addresses. The trace now
  goes to the error output (and the run's `orchestrator.log`), so the
  tables and the peer addresses are the same with `-v` as without. In a
  fan-out each host's trace is shown just before that host's lines; in
  `rolling` mode it goes to the host's session log
  (`logs/rolling_<host>.log`). The `DRY-RUN` lines go the same way.

### Fixed

- **`check-iperf` tells a host it cannot reach from one with no iperf**
  (IO-018). A host without iperf was reported `WRONG_VERSION` (the
  shell's "command not found" was read as a version), and a host ssh
  could not reach was reported `MISSING`. It is now `MISSING` only when
  the host answered and has no `iperf` command, and `UNREACHABLE` when
  ssh failed (with `mpstat=?`; mpstat is not probed). An `iperf -v` that
  says nothing is `WRONG_VERSION`. The "iperf2 + mpstat" table of
  `status` follows. README has troubleshooting entries for `MISSING` and
  `UNREACHABLE`.
- **`check-servers` reports a host it could not ask as `UNREACHABLE`,
  not `STOPPED`** (IO-019). An ssh failure was read as "no daemon", so a
  host whose daemon was running but which could not be reached was
  reported `STOPPED`. The Daemons part of `status` follows.
- **`--dry-run` changes nothing here and reports no verdict it did not
  get** (IO-036). The `DRY-RUN` lines were read as the hosts' answers
  (`check-iperf` said `WRONG_VERSION`, `check-servers` `RUNNING`, `clean`
  `CLEAN`), a dry run made a run directory and moved `latest` to it, and
  `--dry-run run` and `--dry-run all` ended with "No CSV" and exit 1.
  Now `check-iperf`, `check-servers`, `status` and `clean` print
  `DRY-RUN  not asked (--dry-run)` for each host, and `clean` says
  nothing was stopped or removed. A command that writes run files makes
  no run directory under `RESULTS_BASE` and leaves `latest` alone: it
  writes them to a directory of its own under `$TMPDIR` and names it.
  With `--bind` no host is asked for its address, so the run scripts
  connect to the login addresses. `--dry-run all` and `--dry-run run`
  print every step's commands, skip the analysis and exit 0.
- **`start-servers` says what is wrong when it cannot start iperf2**
  (IO-021). Every failure got the advice about a taken port, including a
  host with no iperf ("command not found") and one with iperf3 under
  iperf's name. Now a host with no `iperf` command is told "iperf2 is not
  installed", and one whose `iperf -v` says iperf 3 is told it has
  iperf3, before any daemon is started. The port advice (and the note on
  a daemon from before 2.13.0) is given only when the lines this start
  wrote to the daemon's log show a bind failure; any other failure quotes
  this start's last log line and names the log file on the host. README
  has a troubleshooting entry for each case.

### Tests

- `tests/test_check_iperf_classifications.sh`: its shim now runs the
  real probe against a fake `iperf` (or none); new tests for a host with
  no iperf, a silent `iperf -v`, and, on the sandbox, a host without
  iperf and an unreachable host (IO-018). `tests/test_ssh_workflow.sh`
  expects `UNREACHABLE` and exit 1 for an unreachable host (IO-018,
  IO-020).
- `tests/test_own_daemons.sh`: `check-servers` and `status` say
  `UNREACHABLE`, never `STOPPED`, for a host ssh cannot reach (IO-019);
  `start-servers` names a missing iperf, an iperf3, and another failure
  without the port advice, and keeps the advice for a taken port
  (IO-021). `tests/test_own_daemons_mutations.sh`: 5 new mutations.
- `tests/test_exit_codes.sh`: both checks exit 1 for a host not ready or
  not reached, and `all` stops at `check-iperf` (and goes on with
  `--keep-going`); both are in the every-step exit-0 loop (IO-020).
  `tests/test_exit_codes_mutations.sh`: 4 new mutations.
- New `tests/test_verbose_and_dry_run.sh`: `-v` leaves the tables of
  `check-servers`, `check-iperf` and `status`, and the `--bind` peer
  addresses, as they are without it (IO-030); `--dry-run` of `run`,
  `clean`, the checks, `status` and `--bind` leaves `RESULTS_BASE` and
  `latest` alone, says "not asked", and exits 0 (IO-036). Dry runs in
  `test_pair_grid.sh`, `test_plan_and_verbs.sh` and `test_value_checks.sh`
  now run with `TMPDIR` in the test's directory. Every new test fails on
  2.13.2.

## [3.0.0] - 2026-12-15

Settings, the plan file and the installed command, fixed (shared_tools
tickets IO-017, IO-022, IO-025 to IO-029, IO-043, IO-044 and IO-075,
found while writing the book on iperf-orchestrator). **A major version,
because two things that were accepted are now refused or read
differently**: an on/off setting given as anything but 0 or 1
(`IPERF_DRY_RUN=true`, `no_nagle=yes` in the plan) stops with exit 2,
where it ran as if it were 0; and a `#` note in the plan that holds a
`key=value` word among other words no longer sets that key. Also: the
installed `iperf-orchestrator` command no longer overrides the plan's
hosts and `output=`, an empty variable no longer replaces the plan's
value, `gen` keeps a plan's own lines, a plan can set
`allow_shared_remote_dir=`, and the completions work for the installed
command.

### Changed

- **An on/off setting is 0 or 1, and anything else is refused** (IO-028).
  `IPERF_NO_NAGLE`, `IPERF_DRY_RUN`, `IPERF_ALLOW_SHARED_REMOTE_DIR`,
  `IPERF_OVERLAY`, `IPERF_OVERLAY_APPEND`, `IPERF_OVERLAY_REDUCE` and
  `IPERF_OVERLAY_META` (and `no_nagle=`, `allow_shared_remote_dir=` in the
  plan) were compared with `1`, so `IPERF_DRY_RUN=true` ran the real
  thing, and `no_nagle=yes` left Nagle on, with nothing said. A value other
  than `0` or `1` is now refused before anything runs, exit 2, naming the
  variable, flag or plan key: "an on/off setting is 0 or 1 (not yes, true
  or on)". `0`, `1`, unset and empty work as before. The check is one
  helper, `_check_switch`, in `_validate_values`. README ("Values that are
  refused") says so.
- **The plan's settings are read only from settings lines, and the rest is
  reported** (IO-025). Every `key=value` word on any `#` line was read, so
  a note such as `# was port=5202 before the move` set the port, an
  unknown or misspelt key (`# streem=8`) was ignored without a word, and a
  key given twice took whichever the scan met first. Settings now come
  only from a settings line: a `#` line whose every word is `key=value`.
  A known key on a `#` line that holds other words too is not read, and
  says so (`WARN: the plan ./iperf_plan.conf, line 9: port= is not read,
  because the line holds other words too ...`); an unknown key is named
  and ignored; a key given twice takes the later value, naming both lines.
  The warnings go to stderr; nothing is refused. Plans written by `gen`
  load as before, without a warning. README ("The plan file") says so.

### Added

- **`allow_shared_remote_dir=` in the plan** (IO-029). The one switch with
  no plan key: a shared-FS fleet had to repeat
  `--allow-shared-remote-dir` (or the variable) on every command, and a
  `stop-servers` without it refused the host's directory and left its
  daemon running.
  `allow_shared_remote_dir=1` in the plan now does the same; a flag or
  variable still wins, `gen` writes the key when it is set, and the
  "Using the plan ..." line names it. README ("Shared-FS safety", "The
  plan file") and `--help-advanced` say so.

### Fixed

- **The installed command's defaults lose to the plan** (IO-017). The pip
  wrapper (`iperf-orchestrator`) set `RESULTS_BASE` and `IPERF_SERVERS` to
  `./results` and `./servers.txt` before running the script, which took
  them for the user's own choice: a plan's `output=` and its host lines
  were ignored: `output=` never took effect, and a plan named with
  `--plan` or `IPERF_PLAN` in a directory that also held a `servers.txt`
  was run on the hosts in `servers.txt`. The wrapper now hands
  the script those defaults as `IPERF_ORCH_DEFAULT_RESULTS_BASE` and
  `IPERF_ORCH_DEFAULT_SERVERS`, which it uses only where neither a flag, a
  variable nor the plan says otherwise. The installed command and the
  script now pick the same hosts and results directory. README
  ("Installation") says so.
- **A number refused from the plan names the plan's key and file** (IO-022).
  `port=70000` in the plan was refused as "IPERF_PORT / --port must be <=
  65535", naming neither the plan nor the key, though no flag or variable
  had been given. The refusals for `port=`, `duration=`, `streams=`,
  `host_flows=`, `total_time=`, `start_delay=` and `ssh_jobs=` now add
  ` / port= in the plan ./iperf_plan.conf` when the value came from the
  plan; one from a flag or variable reads as before.
- **Re-running `gen` keeps the plan's comments, hosts and hand-added keys**
  (IO-026). `gen` on an existing plan wrote it afresh: its comments, the
  hosts it held (its own server list), a grid's blanked cells, and
  `ssh_jobs=`, `start_delay=` and `output=` added by hand, were all lost,
  without a word. Re-run on the plan that holds its own hosts, `gen` now
  rewrites only the settings lines, in place, and keeps every other line
  as it was (`gen: rewriting the settings lines of ./iperf_plan.conf ...;
  its other lines are kept`); `--grid` on a plain plan turns its host
  lines into the grid there. `ssh_jobs=`, `start_delay=`, `output=` and
  `allow_shared_remote_dir=` are written when the plan, a variable or a
  flag set them. With `--servers` the plan is still written afresh, and a
  `WARN` names what it did not carry over: each comment line, each
  unknown key, and the number of host lines replaced. README ("The plan
  file") and `--help-advanced` (`gen`) say so.
- **An empty variable no longer replaces the plan's value with the
  default** (IO-027). `IPERF_PORT=` (set but empty, as a wrapper script
  or `env` file often leaves it) made the plan's `port=` lose, and the
  built-in default was used. An empty variable now counts as unset, so the
  plan's value is used and the "Using the plan ..." line names it.
  `IPERF_BANDWIDTH=`, `IPERF_LENGTH=`, `IPERF_WINDOW=`, `IPERF_MSS=`,
  `IPERF_BIND=` and `IPERF_SERVER_BIND=` still clear the plan's value, as
  README documents. README ("The plan file") says so.
- **A flag that gives the plan's own value is not credited to the plan**
  (IO-044). The "Using the plan ... (remote_dir=, ssh_user= and the host
  list from the plan ...)" line credited the plan with any of these whose
  value matched the plan's, so `--ssh-user alice` with `ssh_user=alice`
  in the plan was named as coming from the plan, as were `--remote-dir`
  and `--servers` naming the plan's own value. Those flags (and
  `--ssh-jobs`, `--start-delay`, `--output`, `--allow-shared-remote-dir`)
  are now recorded as given, and the line names only what the plan
  supplied. README ("The plan file") says so.
- **The installed command restores SIGPIPE before it runs the script**
  (IO-043). Python starts with SIGPIPE (and SIGXFSZ) ignored, and the
  wrapper exec'd bash so, so `iperf-orchestrator create-scripts | head`
  or `hints | head -n 1` printed `write error: Broken pipe` lines, one for
  each line written after the reader left. Both are set back to their
  default action just before the exec; run directly, the script was never
  affected.
- **The shell completions answer for `iperf-orchestrator` too** (IO-075).
  They were registered only for `iperf_orchestrator.sh`, so the installed
  command completed nothing. `completions/iperf_orchestrator.bash` now
  registers both names, and `completions/_iperf_orchestrator` names both
  on its `#compdef` line. The wheel still does not install them; README
  ("Shell completions") says how to take them from the sdist
  (`pip download --no-binary :all: --no-deps iperf-orchestrator` and
  `tar`).

### Tests

- `tests/test_cli_wrapper.sh` (new): runs the installed command
  (`python3 -m iperf_orchestrator`, the same `cli.main`). A plan named by
  `--plan`, by `IPERF_PLAN` and found in the current directory keeps its
  hosts and `output=`; without a plan the defaults are `./results` and
  `./servers.txt`; flags and variables still beat the plan; the command
  and the script agree on three flag sets (IO-017). A reader that has
  gone, `hints | head -n 1` and `check-servers | head -n 1` print no
  "Broken pipe"; `cli.main` hands `os.execvpe` SIGPIPE and SIGXFSZ at
  `SIG_DFL` (IO-043).
- `tests/test_value_checks.sh`: a number from the plan names the key and
  file, one from a flag does not (IO-022); `no_nagle=yes`,
  `IPERF_DRY_RUN=true` and `on` for each of the other five on/off settings
  are refused with exit 2, `gen` writes no plan with such a value, and
  `0` and `1` work as before (IO-028). 4 new records in `tests/test_value_checks_mutations.sh`.
- `tests/test_plan_and_verbs.sh`: an unknown key, a note holding a
  setting, a key given twice, and plans from every `gen` form loading
  without a warning (IO-025); a hand-edited plan re-run through `gen`
  keeps its comments, hosts, grid cells and hand-added keys, `--servers`
  names what it drops, and the optional keys are written only when set
  (IO-026); an empty variable leaves the plan's value, an empty
  `IPERF_BANDWIDTH` still clears it (IO-027).
  `tests/test_cli_completeness.sh`'s README plan-key check reads the
  keys from the new `_plan_key_var` table (IO-025).
- `tests/test_plan_announce.sh`: empty variables leave the plan named
  (IO-027); `allow_shared_remote_dir=` from the plan is named (IO-029); a
  flag with the plan's value is not attributed to the plan (IO-044). In
  `tests/test_plan_announce_mutations.sh` 3 new records, and the record
  for `test_a_flag_is_not_attributed_to_the_plan` now undoes the new
  check. `tests/test_own_daemons.sh`: a plan carrying
  `allow_shared_remote_dir=1` relaxes the shared-FS check on the sandbox
  ssh, with a record in `tests/test_own_daemons_mutations.sh` (IO-029).
- `tests/test_cli_completeness.sh`: the bash completion registers
  `iperf-orchestrator`, and the zsh one names it on its `#compdef` line
  (IO-075).

## [2.15.0] - 2026-12-15

The results CSV, the CPU summary and what collect-results fetches, fixed
(shared_tools tickets IO-048, IO-049, IO-059, IO-062, IO-064 and IO-065,
found while writing the book on iperf-orchestrator): the CSVs have LF line
endings, failure rows keep the test's header fields, a test the timeout
killed says so, rows a host list leaves out are counted and named, a CPU
log's host is read without its run id, and each host's daemon log comes
back with the results.

### Added

- **`collect-results` brings back each host's iperf daemon log** (IO-062).
  It looked for an `iperf_server_<host>_<run-id>.log` that nothing writes,
  and its `-v` line said "N client logs + server log + status" whatever
  came back, while the daemon's own output, `iperf_daemon_<host>_<port>.log`
  in `REMOTE_DIR`, was never fetched. It now comes back into the run
  directory, whole and under its own name (it is per host and port, and
  every daemon started on that port appends to it, so it holds earlier
  runs' lines too), for the port in force. A host's tarball still yields
  only that host's own daemon log, status and CPU files. The `-v` line
  names what came back: `2 client logs, daemon log, CPU log, status`.
  `cleanup` still counts `iperf_server_*.log` as the tool's own. README
  says so.

### Fixed

- **`parse-csv` keeps `NO_HEADER` and `READ_ERROR` rows under a host list,
  and says truly what the list dropped** (IO-048). With a server list or
  plan in force it kept only rows whose two hosts were both in it, so a
  log emptied by a full disk, or one that could not be read, vanished from
  the CSV and from `results-summary`'s failure count, and the message
  blamed the list: "Filtered 1 row(s) for hosts not in current
  servers.txt", whichever list it was. Those rows are now kept. Rows the
  list does drop are reported with their hosts and the list:
  `Left out 14 row(s) for host(s) not in the plan (./iperf_plan.conf):
  node05`. The `Wrote` line counts every log read and the rows left out
  (`Wrote 42 rows (41 OK, 14 left out) from 56 log files ...`), and a list
  that leaves no row says so instead of "No log files found" (still exit
  1, nothing written). `parse-cpu`'s filter message says the same.
  `make-pivot` and `make-heatmap` skip a row that names no source or
  target, which drew a host with an empty name, a blank row and a blank
  column. README's output schema describes the filter.
- **A failed test's row keeps its log header's fields** (IO-049). A
  `NO_SUMMARY` row (a refused, timed-out or cut-short test) had empty
  `duration_s`, `parallel_streams`, `bind_iface`, `bind_ip` and
  `test_start`, and a `DIRECTION_MISSING` row had no `test_start`, though
  the log's header holds them all. Both now carry them, as an `OK` row
  does; `NO_HEADER` and `READ_ERROR` rows have no header and are
  unchanged. So `export-overlay --overlay-window N` now leaves out failures
  that started before the window, as it does measured tests: before, every
  failed probe of a long rolling run counted inside the window. README's
  output schema and `--overlay-window` section say so.
- **`iperf_results.csv` and `cpu_summary.csv` end their lines with LF, not
  CRLF** (IO-059). Python's `csv` default left a carriage return on the
  last field of every line (`test_start`, `filename`) for a shell script
  to strip. `make-pivot`, `make-heatmap`, `results-summary` and
  `export-overlay` still read a CRLF CSV written by 2.13.2 or earlier.
- **A CPU log without a `# host=` line is credited to its host, without
  the run id** (IO-064). `parse-cpu` took the host from the file name
  `cpu_<host>_<run-id>.log` by dropping only `cpu_` and `.log`, so an
  emptied log's `PARSE_ERROR` row named `node03_2026-12-01_09-00-00`; under
  a server list or plan the row was then dropped and the host vanished
  from `cpu_summary.csv`. The `_<run-id>` now comes off too (a sanitized
  IPv6 name stays sanitized). README's `host` column says where the host
  comes from.
- **A test killed by the per-test cap says so in its test log and in the
  CSV** (IO-065). README said it was reported as a `FAIL` with "killed by
  test timeout" in its log; the words were only in the run scripts'
  `[FAIL]` line in `logs/run_<host>.log`, and `rolling` wrote
  `exit_status=124`. The run scripts and the rolling loop now append
  `# killed by test timeout after Ns` to the test log, `rolling`'s
  `[FAIL]` line says it as the run scripts' does, and `parse-csv` puts it
  in the `NO_SUMMARY` row's `error` column (so the overlays' `err=`). It
  reads a 2.13.2 log's `# exit_status: 124` under `# cmd: timeout Ns ...`
  the same way. The status stays `NO_SUMMARY`. README's run-modes section
  says so.

### Tests

- `tests/test_collect_results.sh`: `test_collect_results_pulls_the_daemon_logs`
  replaces the server-log test and checks the `-v` line; the seeded hosts
  and the IPv6 test plant the daemon log. `tests/test_adversarial.sh`'s
  collect test becomes
  `test_collect_keeps_only_this_hosts_cpu_status_and_daemon_files` (h1's
  tarball holds h2's daemon log, not kept, and its own, kept), with its
  mutation moved and a second that globs only the daemon log (IO-062).
- `tests/test_parse_csv.sh`: a `NO_HEADER` row kept under a list, a list
  that leaves no rows, the plan named in the message, and the existing
  filter test checks the message; `tests/test_pivot_rendering.sh`: a row
  that names no host; `tests/test_parse_cpu.sh`: the hosts the list left
  out. The parse-csv and parse-cpu records in
  `tests/test_no_cwd_imports_mutations.sh` follow their heredoc lines, which
  now pass the list label (and, for parse-cpu, the run id, IO-064)
  (IO-048).
- `tests/test_parse_csv.sh`: a `NO_SUMMARY` row with the header's fields
  and a `DIRECTION_MISSING` row with `test_start`;
  `tests/test_export_overlay.sh`: `--overlay-window 60` leaves out a
  refusal from an hour before (IO-049).
- `tests/test_parse_csv.sh` and `tests/test_parse_cpu.sh`: no carriage
  return in either CSV, and a CRLF CSV through `make-pivot`,
  `make-heatmap`, `results-summary` and `export-overlay` (IO-059).
- `tests/test_parse_cpu.sh`: an empty `cpu_h1_<run-id>.log` under a list
  naming h1 gives a `PARSE_ERROR` row for `h1`; the file-name fallback
  test now expects `legacy-host` exactly (IO-064).
- `tests/test_parse_csv.sh`: a 2.13.2 log with `# exit_status: 124` and a
  log as written now; `tests/test_generated_remote_script.sh`: parallel
  and rolling rounds on the sandbox ssh with a hanging `iperf -c`
  (`--duration 1 --test-timeout 2`): every test log, the rolling `[FAIL]`
  line and the CSV say "killed by test timeout after 2s" (IO-065).

  Every new test fails on 2.13.2 except the CRLF-reading one, which
  guards what must keep working.

## [2.14.0] - 2026-12-15

The overlay export, fixed and extended (shared_tools tickets IO-067 to
IO-071, found while writing the book on iperf-orchestrator): a host that
never answered reads NO-DATA, a new overlay credits the relative score to
the receiver, `iperf_asymmetry` is preset to the median, `iperf_achieved`
is measured against the run's own `-b` (from a new `bandwidth` column in
`iperf_results.csv`), and an ndjson overlay is JSON on every line.

### Added

- **`iperf_rel_median_in`: the relative score, credited to the receiver**
  (IO-068). `iperf_rel_median` scores each direction against the run's
  median and credits it to the sender only, so a host that is slow to
  *receive* sends at full speed and read about 100% there, while its slow
  directions were spread over its peers, one each, where the median hid
  them. The new overlay is the same score credited to the receiver (the
  sender is its `peer=`), with the same `rdbu` palette, 0-200% range and
  `agg=median`. `iperf_rel_median` keeps its meaning; its label now says
  "Sent throughput vs run median", the new one's "Received ...". On the
  book's stand-in run, `node07` (every receive interrupt on CPU 0) reads
  about 47% in it and 100% in `iperf_rel_median`. README's overlay table
  and `--help-advanced` say which end each is credited to.
- **`iperf_results.csv` has a `bandwidth` column** (IO-070): the `-b` rate
  each test asked iperf2 for, as written (`2g`, `1000M`), read by
  `parse-csv` from the `# cmd:` line of its log; empty without
  `--bandwidth`. It comes after `test_start`, so no column moves, and
  `parse-csv` run again on an older run's logs fills it in.

### Fixed

- **A host that never answered is `iperf_state=NO-DATA`, not `TESTED`**
  (IO-067). In a mesh a host that was down, refused SSH or had no daemon
  still has rows, because every peer's failed test to it names it, and
  `export-overlay` marked it `TESTED`. A host that sent no test and had
  none measured into it is now `NO-DATA`, with `iperf_ok_pct` and
  `iperf_coverage` at 0, and stderr names it; a host that ran its own
  tests stays `TESTED` even if all of them failed. README and
  `--help-advanced` said such hosts are `iperf_status=NO-DATA`, a value
  `iperf_status` never takes; they now say `iperf_state`, as the output
  does. A layout or script that counts `TESTED` hosts sees fewer.
- **`iperf_achieved` is measured against the run's own `-b`** (IO-070), not
  the `--bandwidth` in force when the export runs. An export made later of
  a run that used `--bandwidth` had no `iperf_achieved`; one given a
  different `--bandwidth` scored every direction against the wrong rate
  and named it in the `# -b target` header line. Each row is now scored
  against the rate in its `bandwidth` column. An export whose
  `--bandwidth` differs from the run's keeps the run's and says so on
  stderr; a run that recorded no `-b` has no `iperf_achieved` whatever
  `--bandwidth` says, and stderr says that too. A CSV with no `bandwidth`
  column (written before this version) falls back to the export's
  `--bandwidth`, as before.
- **An ndjson overlay is JSON on every line** (IO-071). `--overlay-format
  ndjson` wrote the text format's `#` header lines (version, run, mode,
  counts, shape, test times, `-b` target, line rate) at the top of the
  file, and always to stdout, so a program reading it as NDJSON failed on
  the first line. The header now goes to stderr, ahead of the export's
  counts; the file, or stdout, holds only `!test` and sample objects. The
  layout viewer (4.1.0) loads it with no warnings; it reports any other
  JSON line as one, which is why the header did not become JSON objects
  in the file. A file appended to by an earlier version keeps its `#`
  lines.

### Changed

- **`iperf_asymmetry` is preset to `agg=median`, not `max`** (IO-069). It
  is credited to both hosts of a pair, and in a full mesh every host
  shares a pair with a lopsided host, so `max` painted every host with
  that one pair's gap (seven of the eight stand-in hosts at about 53%)
  and the host at fault looked like the rest. With the median, the
  stand-in's `node07` reads about 53% and the others under 1% (`node08`,
  with one damaged path, 20%). Only the preset changes; `max` in the
  viewer still shows the most lopsided pair on each host, and README says
  so, and where a single bad pair between two healthy hosts shows.

### Tests

- `tests/test_export_overlay.sh` (IO-067): a host that is the target of
  two failed tests and the source of none is `iperf_state=NO-DATA` with
  `iperf_ok_pct` and `iperf_coverage` 0 (fails on 2.13.2); a host whose
  own tests all failed stays `TESTED`.
- `tests/test_export_overlay.sh` (IO-068): a host that receives at half
  the rate of the rest reads 50 per peer in `iperf_rel_median_in` and 100
  in `iperf_rel_median`, with the same preset and labels that say which
  end (fails on 2.13.2).
- `tests/test_export_overlay.sh` (IO-069): the `!test iperf_asymmetry`
  line carries `agg=median` (fails on 2.13.2).
- `tests/test_export_overlay.sh` (IO-070): on the sandbox ssh, two hosts,
  `--bandwidth 2g run-tests`, `collect-results` and `parse-csv`, then an
  export with no `--bandwidth` has `iperf_achieved` at 50% and the
  `# -b target 2g` header; a CSV recording 2g exported with
  `IPERF_BANDWIDTH=1g` scores against 2g and says so on stderr, and with
  the rate blanked has no `iperf_achieved` and says why (both fail on
  2.13.2).
- `tests/test_export_overlay.sh` (IO-071): an ndjson export to a file,
  appended to, and to `-` passes `json.loads` on every line, and the
  header lines are on stderr (fails on 2.13.2).

## [2.13.2] - 2026-12-02

Cleanup no longer hangs on hosts whose accounts come from a directory
server (shared_tools ticket IO-013; the owner chose to drop the scan).

### Fixed

- **`cleanup`, `clean` and the end of `all` and `run` no longer look up
  every account on each host.** Since 2.8.0 (IO-004), before deleting
  anything the removal listed every account in the host's password
  database (`getent passwd`, or `/etc/passwd`) and entered each one's home
  directory, to refuse a `REMOTE_DIR` that is or holds a home. On a host
  whose accounts come from LDAP, Active Directory, SSSD or NIS, that list
  can be long, slow, or never come; each `cd` into an automounted home
  mounts it, and on a slow file server can block indefinitely. Nothing
  put a time limit on it, so cleanup hung, with nothing printed. Run by
  hand against a stand-in `getent`, it took 6.8 s for 20,000 accounts on
  a local disk, and never finished when `getent` did not answer.
- **What is still refused on the host is unchanged in practice:** a
  `REMOTE_DIR` that is, or holds, the SSH user's own home (found with
  `cd && pwd -P`, which looks nothing up); one that fails the ownership
  checks (IO-003); one holding any file the tool does not write, which
  every real home directory does (dotfiles, `.ssh`), so another user's
  home is still refused; and one whose iperf daemon is still running. The
  checks made on this machine before any host is contacted (an empty
  value, `/`, a top-level directory, `~`, `..`, `.`, a home-shaped path
  such as `/home/<user>`, and this machine's `$HOME`) are unchanged.
  **Given up:** a directory that is another account's home, sits
  somewhere unusual (`/var/lib/<service>`), is owned by the SSH user, and
  holds nothing but files with the tool's names.
- The README ("Shared-FS safety") and `--help-advanced` (`--remote-dir`)
  say so.

### Tests

- `tests/test_adversarial.sh`: two new tests run with a stand-in
  `getent`, on the hosts' PATH only, that records each call and then takes
  20 s. `cleanup --yes` and `clean --yes` finish in under 15 s and remove
  the directory, and `all` reaches "Pipeline complete" with it gone; no
  host calls `getent`. Both fail on 2.13.1.
- `tests/test_adversarial_mutations.sh` puts the scan back for each
  (2 new mutations); the IO-004 home-directory test and its mutation
  still pass unchanged.

## [2.13.1] - 2026-11-17

CI only; the tool is unchanged (shared_tools ticket IO-012).

### Changed

- **The sandbox pass runs in a CI job of its own.** `test (python 3.13)`
  used to run the plain suite, then the same suite on the sandbox ssh
  (`./tests/run_tests.sh --sandbox`), then the adversarial tests under
  `BASH_COMPAT=42`, one after another: about 13 minutes, against 5 to 7
  for the other matrix jobs. The last two steps now run in a new job,
  `test (sandbox, python 3.13)`, beside the matrix, and `test (python
  3.13)` runs the plain suite like the others. Every step still runs
  once; only the wall time of a run falls.

## [2.13.0] - 2026-11-17

The tool stops only the iperf daemons it started, and checks that the
ones it starts are listening (shared_tools ticket IO-006, found by
IO-001's adversarial pass; the owner chose this, with no fallback to the
old pattern). It was 2.12.0 in its pull request: IO-002 merged first, as
2.11.0, and IO-005 is 2.12.0 in its own pull request.

### Changed

- **`stop-servers` stops only the daemons `start-servers` started.** It
  used to run `pkill -f '^iperf -p PORT '`, which also killed an iperf
  daemon an operator had started by hand on that port (reproduced with
  real iperf 2.1.9). `start-servers` now records each daemon's pid in
  `REMOTE_DIR/iperf_daemon_<host>_<port>.pid`, and `stop-servers` stops
  that pid, once it has checked through `/proc` (or `ps`) that it is
  still `iperf -p PORT`. `stop`, `clean`, `all`, `run` and an
  interrupted run all stop daemons this way.
  **A daemon a version before 2.13.0 started has no pid file and is now
  left running**: stop it by hand once (`pkill -f '^iperf -p 5001 '`).
- **`start-servers` fails for a host whose daemon is not listening.**
  - **Before:** it ran `iperf -s -D`, which detaches before it binds. On
    a taken port it printed "Running Iperf Server as a daemon" and exited
    0, and the daemon was gone.
  - **Real iperf 2.1.9 does not help:** on a taken port it logs "listener
    bind failed: Address already in use" and stays alive for a while, so
    a running process proves nothing.
  - **Now:** it starts `iperf -p PORT -s` in the background, ignoring
    hang-ups as `-D` did, and waits up to 5 s for that pid to hold a
    listening socket on the port. It looks with `ss -ltnp`; without
    `ss`, through `/proc/net/tcp`; with neither, it settles for no bind
    error in the daemon's log.
  - **If the daemon is not listening,** it stops it, removes the pid
    file and fails for the host, quoting the daemon's log. What the
    daemon prints now goes to `iperf_daemon_<host>_<port>.log`.
  - **A second start** leaves a daemon of the tool's own as it is.
- **`check-servers` reports the daemon on `--port`, not any iperf.** It
  said `RUNNING` for any iperf process, on any port. It now says
  `RUNNING pid N: ...` only for the daemon `start-servers` started on
  that port. The Daemons part of `status` follows it.
- **A missing tool is named.** A host without `ip` used to be told that
  its `--server-bind` pattern matched no interface; `--server-bind` and
  `--bind` now say that `ip` is missing. `pkill` and `pgrep` are no
  longer used for the daemons, so a host without them is no longer
  stopped "successfully" with its daemons still running. A host with
  neither `/proc` nor `ps` fails `stop-servers` rather than guess.
- **`cleanup` refuses to delete a running daemon's pid file.** The
  daemon would be left with no way for the tool to stop it. Run
  `stop-servers` first, as `clean`, `all` and `run` do. The pid and log
  files are among the tool's own files, which `cleanup` and `clean`
  remove.
- The README has a new **The iperf daemons** section and a
  troubleshooting entry for a taken port. `--help-advanced` describes
  the three commands as they now behave.

### Tests

- `tests/test_own_daemons.sh` has 11 tests, all failing on 2.9.0:
  - an operator's daemon survives `stop-servers`, `stop` and `clean`;
  - a taken port fails `start-servers`;
  - `check-servers` reports only its daemon on its port;
  - the pid is recorded and stopped;
  - a second start keeps the daemon;
  - a stale pid file naming another process is not trusted;
  - `stop-servers` works without `pkill` and `pgrep`;
  - a missing `ip` is named;
  - `cleanup` keeps a running daemon's pid file;
  - two tests with a stand-in iperf that really listens check the `ss`
    and `/proc` paths against real sockets.
- `tests/test_own_daemons_mutations.sh` undoes each part and shows the
  test that guards it fails (13 of 13).
- The sandbox's iperf stand-in now stays up as a real process when it
  runs without `-D`, a new `ss` stand-in lists its daemons, and
  `SANDBOX_HOST_PATH` with `path_without` lets a test take a tool away
  from a host. Tests that modelled daemons with `pkill` and `pgrep`
  now start them with `start-servers`.
- The sandbox's `rm` stand-in failed `clean` once in this ticket's runs.
  Both hosts share one `REMOTE_DIR`, and the other host removed a file
  between the stand-in's check that it was missing and its check that it
  was inside the sandbox. The missing check now comes second, so a
  vanished `-f` operand is nothing to do, as with a real `rm -f`.
  `tests/test_sandbox_rm.sh` (IO-011) still covers it.
- The tests read a process's command line from `/proc` first and `ps`
  only without it, as the tool does: the Python 3.6 job runs in a slim
  image with no `ps`.
- `test_ssh_gets_bracketed_ipv6_without_brackets` reads hosts only from
  the `ssh` lines of the stand-in's call log: `check-servers` now sends a
  command of several lines, and its later lines are not calls.

## [2.12.0] - 2026-11-17

A plan picked up from the current directory is announced, and the commands
that delete say which of their settings came from it (shared_tools ticket
IO-005, found by IO-001's adversarial pass; the owner chose "announce it").
It was 2.10.0 in its pull request; IO-002 merged first, as 2.11.0, so there
is no 2.10.0.

### Changed

- **`./iperf_plan.conf` is no longer loaded silently.** Every command still
  loads it when it exists and neither `--plan` nor `IPERF_PLAN` names a
  plan. Every command but `help` and `version` now says so on stderr:
  `Using plan ./iperf_plan.conf from the current directory (--plan FILE or
  IPERF_PLAN picks another)`. `--quiet` hides the line, and a plan you
  name is not announced. The plan sets every setting, `remote_dir=` and
  `ssh_user=` included. IO-001 reproduced a bare `clean`, run in a
  directory holding someone else's plan, deleting that user's home
  directory contents on both hosts (before 2.8.0's guards).
- **`clean`, `cleanup`, `all` and `run` name the plan before deleting.**
  When any of `remote_dir=`, `ssh_user=` or the host list came from a plan,
  their messages say which, and which plan:
  `... (remote_dir=, ssh_user= and the host list from the plan
  ./iperf_plan.conf)`. This covers `clean`'s prompt and its refusal without
  `--yes`, `cleanup`'s refusal, both commands' last line before the
  delete, and the "At the end: delete REMOTE_DIR" line of `all` and `run`.
  A setting given as a flag is not attributed to the plan.
- README ("When a plan is loaded"), `--help` and `--help-advanced`
  (`--plan`), and the PyPI wrapper's comment (`cli.py`, which loads no
  plan itself) say so.

### Tests

- `tests/test_plan_announce.sh` runs from a directory holding a plan with
  someone else's `remote_dir=`, `ssh_user=` and hosts. It checks:
  - the announcement is on stderr, not stdout;
  - there is none for `--plan` or `IPERF_PLAN`, or with `--quiet`;
  - `clean`, `cleanup` and `all` name the plan;
  - a flag is not attributed to it.

  Five of the seven fail on 2.8.4; the other two guard what must stay
  silent. All pass plain and with `--sandbox`.
- `tests/test_plan_announce_mutations.sh`: a mutation per test, 7 of 7
  killed.

## [2.11.0] - 2026-11-16

Values that can never be valid are refused before any host is contacted
(shared_tools ticket IO-002, found by IO-001's adversarial pass; the owner
chose the character sets). IO-005 had 2.10.0 in its own pull request and
merged later, as 2.12.0; there is no 2.10.0.

### Changed

- **A value that can never be valid is refused, not only quoted.** Since
  2.6.4 every value reaches a host quoted, as one literal, so none of
  these could run anything there; but nothing was refused, and some did
  harm or failed late. `--run-id ../../x` wrote its run two levels above
  `--output` and pointed `latest` at it; an empty `--remote-dir=` was
  taken; a host name holding a quote or a space failed only when `ssh`
  tried it. Every command but `help` and `version` now checks, before it
  does anything:
  - a run id (`--run-id`, `IPERF_RUN_ID`): letters, digits, `.`, `_` and
    `-`, and not `.` or `..`;
  - the remote work dir (`--remote-dir`, `REMOTE_DIR`, `remote_dir=`):
    not empty, and no control character (a newline, a tab, ...);
  - the SSH user (`--ssh-user`, `SSH_USER`, `ssh_user=`): letters,
    digits, `.`, `_`, `@` and `-`, and not starting with `-`;
  - the iperf values (`-b`, `-l`, `-w`, `-M` and their variables and plan
    keys): letters, digits, `.`, `,`, `:`, `+` and `-`, in words
    separated by spaces, which are split into words as before;
  - `--single-server`: a host, as below.
  A refused value stops the command with exit status 2, naming the value
  and every place it can be set.
- **The server list is checked, as its comment always said it was.**
  Every command that contacts hosts, `status` now included, refuses a
  list holding an entry that cannot be a host (letters, digits, `.`,
  `_`, `:`, `%` and `-`, an IPv6 address optionally in one pair of
  `[ ]`): a URL, `user@host`, two names on one line, a name with a quote.
  It exits 1, listing every entry it refused, and `gen` writes no plan
  from such a list. Duplicates still only warn.
- `--bind` and `--server-bind` are patterns matched against `ip addr`
  output, not values, and are not checked. The quoting stays for them,
  for anything a host prints, and as a second line of defence.
- **A run named outside the set by an earlier version** (`--run-id
  'nightly run'`) can still be followed through `latest`, but no longer
  named with `--run-id`: rename its directory under `results/`.
- The README has a new **Values that are refused** section; **What
  reaches the hosts**, **Exit status**, the settings table and
  `--help` / `--help-advanced` say the same.

### Tests

- `tests/test_value_checks.sh`: one test per refused class (run id
  leaving the results dir, run id outside the set, empty and
  control-character remote dir, SSH user, iperf values, `--single-server`,
  hosts for every command that contacts them, `status`, `gen`), each
  checking the exit status, the message and that no host was contacted.
  All ten fail on 2.9.0. Two more check that ordinary values, IPv6 in
  both forms and with a zone among them, are still accepted, and that
  `help` and `version` still run. Every test passes both under the plain
  stand-in ssh and under the sandbox.
- `tests/test_value_checks_mutations.sh` undoes each part of the checks,
  or makes one refuse too much, and shows the test that guards it fails
  (17 of 17).
- `tests/test_adversarial.sh` (IO-001) sends exactly such values, to show
  the quoting underneath holds, so it sets `_IPERF_NO_VALUE_CHECKS=1`, an
  internal switch for the test suite that turns the startup checks off.

## [2.9.0] - 2026-11-16

Fleet commands exit non-zero when a host fails (shared_tools ticket
IO-008, found by IO-001's adversarial pass; the owner chose this).

### Changed

- **A host failure now shows in the exit status, not only in a `WARN`.**
  Before, `start-servers`, `stop-servers`, `distribute-scripts`,
  `collect-results` and `cleanup` printed "WARN: ... N failure(s)" and
  exited 0, so a script or CI job calling them could not tell success
  from failure. Each now exits 1 when any host failed, after doing what
  it could on the rest. The `WARN` line also names the hosts. `stop`
  follows `stop-servers`.
  **A script that relied on these exiting 0 after a `WARN` will now see
  the failure.**
- **`run-tests` stops when `distribute-scripts` failed.** It used to go
  on to "Mode: parallel" with the hosts that never got their script, run
  nothing on them, and exit 0. Now it exits 1 before starting a round.
  `run-tests --keep-going` (new) runs the round on the hosts that got
  their script. Called from `all`, `start` or `run`, it follows their
  own `--keep-going`.
- **`collect-results` tells an unreachable host from an empty one.** ssh's
  exit status 255 (could not connect) is now a failure for that host. A
  host with nothing to pack is still not one.
- The README has a new **Exit status** section, and `run-tests` and its
  `--keep-going` are in `--help` and the README's flag notes.

### Tests

- `tests/test_exit_codes.sh` covers each of the five step commands,
  `stop`, and `run-tests` (with and without `--keep-going`), with one
  host unreachable. All eight fail on 2.8.4. It also checks that every
  step still exits 0 when every host succeeds. Every test passes both
  under the plain stand-in ssh and under the sandbox.
- `tests/test_exit_codes_mutations.sh` undoes each part of the fix and
  shows the test that guards it fails (10 of 10).

## [2.8.4] - 2026-11-16

A run no longer touches another run's files whose run id ends in its own
(shared_tools ticket IO-009, found by IO-001's adversarial pass).

### Fixed

- **`baseline` no longer takes `tuned_baseline`'s files.** Remote file
  names are `iperf_test_<src>_to_<dst>_<run-id>.log` and
  `iperf_run_<host>_<run-id>.status`. Host names and run ids may both
  contain `_`, so the globs that picked "this run's files"
  (`iperf_test_*_<run-id>.log`, `iperf_run_*_<run-id>.status`) also
  matched another run whose id ends in `_<run-id>`. With two runs sharing
  a `REMOTE_DIR`:
  - `--run-id baseline distribute-scripts` deleted
    `iperf_test_h1_to_h2_tuned_baseline.log` and
    `iperf_run_h1_tuned_baseline.status`;
  - `collect-results` pulled that run's logs into `baseline`'s results;
  - `status` counted them.

  A test log now counts as this run's only if its name splits as
  `iperf_test_<src>_to_<dst>[_f<N>|_<N>]_<run-id>.log`. `<src>` and
  `<dst>` must be hosts in the server list, and `<N>` must be digits (a
  flow or a rolling sequence number). Status files are taken by their
  exact names, one per host. One generated check (`_run_log_pred`)
  makes the choice on the hosts and in collect's own filter of what a
  tarball holds. The run id appears there once, quoted, and no longer
  in any glob. No file is renamed and no run id is refused.

### Tests

- `tests/test_adversarial.sh`: four new tests, all of which fail on 2.8.2.
  They use runs `baseline` and `tuned_baseline` in one `REMOTE_DIR`.
  - `distribute-scripts` leaves the other run's files alone and still
    clears its own, in all three name shapes.
  - `collect-results` collects only its own logs.
  - A host's tarball carrying the other run's log is filtered out.
  - `status` counts only its own logs.
- Each new test has a mutation in `tests/test_adversarial_mutations.sh`.
- The IO-001 tests for hostile run ids now aim their mutations at the
  new check. The protection those mutations used to undo is now
  redundant, so they would have survived. Those tests also plant a test
  log so the check is exercised, and try a `$(...)` run id as well as a
  `;` one.
- Tests whose logs named a host missing from their server list now list
  it, because a log between unlisted hosts is no longer collected:
  `test_collect_does_not_fetch_a_stale_tarball`,
  `test_collect_keeps_only_regular_run_files`,
  `test_scp_from_gets_bare_ipv6_in_brackets`, and the `test_collect_results.sh`
  fixtures (`<host>_to_peer` is now `<host>_to_<a listed host>`).
  `test_distribute_scripts_removes_only_this_runs_stale_files` checks the
  new selection instead of the old globs.

## [2.8.3] - 2026-11-16

Ctrl-C now stops the run on the hosts, not only on this machine
(shared_tools ticket IO-007, found by IO-001's adversarial pass).

### Fixed

- **An interrupted run no longer carries on on the hosts.** On Ctrl-C or
  SIGTERM during `start`, `run-tests`, `all` or `run`, the orchestrator
  ended its own ssh jobs and stopped the daemons. A real ssh does not end
  the remote command when its client dies, though. Every host's run
  script ran on to the end of its window, sampling CPU and launching
  clients that then failed against the stopped daemons, and wrote `DONE`,
  so `status` showed a run that never completed as done. In rolling mode
  the loop went on launching probes for the rest of `--total-time`. Now:
  - The run script and the rolling loop each record their session id as
    they start, in `iperf_run_<host>_<run-id>.sid` in `REMOTE_DIR`, and
    remove it when they end. sshd gives every remote command a session of
    its own.
  - After an interrupt, the handler stops every process in that session
    on every host: SIGTERM, then SIGKILL for anything left after two
    seconds. It acts only if the session's leader still names this run's
    script or `.sid` file, so a stale file whose id has been reused never
    gets anything else signalled.
  - It then appends `INTERRUPTED` to the host's status file, and `status`
    shows it.
  - It stops the session, not the process group, because coreutils
    `timeout` (which wraps each iperf client) moves the client into a
    process group of its own.
- `iperf_run_*.sid` is one of the tool's own files, so `clean` and
  `cleanup` remove one left behind rather than refusing the directory.

### Tests

- The test sandbox's ssh stand-in runs the remote side in a session of
  its own (`setsid`), as sshd does.
- `tests/test_adversarial.sh`: five new tests, all of which fail on 2.8.1.
  - SIGTERM in the middle of a parallel round leaves nothing running on
    the hosts, and `status` shows `INTERRUPTED`.
  - The same holds in the middle of a rolling run.
  - A `.sid` file naming a session that is not this run's leaves that
    session alone.
  - This run's session is stopped whole, including a child under
    `timeout` in a process group of its own.
  - A finished run leaves no `.sid` file, and `clean` removes one.
- Each new test has a mutation in `tests/test_adversarial_mutations.sh`,
  seven in all.
- `test_sigterm_mid_round_stops_promptly_and_leaves_no_local_ssh` now
  removes the session files before the interrupt, so it still checks that
  the orchestrator ends its own ssh jobs even when the hosts cannot be
  stopped. Otherwise its existing mutation would survive.

## [2.8.2] - 2026-11-16

A test that failed at random no longer does (shared_tools ticket IO-011).
Nothing in the tool itself changed.

### Fixed

- **`test_clean_removes_the_tools_own_files_and_the_dir` failed about one
  run in three** (14 of 50 on 2.8.0): "clean of the tool's own dir
  expected=0 actual=1". The cause was the test sandbox, not `clean`.
  Both sandbox hosts share one `REMOTE_DIR`, and `clean` runs on them at
  once. When one host removed the directory while the other's shell was
  still inside it, the other's `rm -f -- _iperf_files_*.list` (an
  unmatched glob, so the literal name) reached the sandbox's stand-in
  `rm`. That stand-in could not resolve a relative path once the current
  directory was gone, so it refused the path as "outside the sandbox", and
  the host reported `LEFTOVER`. A real `rm -f` does nothing for a missing
  operand, and the stand-in now does the same, before its
  inside-the-sandbox check. It still refuses any existing path outside
  the sandbox. With the fix the test passed 50 runs out of 50.

### Tests

- `tests/test_sandbox_rm.sh` reproduces the race deterministically by
  removing the shell's directory before `rm -f`. It fails every time on
  2.8.0's helper. It also checks that a file outside the sandbox is still
  refused and survives, that `rm -f` still removes files inside it, and
  that `rm` without `-f` of a missing name still fails. It includes a
  mutation check: with the fix taken out of a copy of the helper, the race
  test fails.

## [2.8.1] - 2026-11-16

The analysis steps no longer import Python modules from the directory the
tool is run from (shared_tools ticket IO-010, found by IO-001's
adversarial pass).

### Fixed

- **A `glob.py` or `csv.py` in the current directory no longer runs.**
  `parse-csv`, `parse-cpu`, `make-pivot`, `make-heatmap`,
  `results-summary` and `export-overlay` each run Python read from a
  heredoc (`python3 - ...`), and `doctor` probes numpy and matplotlib
  with `python3 -c "import ..."`. For both, Python puts the current
  directory first on `sys.path`, so a module planted there under a
  standard-library name (or as `numpy.py`) was imported in its place and
  ran on this machine: in a directory holding a one-line `glob.py`,
  `parse-csv` ran it and then failed with "module 'glob' has no
  attribute 'glob'", and `doctor` reported a planted `numpy.py` as numpy.
  Each heredoc now starts by dropping that entry, before anything else
  is imported, and so do the `doctor` probes. It works on Python 3.6
  (no `-P`), and `-I` was not used because it would also drop user
  site-packages, where matplotlib is often installed. A `PYTHONPATH` you
  set is still honoured.

### Tests

- `tests/test_no_cwd_imports.sh`: each analysis step and `doctor`, run
  from a directory holding planted `csv.py`, `glob.py`, `re.py`,
  `json.py`, `statistics.py`, `textwrap.py`, `collections.py`,
  `matplotlib.py` and `numpy.py`, succeeds and runs none of them (all
  seven failed on 2.8.0); an absolute `PYTHONPATH` entry still works; and
  every `PYEOF` heredoc starts with the guard. Each test has a mutation
  in `tests/test_no_cwd_imports_mutations.sh` that undoes the fix for
  that step (or, for the `PYTHONPATH` test, runs the step with `-I`) and
  shows the test fails.

## [2.8.0] - 2026-11-16

`clean`, `cleanup`, `all` and `run` ask before deleting, and delete only a
remote work dir that can be the tool's own, and in it only the tool's own
files (shared_tools ticket IO-004, found by IO-001's adversarial pass).

### Changed

- **`clean` asks first.** It needs `--yes`, like `cleanup`; on a terminal
  it asks instead (`y` to go on), and anywhere else (a script, cron, a
  pipe) it refuses without contacting a host. **A script that ran a bare
  `clean` must now pass `clean --yes`.** `all` and `run` say at the start
  which `REMOTE_DIR` they will delete at the end.
- **Values that can never be the tool's own work dir are refused before
  any host is contacted**, by `clean`, `cleanup`, `all` and `run`: an
  empty `REMOTE_DIR`, `/`, a top-level directory (`/tmp`, `/home`), a
  value starting with `~`, a `..` component, the login directory (`.`),
  a home directory by its shape (`.../home/<user>`, `.../Users/<user>`,
  `/root`, `/var/root`), and this machine's `$HOME` or a directory above
  it. IO-001 had deleted everything in a user's home directory with
  `--ssh-user victim --remote-dir /home/victim clean`, and an empty
  `--remote-dir=` deleted nothing yet reported every host `CLEAN`.
- **No more `rm -rf`.** On each host the removal first runs the IO-003
  check (a real directory, owned by the SSH user, not writable by
  others), then refuses, removing nothing, a directory that is or holds
  the SSH user's home or any home in the host's password database, and a
  directory holding anything the tool does not write there. Otherwise it
  removes the tool's own files (`run_iperf_*.sh`, `.run_iperf_*.tmp`,
  `iperf_test_*.log`, `iperf_run_*.status`, `iperf_server_*.log`,
  `cpu_*.log`, `_results_*.tar.gz`, `_iperf_files_*.list`) and then the
  empty directory with `rmdir`. **This refuses directories that were
  deleted before**: one holding a file of your own, or one another user
  owns; and a `REMOTE_DIR` that is a symlink is now refused rather than
  the link removed.
- The README (commands table, `REMOTE_DIR` row, "Shared-FS safety"),
  `--help`, `--help-advanced` and the shell completions say what is
  refused.

### Tests

- `tests/test_adversarial.sh`: five new sandbox tests (unsafe values
  refused by all four commands with no host contacted; a home directory
  on the host; a directory holding a file the tool did not write, for
  `clean`, `cleanup`, `all` and `run`; `clean` without `--yes` off a
  terminal; a real run's directory removed completely), each with a
  mutation in `tests/test_adversarial_mutations.sh`.

## [2.7.0] - 2026-11-16

The remote work dir is checked on every host before anything is written
to it or run from it (shared_tools ticket IO-003, found by IO-001's
adversarial pass).

### Changed

- **A `REMOTE_DIR` that another user owns or can write to is refused.**
  The default `/tmp/iperf_orchestrator` is a name any user on a host can
  create first, and nothing checked who owned it. IO-001 showed, over
  ssh, another user's 0777 directory with a symlink at a run script's
  name: `distribute-scripts` exited 0 having overwritten the SSH user's
  file at the other end and made it executable; and such a user could
  swap a run script before `run-tests` ran it as the SSH user. Now
  `start-servers` (and `start`), `distribute-scripts`, `run-tests` (every
  mode, checked again right before each script runs) and
  `collect-results` first check, on each host, that `REMOTE_DIR` is a real
  directory (not a symlink), owned by the SSH user and not writable by
  group or others. If it is not, that host fails with an error naming
  the directory, its owner and its mode, and nothing is written there or
  run from it; the other hosts go on, as with any per-host failure.
  **This refuses directories that worked before**: one another user owns,
  and one made group- or world-writable by hand (`chmod go-w` it).
- **A new `REMOTE_DIR` is created private**, `mkdir -m 700`. The default
  stays `/tmp/iperf_orchestrator`.
- **A run script is written to a temporary name and renamed into place**,
  after whatever stood at its name is removed, so a symlink planted there
  is replaced, never followed.

### Added

- **`--allow-shared-remote-dir`** (or `IPERF_ALLOW_SHARED_REMOTE_DIR=1`)
  lets `REMOTE_DIR` be group-writable, for a directory a group shares on
  NFS. It lifts that one check: the directory must still be the SSH
  user's, not a symlink, and not writable by others.
- Seven sandbox tests in `tests/test_adversarial.sh`, each shown failing
  on 2.6.4, with mutations in `tests/test_adversarial_mutations.sh`.

## [2.6.4] - 2026-11-13

An adversarial pass over everything the tool runs on a fleet's hosts
(shared_tools ticket IO-001). Every defect below was reproduced for real,
over ssh against a throwaway sshd, and every one is also in 2.5.0, the
version on PyPI.

### Fixed

- **A value can no longer run commands on the hosts.** Host names,
  `--remote-dir`, `--run-id`, `--bind` / `--server-bind` and the `-b` / `-l`
  / `-w` / `-M` values — and the same settings in a plan file — were pasted
  into the ssh snippets and the generated run scripts unquoted (or between
  bare single quotes). A quote, `;`, `$(...)`, a backtick or a newline in any
  of them ran as a command on every host, as the SSH user: for example
  `--remote-dir "/tmp/x';touch /tmp/X;'" cleanup --yes`, a server-list line
  `h2$(id)` (run by every other host's run script), `--bandwidth
  '1g;cmd;true'`, or a newline in `--run-id`, which added a line to every run
  script. Each value now goes through one set of POSIX quoting helpers and
  reaches the host as the literal value it is. Nothing is refused, and a value
  made only of ordinary characters is written exactly as before: for ordinary
  input the generated run scripts and every remote command are byte-for-byte
  what 2.6.3 sent. An iperf value with spaces is still split into words, as
  it always was. The quoting holds with bash 4.2 to 5.2 on either side, in
  multibyte locales such as GBK (where a backtick can hide inside a
  character), and for values that end in a newline.
- **A host name's `$(...)` no longer runs under bash before 5.2.** Rolling
  mode counted each peer's probes with `$((counts["$target"] + 1))`, and `gen
  --grid` and `hints` summed a pair grid with `$((... GRID_TX_COUNT[$gh]))`.
  Bash before 5.2 (5.1 is Ubuntu 22.04's) expands an associative-array
  subscript a second time inside `$((...))`, so a peer named `h2$(cmd)` ran
  `cmd` on every host in rolling mode, and a grid host name ran it on the
  orchestrator's own machine — even with the value quoted. The value is now
  read with `${...}` first and the arithmetic done on a plain number. CI's
  Python 3.6 image (bash 5.1) caught it; `BASH_COMPAT=50` reproduces it on a
  newer bash, and the tests use that.
- **A `--run-id` with a space or a `*` no longer deletes other files.**
  `distribute-scripts` clears this run's old logs with an `rm -f` glob built
  from the run id. `--run-id 'nightly run'` deleted `~/run.log` on every
  host, and `--run-id '*'` deleted every other run's logs in a shared
  `REMOTE_DIR`.
- **A remote path with shell characters is no longer handed to `scp`.**
  `scp` before OpenSSH 9.0 (and `scp -O`) passes the remote path to the
  remote shell, so a `$(...)` in `--remote-dir` or `--run-id` ran on the host.
  Such a path is now copied over `ssh` + `cat`, quoted. Ordinary paths still
  go over `scp`.
- **The SSH destination follows `--`.** An `--ssh-user` (or a plan's
  `ssh_user=`) starting with `-`, such as `-oProxyCommand=...`, was read by
  `ssh` and `scp` as an option, and a ProxyCommand runs on the orchestrator's
  own machine. OpenSSH 9.6 happens to stop it for the orchestrator's commands,
  which its hostname check rejects (it does run for a one-word command);
  older clients have no such check.
- **IPv6 server-list entries work in both spellings, as the README says.** A
  bracketed `[fe80::1]` failed at `ssh`, which does not strip brackets. A
  bare `2001:db8::1` sent `scp` to host `2001` (`0.0.7.209`), so
  `distribute-scripts` and `collect-results` could not reach it. `ssh` now
  gets the bare address and `scp` the bracketed one.
- **`collect-results` keeps only what a run writes.** A host's tarball was
  unpacked straight into the local results directory, so a host could plant
  a symlink there (which `parse-csv` would then read, wherever it pointed),
  a directory, or a forged file such as `iperf_pivot.txt`. It is now unpacked
  into a scratch directory, and only regular files are kept: this run's test
  logs, and the host's own server log, status and CPU files. The rest are
  counted in a warning.
  A tarball left in `REMOTE_DIR` by an earlier collect is deleted before a new
  one is built, so it is never fetched again.
- **SIGTERM during a test round stops at once.** The interrupt handler's
  `stop-servers` waited on every background job of the process, including
  the round's own ssh sessions, so a SIGTERM sent to the orchestrator alone
  (by `timeout`, `kill` or a service manager) took until the round ended:
  23 s of a 30 s round. The handler now ends its own ssh jobs first, and the
  host fan-out waits only for its own workers.
- **`collect-results` works with a relative `--remote-dir`.** It named the
  tarball by its full path after changing into that directory, so it never
  built one, reported "nothing to collect" and exited 0.
- **Ctrl-C or SIGTERM during `all`/`run`'s collect and process steps stops
  the daemons.** `run-tests` cleared the interrupt handler when it finished,
  including the one `all` had set, so an interrupt after the tests left the
  daemons running and exited 143.
- **`--dry-run` and `-v` show the transfer actually made**: `scp` with an
  IPv6 address in brackets, or `ssh ... cat` where a path goes that way.
- **`create-scripts` fails when it cannot write a run script.** It used to
  print the shell's error and report success, so `run-tests` went on with no
  scripts. A `--run-id` containing `/` was one way to get there. Likewise
  when it cannot make one executable.

### Added

- **A sandbox ssh for the test suite** (`install_sandbox_ssh` in
  `tests/test_helper.bash`). The old fake `ssh` matched a command's text and
  exited 0, so 463 passing tests could not show what a remote command did. The
  sandbox really runs every remote command and generated run script, in a
  root of its own per fake host, with stand-ins that keep `rm`, `mkdir` and
  `chmod` inside the test's temp dir and model iperf daemons, `pkill` and
  `pgrep` without touching real processes. `tests/run_tests.sh --sandbox`
  runs the whole suite on it, and CI does so once per run; every existing
  test passes on it.
- **`tests/test_adversarial.sh`**: 41 tests of hostile input through every
  fleet command; all but two (guards that ordinary values and trailing
  newlines come through unchanged) fail on 2.6.3.
  **`tests/test_adversarial_mutations.sh`** reverts each of 53 fixes in a
  copy of the script and shows that the test guarding it then fails. CI also
  runs the adversarial tests under bash 4.2's rules (`BASH_COMPAT=42`).

### Changed

- **The README and `--help` say what `clean` and `cleanup` delete**, and that
  `clean` does not ask first; that `./iperf_plan.conf` is loaded by every
  command whenever it exists; what reaches the hosts, and how; and that the
  default `/tmp/iperf_orchestrator` is a name any user of a shared host can
  create first.
- Two existing tests used `--remote-dir /custom/remote` and `/var/myremote`;
  they now use a directory inside the test's temp dir, so the sandbox can
  create it. Two test shims for `scp` learnt to skip `--`, and the bracketed
  IPv6 test in `test_collect_results.sh` keys its fake host on the bare
  address, as `ssh` now receives it.

### Known issues

Found by the same pass and left for the owner to decide, because each fix
changes behaviour (shared_tools tickets, project iperf_orchestrator):

- IO-003 (high): another user on a host can create the default
  `/tmp/iperf_orchestrator` first, then swap a run script or plant a symlink
  that `distribute-scripts` writes through.
- IO-004 (high): `clean` deletes whatever `REMOTE_DIR` names without asking,
  including a home directory; an empty `--remote-dir=` reports every host
  clean.
- IO-005: `./iperf_plan.conf` is loaded silently by every command, so
  `clean` in a directory holding someone else's plan deletes what that plan
  names.
- IO-002: no value is refused for its characters (`--run-id ../..` writes
  outside the results directory).
- IO-006: `stop` kills any iperf daemon on the port, including one the tool
  did not start; `start-servers` reports success for a daemon that failed to
  bind; `check-servers` reports any iperf, whatever its port.
- IO-007: Ctrl-C leaves the run scripts and rolling loops running on the
  hosts until their window ends.
- IO-008: `start-servers`, `distribute-scripts` and `cleanup` exit 0 when
  they report host failures.
- IO-009: a run id matches another run whose id ends in `_<that id>`, so
  `--run-id baseline` deletes and collects run `tuned_baseline`'s files.
- IO-010: the analysis steps' embedded Python imports modules from the
  current directory.

## [2.6.3] - 2026-11-13

### Changed

- **`CLAUDE.md` names this repository in its ticket command** (shared_tools
  ticket ST-029). Step 3 of "Every task is a ticket" still read
  `ticket.py new <this repository's name> ...`, the snippet's placeholder;
  it now reads `ticket.py new iperf_orchestrator ...`, the name this
  project is registered under on the shared ticket board, as the other
  projects' copies already do. Nothing the tool does changes.

## [2.6.2] - 2026-11-10

### Changed

- **Every change moves the version** (shared_tools ticket BN-002). Each pull
  request into `main` now carries its own version bump, in
  `pyproject.toml`, `iperf_orchestrator/__init__.py` and
  `iperf_orchestrator/iperf_orchestrator.sh`, and its own numbered, dated
  section at the top of this file. `tests/check_version.sh` fails if those
  disagree, and a new **version** job in CI fails a pull request whose
  version is not greater than its base branch's. `PUBLISHING.md` no longer
  leaves the bump for release time: publishing to PyPI stays a separate step,
  taken by a person. `CLAUDE.md` is new and says the same. Nothing the tool
  does changes.
- **CI's `test` job runs on `ubuntu-24.04`**, not `ubuntu-latest`: that
  became 26.04 in November 2026, and `setup-python` has no Python 3.9 for it.

## [2.6.1] - 2026-10-27

### Fixed

- **`iperf_achieved` reads the `-b` rate the way iperf2 does.** iperf2 reads a
  rate suffix by its case — lowercase `k`/`m`/`g` are 10^3/10^6/10^9 bit/s,
  UPPERCASE `K`/`M`/`G` are 2^10/2^20/2^30 — but `export-overlay` read both
  cases as decimal. A run with `bandwidth=1000M` had iperf2 aiming at
  1048.576 Mb/s per stream while the overlay scored it against 1000, so a
  link doing exactly what it was told read ~105%: found from a floor-plan
  viewer's generated plans, where iperf 2.1.9 sent 1044.5 Mb/s for
  `-b 1000M` and 998.6 Mb/s for `-b 1000m`. That direction now reads 99.6%,
  and `1000M`, `1G` and `1000000K` are scored against 1048.576, 1073.74 and
  1024 Mb/s. The overlay header states the rate it used in decimal Mb/s.
  Nothing sent on the wire changes: `-b` still goes to iperf2 exactly as
  written.
- **`iperf_achieved` counts every stream.** `-b` caps each of a test's `-P`
  streams, and the row it is scored against is iperf2's SUM across them, so
  a `--streams 4 --bandwidth 250m` test asked for 1000 Mb/s in all — and read
  400% when it delivered it. The target is now the rate times the test's
  `parallel_streams`.
- **The help, README and zsh completion say which suffix means what.** They
  gave `100M` and `1G` as examples of a per-flow rate, which reads as decimal
  and is binary to iperf2. The examples are now `100m` and `1g`, the README
  has a **Rate units** table, and `-b` is described as a per-stream cap.

## [2.6.0] - 2026-10-07

### Added

- **`--single-server HOST`** (env `IPERF_SINGLE_SERVER`) — sequential-host
  mode only: instead of sweeping the fleet one host at a time, run a single
  all→one round in which every other host tests against HOST simultaneously,
  with a synchronized start. This measures the target's inbound under incast
  — the whole fleet converging on one box — rather than each sender's
  uncontended path. The flag validates HOST against the server list and
  respects a pair grid's enabled sources.
- **`--test-timeout SECONDS`** (env `IPERF_TEST_TIMEOUT`) — a hard per-test
  time limit, on by default. iperf2's `-t` bounds the send window, but a
  client that cannot connect or wedges on a dead peer sits past it and
  stalls the round; each `iperf -c` is now wrapped in coreutils `timeout`
  (where present on the remote host) capped at `--duration` + 30 seconds.
  Override with `--test-timeout N`; `0` disables the cap. A killed test is
  reported as a `FAIL` with `killed by test timeout` in its log. Applies to
  the generated run scripts and to rolling mode's inline probes alike.
- **Tests that hold the README and the shell completions to the parser.**
  Every long flag the parser accepts must appear in `README.md` and in both
  completion files, every plan key the loader reads must appear in the
  README, and every column the two CSV writers declare must appear in the
  output schema. Each of those had drifted (see Fixed); the help text, which
  was already tested this way, had not. A further test requires
  `__init__.py`'s `__version__` to match `pyproject.toml`.

### Changed

- **Licensing and attribution are now identical across every repository in
  the suite.** The notice said the same thing eleven slightly different ways —
  different badge text, different `--version` wording, five styles of file
  header, and in places a different holder or even a different licence. All of
  it is now one form:
  - **Holder:** `Martin J. Gallagher` everywhere (several places said
    "Martin Gallagher", dropping the middle initial).
  - **Licence:** `GPL-3.0-or-later` everywhere, with `LICENSE` and
    `LICENSES/GPL-3.0-or-later.txt` the same verbatim FSF text in every repo.
  - **File headers:** the two-line SPDX pair
    (`SPDX-License-Identifier` then `SPDX-FileCopyrightText`), replacing the
    `Copyright (C) …` variants and the long inline GPL notices.
  - **`--version`:** the same five-line GNU-style block under every tool's own
    name and version.
  - **README:** the same licence badge and the same `## License` section.
  - **REUSE:** a `REUSE.toml` of the same shape in every repo; `reuse lint`
    passes in all of them.

### Fixed

- **Rolling mode no longer invents a failure for every probe.** Rolling
  probes wrote their log header without `full_duplex=0`, and `parse-csv`
  reads a header without it as a legacy `--full-duplex` log with two
  directions. So every probe produced its real row plus a phantom
  `DIRECTION_MISSING` row for the reverse direction, which roughly halved
  `iperf_ok_pct`, padded the failure counts and painted `FAIL` on the
  overlays. The probes now write `full_duplex=0`. The parser also treats any
  header carrying `conn_ip=` as one-way, since that key only ever appeared
  after `--full-duplex` was dropped, so rolling runs collected before this
  fix come out right when re-analysed with `parse-csv` or `summarize`.
- **A host that reached no peers reads 0 on `iperf_coverage`** instead of
  having no coverage sample at all. That host — already `iperf_state=NO-DATA`
  with 0% success — sat blank on the coverage overlay next to hosts reading
  100%, which reads as "not part of this test" rather than "reached none of
  the peers it was planned to reach". The sample's `of=` names how many were
  planned.
- **Shell completions.** The bash completion was missing `--test-timeout`,
  `--single-server`, `--overlay-test-prefix`, `--overlay-run`,
  `--overlay-window` and `--overlay-line-rate`; the zsh one was missing the
  four overlay flags. In zsh, nothing after the subcommand ever completed —
  not `status --watch`, `cleanup --yes` or the `run-tests` modes — because the
  catch-all argument spec was `'*:::'` where `'*::'` was needed. All of it
  completes now, and `export-overlay` offers its `--overlay-*` flags in both
  shells.
- **The documentation describes the tool as it is.** Much of the README —
  and so the Read the Docs site, which is built from it — still described a
  design replaced in May 2026:
  - **`--bind` / `--server-bind` are documented properly** — how the pattern
    is matched, the up-front probe of every peer's data-plane address, the
    daemons following the client binding, what stays on the login address,
    and where the bound NIC shows up in the results. They had a single table
    row each.
  - **How the tests run.** The README still described one `--full-duplex`
    test per pair with a parity rule choosing the client. Every host has run
    one one-way `iperf -c` per directed edge since `--full-duplex` was
    dropped; the run modes, *How it works*, heatmap reading and design notes
    now say so, and `sequential-pair` at N=100 is ~28 hours (`N(N-1)`
    directed tests), not ~14.
  - **`cleanup` is not scoped to a run.** The docs said it removed only the
    active run's files and that a shared `--remote-dir` was safe. `cleanup`,
    `clean`, `all` and `run` all `rm -rf` the whole remote directory, which
    on a shared filesystem includes other runs' files. The README and
    `--help-advanced` now say so.
  - **`--server-bind=''`** was documented as keeping the daemons on 0.0.0.0
    while `--bind` is set. An empty value is ignored and the daemons still
    bind to the `--bind` NIC, so the README and `--help-advanced` no longer
    promise it.
  - **Reference gaps filled:** the `bind_iface`, `bind_ip` and `test_start`
    columns of `iperf_results.csv` and `filename` of `cpu_summary.csv`; a
    table of every `--overlay-*` flag with its `IPERF_OVERLAY_*` variable,
    and `--overlay-window`, which was undocumented; `SSH_OPTS`; `status
    --watch`, `start --keep-going` and `run --keep-going`; the `ssh_jobs=`,
    `start_delay=` and `output=` plan keys; and which flags are per-run
    rather than plan settings. `--help-advanced` lists every environment
    variable.
  - **Things that do not exist were removed:** `all --resume` and its state
    file, the `iperf_installed.txt`, `iperf_running.txt` and
    `iperf_server_<host>.log` files, sequential-pair's `run_<src>_to_<dst>.log`
    logs, and the claim that `@` is sanitized out of filenames.
  - **`PUBLISHING.md`** lists all three places the version is written, not
    just `pyproject.toml`.

## [2.5.0] - 2026-08-30

### Added
Ideas taken from [`matrix_orchestrator`](https://github.com/MartinGallagher-code/matrix_orchestrator)'s
`mx export`, which writes overlays into the same results file. The two
tools should answer the same questions the same way wherever their data
allows it.

- **`iperf_achieved`** — throughput against the `-b` rate the run asked
  for, mirroring `mx_achieved` against its target pps. Falling short of
  what you asked for is a finding whatever the NIC could have done.
  Absent when no `--bandwidth` was set: there is no target to score
  against.
- **`iperf_coverage`** — peers measured as a percentage of the peers a
  host was *planned* to reach, mirroring `mx_coverage`. A pair grid
  narrows what "planned" means, so a partial mesh still reads 100% when
  it is complete, and a rolling run cut short reads 40% where the raw
  `iperf_peers` count just said 8.
- **`iperf_tests`** — how many directed tests a host took part in,
  mirroring `mx_intervals`: sample count is confidence, and rolling mode
  spreads it unevenly.
- **`iperf_state`** — the roll call (`TESTED` / `NO-DATA`), split out of
  `iperf_status` so a per-host value and a per-direction one can never
  reduce into each other, which is the separation `mx export` keeps
  between its host and peer overlays.
- **`--overlay-test-prefix`** — namespaces every overlay (default
  `iperf_`), so two runs exported with different prefixes load side by
  side as separate overlays instead of averaging into one. This is how
  `mx --test-prefix` makes a before/after comparison possible.
- **`--overlay-run LABEL`** — the `run=` tag, defaulting to the run id,
  validated for whitespace and quotes because it is written onto every
  sample line.
- **`--overlay-window SECONDS`** — only the tests started in the last N
  seconds, for a long rolling run whose first minutes are ramp-up.

### Changed
- **Numbers are written to four significant digits in fixed notation**,
  the rule `mx export` settled on: `%g` renders a host's aggregate as
  `1.163e+06`, which is correct and unreadable in a file people grep. 62
  samples in a 64-host export were in scientific notation before this.
- **A target may hold no quote either**, not just no whitespace: a
  results line is quote-aware, and a quote would swallow the rest of it.

## [2.4.0] - 2026-08-30

### Added
- **Hosts that never reported are now visible.** A host in the server list
  that produced no rows at all — SSH failed, iperf2 missing, box down —
  used to be simply absent from the results file, and an absent element on
  a floor plan reads as "not part of this test", which is the one reading
  that is certainly wrong. Those hosts are exported as
  `iperf_status=NO-DATA` with 0% coverage, putting them on the same
  overlay as every other broken host, and counted on stderr.
- **`--overlay-line-rate MBPS`.** Scales the throughput overlays
  absolutely (`0..MBPS`, and `0..2×MBPS` for duplex) instead of to
  whatever this run happened to produce, and adds `iperf_line_util`. This
  is the one failure `iperf_rel_median` cannot see: when the *whole*
  fabric is at half speed, every direction sits at 100% of a median that
  is itself wrong, and only an absolute reference shows it. Never
  guessed — the overlay is absent unless you say what the NIC is.
- **`iperf_gbytes`.** Total data carried per host. Bytes add over time in
  a way rates do not, so this total is exact in every mode, including
  rolling.
- **The run's wall-clock span in the file header**, spelled for a person
  rather than as iperf2's `YYYYMMDDHHMMSS`.

## [2.3.1] - 2026-08-30

### Fixed
- **`iperf_rel_median` now aggregates by median, not minimum.** Found by
  running a 64-host mesh through the viewer: on a full mesh every host
  talks to the slow host, so every host's *worst* direction is the one to
  it. Aggregating with `min` painted the whole floor 10–47% and left the
  genuinely slow host (42%) indistinguishable from a healthy one (42.5%).
  With the median, a host that is itself slow reads 45% while healthy
  hosts sit at ~100% — the difference between "I am slow" and "I have a
  slow peer", which is the question the overlay exists to answer. Switch
  it to `min` in the viewer when you do want the worst link anywhere.
- **`iperf_ok_pct` reports the worse of a host's two sides.** Sent and
  received directions are now tallied separately and the lower percentage
  is the value, with `sent=`/`recv=` metadata naming which side failed. A
  host that receives fine and cannot send anything read 50% before —
  mid-scale, and the least alarming thing on the rack — where it now
  reads 0%.

## [2.3.0] - 2026-08-29

### Fixed
- **`iperf_mbps_duplex` no longer sums repeated probes.** Rolling mode
  tests the same pair over and over; adding those samples reports more
  than the NIC can carry — the same mistake that once produced
  above-line-rate cells in the pivot. Rows are now clustered by
  overlapping test window (from `test_start` + `duration_s`), summed
  inside a cluster and averaged across clusters, which is what
  `make-pivot` does to its cells. A CSV with no `test_start` cannot say
  what was in flight together, so the overlay is left out for those hosts
  with a note on stderr rather than guessed at.
- **`iperf_asymmetry` compares medians, not arbitrary probes.** On a
  rolling run each direction is reduced to its median first, so ordinary
  probe-to-probe variance is not read as a duplex fault.
- **`iperf_ok_pct` counts every direction a host is an end of**, not only
  the ones it sent — a receive-only host in a partial-mesh grid had no
  coverage reading at all before.

### Added
- **`iperf_fail_kind`.** The failures only, valued by *why*
  (`NO_SUMMARY`, `DIRECTION_MISSING`, `READ_ERROR`, …), so a rack full of
  one kind reads differently from a rack full of another. The
  `iperf_status` sample now also carries the error text and the log file
  to open (`err=`, `log=`).
- **`iperf_peers`.** How many distinct peers a host actually exchanged
  data with — a partial-mesh grid and a rolling run both leave hosts with
  far fewer peers than the fleet has, which a healthy-looking throughput
  number hides.
- **`iperf_bind_iface`.** Which NIC the traffic rode, from the CSV's
  `bind_iface`/`bind_ip`, when `--bind` was used. Half a floor testing
  over a different interface than the other half explains an asymmetry
  you would otherwise chase in the fabric.
- **The run's mode in the file header.** A `parallel` run is the whole
  fleet under load at once and `sequential-pair` is one link's
  uncontended maximum; the numbers are not comparable, and the file now
  says which it was, alongside the host count.

## [2.2.0] - 2026-08-29

### Added
- **`export-overlay`.** Renders a run as overlays for the
  [datacenter layout viewer](https://github.com/MartinGallagher-code/datacenter_visualization),
  which paints them over a `.dc` floor plan, so the numbers land on the
  hardware that produced them. Thirteen overlays, each arriving with its
  unit, ramp direction, display range and short name: `iperf_mbps_out` /
  `_in` per direction and `iperf_mbps_duplex` per host; `iperf_status`
  per direction and `iperf_ok_pct` per host; and `iperf_cpu_peak`,
  `_mean`, `_softirq`, `_sys`, `_user`, `_idle_floor` per host. Writes
  `<run-dir>/iperf_overlay.tsv` by default.
- **Three overlays the raw numbers cannot give you.** `iperf_rel_median`
  scores every direction against the median of its own run, so a bad link
  stands out at any fabric speed (diverging palette pinned at 0–200%,
  aggregating with `min` so a collapsed rack shows its worst direction).
  `iperf_asymmetry` is the gap between a pair's two directions — the shape
  a duplex mismatch or a one-way policer makes — credited to both ends.
  `iperf_ok_pct` keeps a mostly-broken host from hiding behind its one
  good link.
- **Nothing measured is ever exported as a zero.** A direction that
  produced no number leaves as `iperf_status=FAIL`, carrying the status
  that explains it and counted against its host's `iperf_ok_pct`, never as
  0 Mb/s — zero is a measurement, and averaging it in makes a broken link
  read as a slow one. Blank `cpu_summary.csv` cells are skipped for the
  same reason, and both are counted on stderr.
- **Metadata worth having in the inspector.** Peer, test timestamp, which
  parser produced a CPU row and how many cores it saw, and which core
  saturated for a softirq peak. The run's duration/streams/protocol ride
  in the file header, so only a row that departs from them pays for saying
  so.
- **`--overlay` and friends.** `--overlay` also writes the overlay as part
  of `process` / `summarize` / `run` / `all`; `--overlay-out FILE` picks
  the destination (`-` for stdout, and the extension picks the format);
  `--overlay-format tsv|ndjson`; `--overlay-append` for the format's
  append-only workflow (every sample carries `run=<run-id>`);
  `--overlay-map FILE` and `--overlay-prefix STR` for when the server
  list and the floor plan name hosts differently; `--overlay-reduce` for
  one median sample per host per overlay; `--overlay-no-meta`.

## [2.1.0] - 2026-08-19

### Added
- **A plan file and `gen`.** `gen` writes `iperf_plan.conf` — the host
  list plus every setting for a run in one artifact, mirroring
  matrix_orchestrator's `matrix.csv`. Every command reads it (from
  `./iperf_plan.conf`, `--plan FILE`, or `$IPERF_PLAN`), so no flag needs
  repeating and a run is reproducible from the one file. The plan doubles
  as the server list; precedence is `CLI flag > env var > plan > default`,
  and re-running `gen` preserves settings you don't override. A `mode=`
  key (new `IPERF_MODE` env var) sets the default run mode.
- **The mx-style verb surface.** `start` (start-servers + run-tests),
  `summarize` (process + pivot + results-summary), `stop` (stop-servers
  with next-step breadcrumbs), `clean` (stop + remove `$REMOTE_DIR`
  everywhere, then *verify* nothing is left — no `--yes` needed), and
  `run` (`all` + results-summary, with `--for N` pinning total-time in
  rolling mode or per-test duration otherwise). Every step command still
  exists unchanged; the front-page help now leads with the six-verb
  workflow and `--help-advanced` carries the full surface.
- **`hints`.** A goal → command cheatsheet ("what is each link's true
  maximum?", "does the fabric degrade under load?"), sized to the fleet
  when a server list or plan is at hand: directed-test counts and
  wall-clock estimates per mode.
- **Partial-mesh pair grids.** `gen --grid` writes the hosts as an
  mx-style `src\dst` grid instead of a plain list: rows send, columns
  receive, a non-empty cell tests that directed pair, and blanking a
  cell skips it — matrix.csv's editing model. Every mode honors the
  grid (parallel and sequential filter their targets; rolling restricts
  each host's peer set, and a receive-only host still runs its CPU
  sampler), `status` shows each host's own expected test count, `hints`
  sizes its estimates from the enabled edges, and re-running `gen` on a
  grid plan preserves hand-blanked cells. Plain host lists and
  `servers.txt` files keep meaning full mesh everywhere.
- **`status --watch SECONDS`.** Clears and redraws the whole status
  view (probes, daemons, live progress) every SECONDS until ctrl-c,
  mirroring `mx status --watch`.
- **Live progress in `status`.** One ticker line per host for the active
  run (or `--run-id`), read from each host's own remote status file and
  per-test log count: `DONE 22/22 tests`, `RUNNING 7/22 tests` with the
  pair currently under test, `NOT-STARTED`, or `UNREACHABLE`. Works from
  a second terminal while `run-tests` blocks in the first.
- **What-next hints in `results-summary`.** After the percentile stats,
  the summary now says what the numbers mean and which command to run
  next: a below-half-median direction points at `run sequential-pair`
  isolation, a uniform mesh suggests raising the load with
  `--host-flows`/`--streams`, and hosts whose CPU peaked ≥ 85% during
  the test are flagged as possibly CPU-bound (joined from
  `cpu_summary.csv`).
- **Read the Docs integration.** `.readthedocs.yaml` and a Sphinx
  project under `docs/` publish the documentation as a searchable
  site. The version number is unchanged: nothing here ships in the
  wheel, and the tool itself is untouched.

  The site carries no prose of its own. Every page pulls its body out
  of `README.md` with a MyST `include` directive, sliced on invisible
  `<!-- docs:* -->` HTML comments above each section, so there is one
  copy of the text and the site cannot drift from the repository;
  `CHANGELOG.md` and `PUBLISHING.md` are included whole. `conf.py`
  scrapes `__version__` with a regex instead of importing the package,
  which would have dragged numpy and matplotlib into the docs build.

  Two things keep the arrangement from rotting. `tests/test_docs_sources.sh`
  (8 tests, no Sphinx needed) fails when a README section grows no
  marker, when a marker reaches no page, when an include names a marker
  that no longer exists, or when a page is missing from the toctree. A
  new `docs` CI job builds the site with `-W`, the same fail-on-warning
  setting Read the Docs uses, so a broken include fails the pull
  request rather than the post-merge build.
- A `## Documentation` section in the README covering the marker
  convention and how to build the site locally.

### Changed
- The completions (bash + zsh) and the README's configuration table
  caught up with the real CLI: retired names (`init`, `--parallel`/
  `IPERF_PARALLEL`, `--jobs`/`IPERF_JOBS`, `--flows`/`IPERF_FLOWS`,
  `--retries`, `--iperf-dir`, `status --json`, `--resume`) are gone,
  today's flags (`--streams`, `--ssh-jobs`, `--host-flows`, the iperf2
  performance knobs, `--plan`, `--for`, `--grid`, `--watch`) are in,
  and the documented `--ssh-jobs` default now matches the derived
  4×cores-capped-at-32 behavior.
- The pip wrapper no longer auto-points
  `IPERF_SERVERS` at `./servers.txt` when `./iperf_plan.conf` exists, so
  the plan's host list is not silently overridden.
- The README's `LICENSE` link is now an absolute URL. As a repo-relative
  link it resolved on GitHub but pointed at nothing once the same text
  was rendered on the docs site.

### Removed
- **`merge.sh` and `split.sh`.** The canonical copies live in
  [shared_tools](https://github.com/MartinGallagher-code/shared_tools) under
  `scripts/`, and every repository now uses those rather than keeping its
  own. Carrying a private copy is exactly how the two that once existed
  drifted apart: this repository's pair had been hardened to the v2 bundle
  format while other repositories still shipped the original 26-line
  version, and shared_tools has since moved on to v3.

  The interface differs, so this is a change and not just a move: the copy
  removed here took `-n PARTS` and produced `bundle.part1of2.txt`, while the
  canonical version takes `-m SIZE` and names parts `bundle-part1-of-N.txt`.
  A size limit is the more useful knob — the constraint is nearly always
  "the upload is refused above N bytes" rather than a part count — but any
  script using `-n` needs updating. The "Utility scripts" section of the
  README now documents the canonical interface.

  Nothing automated referenced either script, and `bundle.txt` stays
  gitignored and rebuilt on demand.

## [2.0.0] - 2026-08-12

### Removed
- **The matrix agent has moved to its own repository and tool.** The
  sustained-load emulator (`matrix_agent/matrix_agent.py`, its
  `fleet.sh` driver, and the `matrix_agent/README.md` that documented
  them) is gone from this repository, along with its two test files.
  Sustained traffic-matrix emulation and one-shot mesh sweeps had
  grown into separate tools that happened to share a checkout: they
  share no code, no state, and no release cadence, and the agent's
  field-driven release rate was dragging the orchestrator's version
  number along with it.

  Concretely, this removes:
  - the `matrix-agent` console script,
  - the `iperf-orchestrator matrix ...` pass-through subcommand,
  - the `matrix_agent` package from the wheel.

  Nothing in the sweep pipeline changes: `all`, `run-tests`,
  `parse-csv`, `parse-cpu`, `make-pivot`, `make-heatmap`,
  `collect-results`, `results-summary` and every flag and environment
  variable behave exactly as in 1.6.1. Only the matrix surface is
  withdrawn, which is why this is a major version rather than a
  minor one.

  Anyone still running `iperf-orchestrator matrix ...` should pin
  `iperf-orchestrator==1.6.1` until they have switched to the new
  standalone tool.

## [1.6.1] - 2026-08-10

### Fixed
- **Large matrices left many hosts unable to reach each other.** The
  TCP accept loop treated every `OSError` as fatal and broke out.
  `accept()` raises `EMFILE` when the process runs out of file
  descriptors -- an agent holds roughly two per peer, and a 1024 soft
  limit is still the default on many distributions -- so past a few
  hundred hosts the listener exited *for the rest of the run*. Every
  peer that had not connected yet was locked out permanently, senders
  retried into a dead listener, and the mesh sat half-connected with
  nothing in the logs to explain it.

  Descriptor exhaustion (and `ECONNABORTED`/`EINTR`/`ENOBUFS`) is
  transient, so the loop now logs once and keeps accepting; because
  senders reconnect with backoff, the mesh heals by itself once
  descriptors free up. Only a genuinely dead socket ends the loop.
- **The agent now raises its own descriptor limit.** It knows its peer
  count, so at startup it lifts `RLIMIT_NOFILE` toward the hard limit
  (`peers x 2 + 64`), which needs no privileges. When the hard limit is
  too low to cover the matrix it says so, with the number it needs and
  where to change it, instead of leaving the operator to discover
  `ulimit` from missing peers.

## [1.6.0] - 2026-08-07

### Added
- **The ticker (and therefore `status`) now shows packets as well as
  bandwidth.** A small-packet workload can be pinned on packet rate
  while idle on bandwidth, so one number without the other answers half
  the question -- and `status` only ever showed Mbps:

  ```
  ts=... tx=0.6/0.6Mbps rx=0.6/0.6Mbps tx=5000pkt/s rx=4999pkt/s
         reply=4999pkt/s/20.0Mbps total=9999pkt/s/20.6Mbps flows=1 peers=1
  ```

  In request/response mode it also carries the reply rate and the
  combined request+reply totals, matching what `summarize` reports.
  UDP only: TCP has no datagram to count.
- `rr` validates `--pps`/`--send`/`--reply` as whole numbers, explains
  the per-flow vs per-host arithmetic when `--pps` is missing, and ends
  by printing the exact `status`/`summarize`/`down` commands for the run
  it just started.
- The agent warns when `--respond-bytes` is used without `--bind`: the
  listener is then on `0.0.0.0`, so on a multi-homed host the kernel can
  pick a reply source address that differs from the one the requester
  connected to, and a connected UDP socket drops those replies silently
  (`reply=0pkt/s` with everything else healthy).

## [1.5.1] - 2026-08-07

### Fixed
- **`gen --pps --payload` below the framing floor delivered half the
  packets asked for.** A datagram carries MAGIC + a name-length byte +
  the host name + an 8-byte sequence, so it cannot be smaller than
  `13 + len(name)`; the agent pads up to that. But `gen` sized the cell
  from the *requested* payload, so the token bucket paced bytes for
  packets smaller than the ones actually sent -- measured, `--pps 20000
  --payload 8` delivered 10,666 pps. Cells are now sized from the real
  datagram, with a note when the floor applies. Longer host names raise
  the floor, so an FQDN matrix pays more per packet than an IP one.

## [1.5.0] - 2026-08-07

### Added
- **`--shards N`: several agent processes per host, to scale packet
  rate past the GIL.** One agent is one Python process, and the GIL
  serialises its sends: measured, one sender thread reaches ~90k
  packets/sec and three reach ~165k, so more threads stop helping well
  short of a million. Shard *i* now carries 1/N of every cell on port
  `base+i` and talks only to shard *i* of each peer, replicating the
  whole mesh N times at 1/N the rate so both directions scale. Two
  shards took a loopback pair from ~91k to ~241k packets/sec.

  Every `fleet.sh` command covers all shards: per-shard pidfiles and
  logs, `status` reports how many are alive, `stop`/`reload` signal all
  of them, `heal` treats a host as needing repair unless *every* shard
  is up, and `collect` pulls each shard's report.

  `summarize` sums shards back into one number per host. Each process is
  averaged over the window first and the means are added -- shards tick
  on independent clocks and their rows never line up by timestamp, so
  matching them up per-tick is not possible; time-averaging first and
  summing second is the only order that treats repeated samples and
  parallel shards correctly. Rates add; loss percentages and round-trip
  times are averaged. With one report per host the result is unchanged.

  Shards occupy ports `base .. base+N-1`, so two matrix hosts sharing an
  address need at least N between their ports. The agent refuses to
  start otherwise, rather than let one host's shard silently answer its
  neighbour's traffic -- a failure that shows up as a host receiving
  from itself.

## [1.4.2] - 2026-08-07

### Fixed
- **`summarize` now says where it put the collected reports.** Since
  1.3.2 it writes windowed copies into `<reports>/.window/` rather than
  `<reports>/`, so that a full `collect` archive is never overwritten --
  but that left `<reports>/` empty after a `summarize`, with nothing on
  screen to explain why. It now names the directory it wrote to and
  points at `collect` for full reports.

## [1.4.1] - 2026-08-07

### Added
- **Per-host packet rates in `summarize`.** The rx rows have carried
  `pps=` since 1.2.0, but the summary only ever totalled them across the
  fleet, so "how many packets is each server receiving?" meant reading
  the CSVs by hand. The per-host table now ends in a `pkt/s in|out`
  column. Both directions are receiver-side, matching the Mbps columns
  either side of them: a host's "out" packet rate is what its peers
  actually received from it, not what it claims to have sent. The column
  appears only in UDP mode -- TCP has no datagram to count, and printing
  zeros there would read as "no packets arriving".

## [1.4.0] - 2026-08-07

### Added
- **`fleet.sh heal` — repair a partial `up`.** It probes every host and
  deploys + starts only the ones without a live agent. `up` was already
  safe to repeat (`start` is pidfile-guarded, so a live agent is left
  alone), but it still re-deployed to every host — the slow part, and
  the part that competes with traffic the healthy agents are carrying.
  `heal` touches nothing that is already running: no scp, no start, no
  disturbance.

  A host that cannot be reached at all counts as needing work rather
  than as healthy, so a fleet where `up` failed on a few hosts is
  repaired by re-running `heal` until it reports nothing to do. If the
  repair itself then fails, that is reported and exits nonzero as
  usual. With `--bind`, the address map is still resolved over the full
  host list before narrowing — every agent needs an endpoint for every
  peer, not just for the hosts being repaired.

## [1.3.4] - 2026-08-07

### Fixed
- **`--bind` now puts the traffic on the bound NIC, not just its source
  address.** It pinned the sender's source address and the listeners,
  but the *destination* still came from the matrix — which is also the
  address `fleet.sh` SSHes to. When the bound device's address differs
  from the login address (separate management and data networks, the
  normal case) that produced traffic sourced from the data NIC and
  aimed at the management IP: senders showed `flows=N` with `tx=0.0`
  and every receiver showed `peers=0`, with nothing on the wire.

  `fleet.sh` now resolves each host's address *on the bound device* over
  the control path — using the same `ip -o -4 addr show` substring match
  the agent's own `--bind` uses — and hands the whole map to every
  agent. Senders connect to, and listeners accept on, the bound NIC.
  The matrix keeps the login addresses, so ssh/scp, host identity,
  `status` and `collect` are untouched. A `--bind` that matches no
  interface on some host now fails the run rather than silently falling
  back to the login address and recreating the bug. Nothing changes
  when `--bind` is absent: no probe, no map, matrix addresses stay the
  endpoints.

## [1.3.3] - 2026-08-07

### Fixed
- **Re-running `up` against a busy fleet failed hosts that worked the
  first time.** Every SSH/SCP call had an 8-second connect timeout and
  no retry, so one transient miss failed the host outright. The first
  `up` runs against idle machines; the second competes with the agents
  it started — sshd needs CPU that ~2N busy threads are holding, and
  unless `--bind` puts matrix traffic on a separate NIC, the SSH
  handshake also queues behind the test traffic. Each per-host
  operation is now retried with backoff (`--retries`, default 2; every
  operation is idempotent, and `start` is pidfile-guarded so a retry
  after a dropped connection cannot launch a second agent), the connect
  timeout is configurable and defaults to 20s (`--connect-timeout`),
  and `ServerAliveInterval`/`ServerAliveCountMax` bound a session that
  survives the handshake but then stalls. `--retries 0` restores
  fail-fast, so a genuine outage is still loud.

## [1.3.2] - 2026-08-07

### Fixed
- **A stalled reporter printed impossible rates.** The agent's tick
  scheduler advanced `next_tick` by exactly one interval, so whenever
  reporting fell behind — a starved thread at high flow counts, a
  stalled disk, a suspended process — `next_tick` stayed in the past
  and the loop fired every missed slot back to back. Each catch-up tick
  divided a real byte delta (data already sitting in socket buffers) by
  a millisecond-wide window, so the ticker reported rx far above the
  offered load while tx read 0.0, and those rows went into the report
  CSV, `summarize`, and the grids. Missed slots are now skipped rather
  than replayed, and a tick arriving inside a tenth of an interval is
  dropped instead of dividing by a sliver.

### Changed
- **`summarize`'s per-host table says why `in` and `out` disagree.** The
  two sides are different reads: `in` is a host's own rx rows (its
  matrix column, always complete), while `out` is assembled from its
  *receivers'* rx rows (its matrix row, only as complete as the reports
  collected). A downed agent therefore shrinks every one of its senders'
  `out` targets, which looked like an asymmetric matrix. Each side now
  carries the number of peers behind it, the header states how many
  hosts reported, and a note names hosts that never reported or flags
  targets that disagree with full coverage. A zero target prints `n/a`
  instead of a healthy-looking `100%`.
- **`summarize` no longer gets slower the longer the run lasts.**
  Reports append one row per flow per direction per interval for the
  life of the run, but only the last `--window` seconds are ever used;
  `fleet.sh summarize` was copying every report whole and parsing it
  from byte zero, so a fleet that had been up for hours spent minutes
  fetching megabytes to read the last minute. It now pulls a bounded
  tail sized from `--window` and the host count (override with
  `--tail-bytes`, `0` for the old whole-file behavior), into
  `<reports>/.window/` so an archived `collect` is never overwritten.
  `matrix_agent.py summarize --tail-bytes N` does the same by seeking,
  for direct use on archived reports, and warns when the tail is too
  small to cover the requested window rather than quietly reporting
  less time than asked for.

## [1.3.1] - 2026-08-07

### Changed
- `--version` (and the `version` subcommand) now print the copyright
  holder, license, and warranty notice in the conventional GNU layout.
  The program name and version stay alone on the first line, so anything
  parsing the version keeps working. A test pins the copyright line to
  the script's own file header so the two cannot drift.

### Fixed
- **Pivot and heatmap cells could exceed line rate**, reporting bandwidth
  that never existed. Each cell was `sum(mbps × duration) / run_wall_time`,
  where the wall clock came from parsing iperf2's own CSV timestamps. When
  those timestamps were absent or unparseable the divisor collapsed to a
  single test's duration, so every repeated probe of a pair was added as
  if it had run concurrently — a rolling run of four ~40 Gbps probes
  reported ~161 Gbps on a 200 Gbps NIC.

  Cells are now aggregated from the timing evidence itself: a cell's rows
  are clustered by *overlapping test windows*, summed within a cluster
  (those flows genuinely ran at once, e.g. `--host-flows`), and averaged
  across clusters (those are repeated probes). With no usable start times
  the fallback is the mean — summing is never the fallback. This also
  fixes rolling and sequential modes under-reporting when the divisor was
  the whole run instead of the measurement window.
- `parse-csv` now emits `test_start`, the epoch the generated run script
  stamps immediately before invoking iperf. Overlap is decided from our
  own clock, so the analysis no longer depends on iperf2's CSV timestamp
  format. Appended last, so no existing column position shifts.

## [1.3.0] - 2026-08-05

### Added
- **`fleet.sh rr` — one-command request/response runs**: give it
  `--hosts`, `--pps`, `--send`, `--reply` and it computes the rate from
  the pps math, generates the matrix, stops any running agents, and
  restarts the fleet in UDP request/response mode.
- `gen --pps N --payload B` sizes matrix cells by packet rate instead of
  bandwidth.
- `summarize` reports the transactional picture directly: a packets line
  with requests offered/delivered, replies returned (packets **and**
  bytes — both directions count in both totals), answered %, sampled
  RTT, and combined totals; worst flows are annotated with `resp=` and
  `rtt=`. Reply bandwidth is now measured (`resp_mbps=` on tx rows), not
  inferred.

## [1.2.0] - 2026-08-05

### Added
- **UDP request/response mode**: `matrix_agent.py run --respond-bytes N`
  answers every received request datagram with an N-byte reply to its
  sender; the requester's tx rows gain `resp_pct=` (fraction of requests
  answered) and `rtt_ms=` (sampled request→reply round trip). Small
  requests with bigger replies emulate RPC/query-shaped workloads.
- Packet-rate visibility: UDP tx and rx report rows now carry `pps=`.

## [1.1.2] - 2026-08-04

### Fixed
- **Rates above ~17.2 Gbps per flow killed every sender thread.** The
  kernel-pacing call passed `SO_MAX_PACING_RATE` a bare Python int;
  past 2^31-1 bytes/sec CPython retries the argument as a buffer and
  raises `TypeError: a bytes-like object is required, not 'int'`, which
  escaped the sender loop right after connect — before the identity
  header was sent, so receivers counted nothing (`peers=0` fleet-wide)
  while `flows=` still listed the dead senders. The value is now packed
  as an explicit u32, clamped at ~34 Gbps (the app-level token bucket
  still paces the average above that).
- A sender thread that dies now prints `FLOW DIED src -> dst: <error>`
  to the agent log instead of leaving only a buried thread traceback.

## [1.1.1] - 2026-08-04

### Fixed
- **`fleet.sh` never actually started any agents.** Remote liveness checks
  used `pgrep -f 'matrix_agent.py run'`, but the ssh-spawned shell's own
  command line contains that string (it includes the launch command), so
  every `start`/`up` matched itself, reported "already running", and
  launched nothing — `status` then showed a bare "running" and
  `collect`/`summarize` failed with "No such file or directory" on every
  host. Liveness and signaling now go through `$REMOTE_DIR/agent.pid`,
  which cannot alias. A regression test executes the remote command
  strings for real and requires an agent to launch and to die on `stop`.

## [1.1.0] - 2026-08-04

### Added
- `matrix_agent/fleet.sh`: one-command fleet operations for matrix_agent
  (`up`, `status`, `reload`, `summarize`, `down`, `prep`). All SSH/SCP
  fan-out is internal, with bounded concurrency and per-host failure
  reporting; the host list comes from the matrix header via the new
  `matrix_agent.py hosts` subcommand, so the matrix file is the single
  source of truth.
- `iperf-orchestrator matrix <cmd>`: the orchestrator now forwards a
  `matrix` subcommand to `matrix_agent/fleet.sh` (source checkouts only),
  so both the sweep and the sustained-load tooling share one front door.
  Dispatched ahead of the global flag parser so fleet flags like
  `--matrix` pass through untouched.
- `--version` flag (and `version` subcommand) that prints the program name
  and version.
- The no-args quick-start banner now points at `--help` and `--version`.
- `tests/check_python_compat.sh`, which extracts the Python embedded in
  `iperf_orchestrator.sh` heredocs and byte-compiles it, so the supported
  interpreter floor is actually enforced rather than just declared.
- CI job that scans for post-3.6 syntax and stdlib APIs (`vermin`) and runs
  the suite under a real Python 3.6 container.
- `matrix_agent/`: a stdlib-only Python agent that *sustains* an all-to-all
  traffic matrix indefinitely (paced flows to every peer at prescribed
  rates, receiver-side achieved-rate reporting), for load emulation at
  scales where a full-mesh iperf sweep is impractical. Includes matrix
  generation, admissibility checking, and report summarization; see
  `matrix_agent/README.md`.
- matrix_agent works with bare-IP host lists: a plain address (optionally
  `ip:port`) is a complete host token, and a directly-invoked agent
  identifies its own matrix row by matching addresses against local
  interfaces, so `--hostname` is unnecessary for IP matrices (ambiguity
  still demands it explicitly).
- `matrix_agent.py run --bind SPEC` (and `fleet.sh --bind`, forwarded to
  every agent) pins matrix traffic to one NIC with the exact semantics of
  `iperf-orchestrator --bind`: substring match against
  `ip -o -4 addr show` (interface name or address), `IPERF_BIND`
  environment variable honored. Binds sender source addresses and both
  listeners.
- `matrix_agent.py summarize --grid DIR` (and `fleet.sh --grid`) writes
  the window aggregate as achieved/deficit N×N grid CSVs plus an
  orchestrator-format `iperf_results.csv`, so `make-pivot` and
  `make-heatmap` render matrix runs exactly like a sweep.
- `summarize` prints a per-host table between the fleet aggregate and the
  worst flows: rx in / tx out totals (achieved/target), worst hosts
  first, both directions from receiver-side counters (`--top-hosts`).

### Added
- `merge.sh -n PARTS` splits the bundle over several files
  (`bundle.part1of2.txt`, …) for transports that cap the size of a single
  file. Parts are cut on entry boundaries and balanced by byte size, so each
  one is a complete, independently valid bundle that `split.sh` expands in
  any order into the same destination.

### Changed
- **Lowered the supported Python floor to 3.6** (`requires-python = ">=3.6"`),
  so the orchestrator host can be a stock RHEL/CentOS 8 or Ubuntu 18.04 box
  using its system interpreter. Required two changes: the pip wrapper no
  longer uses `from __future__ import annotations` (3.7+) or PEP 585/604
  annotations, and `results-summary` uses `statistics.mean` instead of
  `statistics.fmean` (3.8+).

  This supersedes the unreleased 3.9 floor, which briefly raised the minimum
  on the way to this release. The motivation there — that a declared floor CI
  never runs is not a real floor — is kept and extended: the version matrix
  below still runs, and the floor itself is now exercised too.
- CI runs the bash test suite against every Python the hosted runners provide
  (3.9 through 3.13) instead of only 3.12, and additionally exercises the 3.6
  floor in a container, so the declared minimum is verified rather than
  assumed.
- `merge.sh` / `split.sh` replaced with the hardened v2 bundle format shared
  with the meridian_commander project: per-file sha256 verified on expansion,
  preserved permissions, symlinks, empty directories and missing trailing
  newlines, a header entry count that detects truncated bundles, and a
  `split.sh` that rejects absolute/`..` paths and never passes
  bundle-controlled strings to a shell.
- `bundle.txt` is no longer committed. It is a generated snapshot of the tree,
  now gitignored and rebuilt on demand with `./merge.sh`.

### Fixed
- **pip installs now ship the matrix tooling.** The wheel includes the
  `matrix_agent` package (agent + `fleet.sh`), so `iperf-orchestrator
  matrix <cmd>` works out of the box, and a `matrix-agent` console command
  is installed alongside `iperf-orchestrator`. Previously `matrix` was
  source-checkout-only and a pip user hit "matrix tooling not found".
- `iperf-orchestrator matrix` no longer requires the executable bit on
  `matrix_agent/fleet.sh` (some transports and bundle splitters drop file
  modes); the pass-through execs via `bash`. Its "not found" error now
  distinguishes genuinely missing tooling, lists the paths searched, and
  explains the pip-install case with a remedy. A `matrix_agent/` directory
  placed next to the installed script is now also honored.

### Removed
- `pandas` as a declared dependency, and from the `doctor` probes. Nothing in
  the project has ever imported it; only `make-heatmap` needs third-party
  packages, and it uses `numpy` and `matplotlib`.

## [1.0.0] - 2026-07-21

First packaged release.

### Added
- **pip installable**: `pip install iperf-orchestrator` installs an
  `iperf-orchestrator` console command (and `python -m iperf_orchestrator`).
  A thin Python wrapper bundles and execs the bash orchestrator; `numpy`,
  `pandas`, and `matplotlib` are pulled in automatically for the analysis
  steps.
- When run as the installed command, results and the `servers.txt` fallback
  resolve against the current working directory instead of the install
  location.

### Changed
- The orchestrator script now lives at `iperf_orchestrator/iperf_orchestrator.sh`
  inside the package (still runnable directly from a source checkout).

### Removed
- The `ssh-setup` key-sharing capability and its password-source flags
  (`--password-file`, `--password-env`, `--ask-password`). Key-based,
  non-interactive SSH to every host is now a prerequisite you configure
  yourself (for example with `ssh-copy-id`).

[1.6.1]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.6.1
[1.6.0]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.6.0
[1.5.1]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.5.1
[1.5.0]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.5.0
[1.4.2]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.4.2
[1.4.1]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.4.1
[1.4.0]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.4.0
[1.3.4]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.3.4
[1.3.3]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.3.3
[1.3.2]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.3.2
[1.3.1]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.3.1
[1.3.0]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.3.0
[1.2.0]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.2.0
[1.1.2]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.1.2
[1.1.1]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.1.1
[1.1.0]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.1.0
[1.0.0]: https://github.com/MartinGallagher-code/iperf_orchestrator/releases/tag/v1.0.0
