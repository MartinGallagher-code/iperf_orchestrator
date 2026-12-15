#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Fleet commands exit non-zero when a host fails (shared_tools IO-008), and
# so do check-iperf and check-servers when a host is not ready (IO-020).
#
# start-servers, stop-servers, distribute-scripts, collect-results and
# cleanup used to print a WARN and exit 0 whatever happened on the hosts,
# and run-tests went on to "Mode: parallel" after distribute-scripts had
# failed on every host, ran nothing, and exited 0. A script or CI job
# calling the step commands could not tell success from failure.
#
# Each test marks h2 unreachable (the stand-in ssh exits 255 for it, as a
# real one does when it cannot connect) and checks the exit status and
# that the WARN names the host. The last test checks that nothing changes
# when every host succeeds. Every test runs under the plain stand-in ssh
# and under the sandbox (run_tests.sh --sandbox).
#
# EXIT_ONLY=<test name> runs just that test (the mutation file,
# test_exit_codes_mutations.sh, uses it).

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

orch() { PATH="$FAKE_BIN:$PATH" run_orch "$@"; }

# Two hosts, h2 unreachable.
h2_down() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
    echo h2 > "$FAKE_BIN/unreachable"
}

test_start_servers_exits_nonzero_when_a_host_fails() {
    h2_down
    orch start-servers
    assert_ne 0 "$RUN_RC" "start-servers with h2 unreachable" || return 1
    assert_contains "$RUN_OUT" "start-servers: 1 failure(s) (h2)" || return 1
}

test_stop_servers_exits_nonzero_when_a_host_fails() {
    h2_down
    orch stop-servers
    assert_ne 0 "$RUN_RC" "stop-servers with h2 unreachable" || return 1
    assert_contains "$RUN_OUT" "stop-servers: 1 failure(s) (h2)" || return 1
}

test_stop_exits_nonzero_when_a_host_fails() {
    h2_down
    orch stop
    assert_ne 0 "$RUN_RC" "stop with h2 unreachable" || return 1
    assert_contains "$RUN_OUT" "summarize" "stop should still print its next steps" || return 1
}

test_distribute_scripts_exits_nonzero_when_a_host_fails() {
    h2_down
    orch create-scripts
    orch distribute-scripts
    assert_ne 0 "$RUN_RC" "distribute-scripts with h2 unreachable" || return 1
    assert_contains "$RUN_OUT" "distribute-scripts had 1 failure(s) (h2)" || return 1
}

test_collect_results_exits_nonzero_when_a_host_fails() {
    h2_down
    orch create-scripts
    orch collect-results
    assert_ne 0 "$RUN_RC" "collect-results with h2 unreachable" || return 1
    assert_contains "$RUN_OUT" "h2: could not connect" || return 1
    assert_contains "$RUN_OUT" "collect-results: 1 host(s) had transfer failures (h2)" || return 1
}

test_cleanup_exits_nonzero_when_a_host_fails() {
    h2_down
    orch cleanup --yes
    assert_ne 0 "$RUN_RC" "cleanup with h2 unreachable" || return 1
    assert_contains "$RUN_OUT" "cleanup: 1 failure(s) (h2)" || return 1
}

# check-iperf and check-servers fail for a host that is not ready (IO-020):
# they used to print UNREACHABLE (or MISSING, STOPPED) and exit 0.
test_check_iperf_exits_nonzero_when_a_host_is_not_ready() {
    h2_down
    orch check-iperf
    assert_ne 0 "$RUN_RC" "check-iperf with h2 unreachable" || return 1
    assert_contains "$RUN_OUT" "check-iperf: 1 host(s) not ready (h2)" || return 1
    assert_contains "$(printf '%s\n' "$RUN_OUT" | grep '^h1 ')" "INSTALLED" "h1 is still checked" || return 1
}

test_check_servers_exits_nonzero_when_a_host_is_not_reached() {
    h2_down
    orch check-servers
    assert_ne 0 "$RUN_RC" "check-servers with h2 unreachable" || return 1
    assert_contains "$RUN_OUT" "check-servers: 1 host(s) could not be asked (h2)" || return 1
    assert_contains "$(printf '%s\n' "$RUN_OUT" | grep '^h1 ')" "STOPPED" "h1 is still checked" || return 1
}

