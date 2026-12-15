#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# --verbose's trace is never read as a host's answer (shared_tools IO-030).
#
# Up to 2.13.2, -v printed each ssh command on the standard output just
# before sending it, and the commands that read a host's answer from
# ssh_run's standard output took the trace in as part of it: check-servers
# reported every host RUNNING with the trace as its "pid", check-iperf put
# the trace in its mpstat= column, and --bind took the trace, spaces removed,
# as every peer's address and wrote it into the run scripts. The trace now
# goes to the error output (and still to orchestrator.log).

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

run_test test_verbose_check_servers_prints_the_same_table
run_test test_verbose_check_iperf_prints_the_same_table
run_test test_verbose_status_prints_the_same_tables
run_test test_verbose_bind_writes_the_same_peer_addresses

report_tests
