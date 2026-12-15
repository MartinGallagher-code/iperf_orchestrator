#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# --verbose's trace is never read as a host's answer (shared_tools IO-030),
# and --dry-run changes nothing here and reports no verdict it did not get
# (IO-036).
#
# Up to 2.13.2, -v printed each ssh command on the standard output just
# before sending it, and the commands that read a host's answer from
# ssh_run's standard output took the trace in as part of it: check-servers
# reported every host RUNNING with the trace as its "pid", check-iperf put
# the trace in its mpstat= column, and --bind took the trace, spaces removed,
# as every peer's address and wrote it into the run scripts. The trace now
# goes to the error output (and still to orchestrator.log).
#
# --dry-run's DRY-RUN lines were read the same way (every host
# WRONG_VERSION, RUNNING, CLEAN), a dry run made a run directory and moved
# `latest` to it, and `run` and `all` went on to an analysis with nothing to
# read and exited 1.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

# orch_split ARGS...: run the orchestrator with the fake bin first on PATH,
# its standard output in $OUT, its error output in $ERR, its status in $RC.
orch_split() {
    OUT=$(PATH="$FAKE_BIN:$PATH" bash "$ORCH" "$@" 2>"$TEST_TMPDIR/stderr")
    RC=$?
    ERR=$(cat "$TEST_TMPDIR/stderr")
}

# The host rows of a table (log lines start with '[').
rows() { printf '%s\n' "$1" | grep -v '^\['; }

# ---- --verbose ---------------------------------------------------------------

test_verbose_check_servers_prints_the_same_table() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
    orch_split check-servers
    local plain; plain=$(rows "$OUT")
    orch_split -v check-servers
    assert_status 0 "$RC" "-v check-servers: $OUT" || return 1
    assert_eq 2 "$(printf '%s\n' "$OUT" | grep -cE '^h[12] +STOPPED$')" "no daemon on either host: $OUT" || return 1
    assert_eq "$plain" "$(rows "$OUT")" "the table with -v and without" || return 1
    # The trace is still shown, on the error output.
    assert_contains "$ERR" "ssh testuser@h1: : iperf-orchestrator check-server" "-v trace" || return 1
    assert_not_contains "$OUT" "ssh testuser@" "no trace on the standard output" || return 1
}

test_verbose_check_iperf_prints_the_same_table() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
    orch_split check-iperf
    local plain; plain=$(rows "$OUT")
    orch_split -v check-iperf
    assert_status 0 "$RC" "-v check-iperf: $OUT" || return 1
    assert_eq 2 "$(printf '%s\n' "$OUT" | grep -cE '^h[12] +INSTALLED +mpstat=yes ')" "both hosts: $OUT" || return 1
    assert_eq "$plain" "$(rows "$OUT")" "the table with -v and without" || return 1
    assert_contains "$ERR" "ssh testuser@h2: command -v mpstat" "-v trace" || return 1
}

# The tables of status too; an unreachable host is still UNREACHABLE.
test_verbose_status_prints_the_same_tables() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
    echo h2 > "$FAKE_BIN/unreachable"
    orch_split status
    local plain="$OUT"
    orch_split -v status
    assert_status 0 "$RC" "-v status: $OUT" || return 1
    assert_eq "$plain" "$OUT" "status with -v and without" || return 1
    assert_contains "$(printf '%s\n' "$OUT" | grep '^  h2 ' | tr '\n' ' ')" "UNREACHABLE" "$OUT" || return 1
    assert_contains "$ERR" "ssh testuser@h1: " "-v trace" || return 1
}

# With --bind, each peer's data-plane address is what the host printed,
# not the trace: the run scripts connect to the same addresses with -v as
# without it. The trace is also in the run's orchestrator.log.
test_verbose_bind_writes_the_same_peer_addresses() {
    install_sandbox_ssh
    write_server_list h1 h2 h3 >/dev/null
    orch_split --bind eth0 create-scripts
    assert_status 0 "$RC" "--bind create-scripts: $OUT $ERR" || return 1
    local sdir="$RESULTS_BASE/test-run/scripts" plain
    plain=$(grep -h '^TARGET_CONN_IPS' "$sdir"/run_*.sh)
    assert_contains "$plain" '"10.99.0.' "the sandbox's addresses: $plain" || return 1
    orch_split -v --bind eth0 create-scripts
    assert_status 0 "$RC" "-v --bind create-scripts: $OUT $ERR" || return 1
    assert_eq "$plain" "$(grep -h '^TARGET_CONN_IPS' "$sdir"/run_*.sh)" "TARGET_CONN_IPS with -v and without" || return 1
    assert_contains "$ERR" "ssh testuser@h2: " "-v trace" || return 1
    grep -q "ssh testuser@h2: " "$RESULTS_BASE/test-run/logs/orchestrator.log" \
        || { echo "the trace is not in orchestrator.log" >&2; return 1; }
}

# ---- --dry-run ---------------------------------------------------------------

