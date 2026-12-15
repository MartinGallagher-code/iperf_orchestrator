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

# ---- process and summarize (IO-077) ----------------------------------------
#
# Every step of process runs whatever an earlier one did, and process exits
# 1 if any failed, naming each in its last line; summarize the same, with
# results-summary. On 2.13.2 their status was that of their last step, so
# a heatmap that was never drawn, or a host never collected, exited 0.

# A finished round on two sandboxed hosts, so that there are logs to
# collect. --duration 10 is the interval the sandbox's iperf reports.
round_done() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    orch --start-delay 0 --duration 10 run-tests parallel
    assert_status 0 "$RUN_RC" "the round: $RUN_OUT" || return 1
}

# python3 without its site directories: the standard library, which every
# other analysis step needs, and no numpy or matplotlib for make-heatmap.
python_without_numpy() {
    printf '#!/bin/sh\nexec %s -S "$@"\n' "$(command -v python3)" > "$FAKE_BIN/python3-no-numpy"
    chmod +x "$FAKE_BIN/python3-no-numpy"
    printf '%s' "$FAKE_BIN/python3-no-numpy"
}

test_process_and_summarize_exit_1_when_make_heatmap_fails() {
    round_done || return 1
    local py cmd; py=$(python_without_numpy)
    for cmd in process summarize; do
        orch --python "$py" "$cmd"
        assert_status 1 "$RUN_RC" "$cmd with no numpy: $RUN_OUT" || return 1
        assert_contains "$(printf '%s\n' "$RUN_OUT" | tail -n 1)" "WARN: $cmd: 1 step(s) failed: make-heatmap" "$cmd's last line" || return 1
    done
    # summarize still prints the pivot and the summary it could make.
    assert_contains "$RUN_OUT" "Rows = source (sender)" "summarize's pivot" || return 1
    assert_contains "$RUN_OUT" "Throughput summary across" "summarize's summary" || return 1
}

test_process_exits_1_when_collect_fails_on_a_host() {
    round_done || return 1
    echo h2 > "$FAKE_BIN/unreachable"
    orch process
    assert_status 1 "$RUN_RC" "process with h2 unreachable: $RUN_OUT" || return 1
    assert_contains "$(printf '%s\n' "$RUN_OUT" | tail -n 1)" "collect-results (h2)" "process's last line" || return 1
}

# ...and a process whose every step succeeds still exits 0. make-heatmap
# needs numpy and matplotlib (the Python 3.6 job has neither).
test_process_exits_0_when_every_step_succeeds() {
    if ! python3 -c 'import numpy, matplotlib' 2>/dev/null; then
        echo "    SKIP test_process_exits_0_when_every_step_succeeds: no numpy/matplotlib"
        return 0
    fi
    round_done || return 1
    local cmd
    for cmd in process summarize; do
        orch "$cmd"
        assert_status 0 "$RUN_RC" "$cmd: $RUN_OUT" || return 1
        assert_not_contains "$RUN_OUT" "step(s) failed" "$cmd" || return 1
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
    test_process_and_summarize_exit_1_when_make_heatmap_fails
    test_process_exits_1_when_collect_fails_on_a_host
    test_process_exits_0_when_every_step_succeeds
)
for t in "${EXIT_TESTS[@]}"; do
    [ -n "${EXIT_ONLY:-}" ] && [ "$t" != "$EXIT_ONLY" ] && continue
    run_test "$t"
done

report_tests