# all (and so run) stops at its check-iperf gate when a host has no iperf,
# before any daemon is started; --keep-going goes on past it. On the
# sandbox, whose hosts' PATH here has no iperf. A stand-in Python that
# answers every doctor probe lets doctor pass wherever the suite runs.
test_all_stops_at_check_iperf_when_a_host_is_not_ready() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    rm -f "$SANDBOX_BIN/iperf"
    SANDBOX_HOST_PATH=$(path_without iperf)
    export SANDBOX_HOST_PATH
    printf '#!/bin/sh\nexit 0\n' > "$FAKE_BIN/python-ok"
    chmod +x "$FAKE_BIN/python-ok"
    orch --python "$FAKE_BIN/python-ok" --start-delay 0 --duration 1 all
    assert_status 1 "$RUN_RC" "all with no iperf on the hosts: $RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "check-iperf: 2 host(s) not ready (h1, h2)" || return 1
    assert_contains "$RUN_OUT" "check-iperf had 2 failure(s); aborting" || return 1
    if grep -q 'iperf-orchestrator start-server' "$FAKE_SSH_LOG"; then
        echo "a daemon was started after check-iperf failed:" >&2; cat "$FAKE_SSH_LOG" >&2; return 1
    fi
    : > "$FAKE_SSH_LOG"
    orch --start-delay 0 --duration 1 all --keep-going
    assert_contains "$RUN_OUT" "check-iperf had 2 failure(s); continuing (--keep-going)" || return 1
    grep -q 'iperf-orchestrator start-server' "$FAKE_SSH_LOG" \
        || { echo "--keep-going did not go on to start-servers: $RUN_OUT" >&2; return 1; }
}

# Without its script a host cannot run the round: run-tests stops there.
test_run_tests_stops_when_distribution_fails() {
    h2_down
    orch --start-delay 0 --duration 1 run-tests parallel
    assert_ne 0 "$RUN_RC" "run-tests with h2 unreachable" || return 1
    assert_contains "$RUN_OUT" "distribute-scripts failed on 1 host(s)" || return 1
    assert_not_contains "$RUN_OUT" "Mode: parallel" "no round should start" || return 1
}

# ...unless told to keep going, as all and start can be.
test_run_tests_keep_going_runs_the_rest() {
    h2_down
    orch --start-delay 0 --duration 1 run-tests parallel --keep-going
    assert_contains "$RUN_OUT" "continuing without the host(s) that failed distribute-scripts" || return 1
    assert_contains "$RUN_OUT" "Mode: parallel" "the round should run on h1" || return 1
}

# With every host up, nothing changes: each step exits 0 and says nothing
# about failures.
test_every_step_exits_zero_when_every_host_succeeds() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
    local step
    for step in check-iperf check-servers start-servers create-scripts distribute-scripts collect-results stop-servers stop "cleanup --yes"; do
        # shellcheck disable=SC2086
        orch $step
        assert_status 0 "$RUN_RC" "$step with every host up: $RUN_OUT" || return 1
        assert_not_contains "$RUN_OUT" "failure(s)" "$step" || return 1
    done
}

EXIT_TESTS=(
    test_start_servers_exits_nonzero_when_a_host_fails
    test_stop_servers_exits_nonzero_when_a_host_fails
    test_stop_exits_nonzero_when_a_host_fails
    test_distribute_scripts_exits_nonzero_when_a_host_fails
    test_collect_results_exits_nonzero_when_a_host_fails
    test_cleanup_exits_nonzero_when_a_host_fails
    test_check_iperf_exits_nonzero_when_a_host_is_not_ready
    test_check_servers_exits_nonzero_when_a_host_is_not_reached
    test_all_stops_at_check_iperf_when_a_host_is_not_ready
    test_run_tests_stops_when_distribution_fails
    test_run_tests_keep_going_runs_the_rest
    test_every_step_exits_zero_when_every_host_succeeds
)
for t in "${EXIT_TESTS[@]}"; do
    [ -n "${EXIT_ONLY:-}" ] && [ "$t" != "$EXIT_ONLY" ] && continue
    run_test "$t"
done

report_tests