# A run directory from an earlier, real run, with latest pointing at it.
earlier_run() {
    mkdir -p "$RESULTS_BASE/2026-12-01_09-00-00/logs"
    ln -s 2026-12-01_09-00-00 "$RESULTS_BASE/latest"
}

# The ssh calls made to a host (doctor's `ssh --version` names none).
host_calls() { grep -c $'^ssh\t[^\t]' "$FAKE_SSH_LOG"; }

test_dry_run_run_changes_nothing_here_and_exits_zero() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
    earlier_run
    local before; before=$(ls -A "$RESULTS_BASE")
    TMPDIR="$TEST_TMPDIR" run_orch --dry-run --start-delay 0 run --keep-going
    assert_status 0 "$RUN_RC" "--dry-run run: $RUN_OUT" || return 1
    assert_eq "2026-12-01_09-00-00" "$(readlink "$RESULTS_BASE/latest")" "latest stays where it was" || return 1
    assert_eq "$before" "$(ls -A "$RESULTS_BASE")" "no new directory under RESULTS_BASE" || return 1
    assert_eq 0 "$(host_calls)" "no host was contacted" || return 1
    # No verdict a host never gave; a line for each host saying so.
    assert_not_contains "$RUN_OUT" "WRONG_VERSION" || return 1
    assert_not_contains "$RUN_OUT" "RUNNING" || return 1
    assert_eq 4 "$(printf '%s\n' "$RUN_OUT" | grep -cE '^h[12] +DRY-RUN +not asked')" "a dry-run line per host in each check: $RUN_OUT" || return 1
    # The commands of every step, and why the analysis did not run.
    local step
    for step in ": iperf-orchestrator start-server" "DRY-RUN scp " "run_iperf_h1_test-run.sh" \
                ": iperf-orchestrator stop-server"; do
        assert_contains "$RUN_OUT" "$step" "the dry run should show: $step" || return 1
    done
    assert_contains "$RUN_OUT" "no test ran, so the analysis" || return 1
    assert_not_contains "$RUN_OUT" "No CSV" || return 1
    # What it wrote is in the directory it named.
    local d; d=$(printf '%s\n' "$RUN_OUT" | sed -n 's/.*this dry run writes its files to //p' | head -n 1)
    assert_file_exists "$d/scripts/run_h1_test-run.sh" "the run scripts in $d" || return 1
}

test_dry_run_clean_reports_no_clean_host() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
    run_orch --dry-run clean --yes
    assert_status 0 "$RUN_RC" "--dry-run clean: $RUN_OUT" || return 1
    assert_not_contains "$RUN_OUT" "no trace left" || return 1
    assert_not_contains "$RUN_OUT" "CLEAN" || return 1
    assert_contains "$RUN_OUT" "nothing was stopped or removed" || return 1
    assert_eq "" "$(cat "$FAKE_SSH_LOG")" "the ssh call log" || return 1
}

# The host checks, status and their DRY-RUN lines: on the error output with
# -v's trace, never read as an answer.
test_dry_run_checks_and_status_say_not_asked() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
    local cmd n
    # Two hosts; status has three tables (iperf2 + mpstat, Daemons, Progress).
    for cmd in check-iperf:2 check-servers:2 status:6; do
        n=${cmd#*:}; cmd=${cmd%:*}
        orch_split --dry-run "$cmd"
        assert_status 0 "$RC" "--dry-run $cmd: $OUT" || return 1
        assert_eq "$n" "$(printf '%s\n' "$OUT" | grep -cE '^ *h[12] +DRY-RUN +not asked')" "$cmd: $OUT" || return 1
        assert_not_contains "$OUT" "DRY-RUN ssh" "$cmd: the commands go to the error output" || return 1
        assert_contains "$ERR" "DRY-RUN ssh testuser@h2 -- " "$cmd" || return 1
    done
    assert_eq "" "$(cat "$FAKE_SSH_LOG")" "the ssh call log" || return 1
}

# --bind under a dry run asks no host for an address, and says so.
test_dry_run_bind_asks_no_host() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
    TMPDIR="$TEST_TMPDIR" run_orch --dry-run --bind eth0 create-scripts
    assert_status 0 "$RUN_RC" "--dry-run --bind create-scripts: $RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "no host was asked for its 'eth0' address" || return 1
    assert_not_contains "$RUN_OUT" "no interface matched" || return 1
    assert_eq "" "$(cat "$FAKE_SSH_LOG")" "the ssh call log" || return 1
}

run_test test_verbose_check_servers_prints_the_same_table
run_test test_verbose_check_iperf_prints_the_same_table
run_test test_verbose_status_prints_the_same_tables
run_test test_verbose_bind_writes_the_same_peer_addresses
run_test test_dry_run_run_changes_nothing_here_and_exits_zero
run_test test_dry_run_clean_reports_no_clean_host
run_test test_dry_run_checks_and_status_say_not_asked
run_test test_dry_run_bind_asks_no_host

report_tests
