#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Tests for the mx-style live status ticker (one progress line per host,
# derived from the remote status files) and for the what-next hints that
# results-summary appends to its statistics.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

# An ssh shim whose answer to the progress probe differs per host:
#   h1 -> finished (status file ends in DONE)
#   h2 -> never started
#   h3 -> mid-run (status file shows the pair under test)
# progress_answer HOST ANSWER makes HOST answer ANSWER instead.
install_progress_fake_ssh() {
    install_fake_ssh   # provides the scp shim + baseline behaviors
    cat > "$FAKE_BIN/ssh" <<'SHIM'
#!/usr/bin/env bash
set -u
LOG="${FAKE_SSH_LOG:-$(dirname "$0")/calls.log}"
target=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) shift; [ $# -gt 0 ] && shift ;;
        -[a-zA-Z]) shift ;;
        *@*) target="$1"; shift; break ;;
        *) shift ;;
    esac
done
remote_cmd="$*"
host="${target#*@}"
printf 'ssh\t%s\t%s\n' "$host" "$remote_cmd" >> "$LOG"

case "$remote_cmd" in
    *"iperf_run_"*".status"*)
        if [ -f "$(dirname "$0")/progress_$host" ]; then
            cat "$(dirname "$0")/progress_$host"
            exit 0
        fi
        case "$host" in
            h1) printf '2|2026-08-19 10:00:12 DONE\n' ;;
            h2) echo 'NOT-STARTED' ;;
            h3) printf '1|2026-08-19 10:00:05 testing -> h1 [h1] (x1)\n' ;;
        esac
        exit 0 ;;
    *"iperf -v"*)
        echo "iperf version 2.1.9 (1 March 2023) pthreads"
        exit 0 ;;
    *"command -v mpstat"*)
        echo "yes"
        exit 0 ;;
    ": iperf-orchestrator check-server"*)
        exit 0 ;;
    *)
        exit 0 ;;
esac
SHIM
    chmod +x "$FAKE_BIN/ssh"
}

# ---- status ticker ---------------------------------------------------------

test_status_shows_one_progress_line_per_host() {
    write_server_list h1 h2 h3 >/dev/null
    install_progress_fake_ssh
    PATH="$FAKE_BIN:$PATH" run_orch status
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "Progress (run test-run):" || return 1
    assert_contains "$RUN_OUT" "DONE" "h1 should report DONE" || return 1
    assert_contains "$RUN_OUT" "NOT-STARTED" "h2 should report NOT-STARTED" || return 1
    assert_contains "$RUN_OUT" "testing -> h1" "h3 should echo its status line" || return 1
}

test_status_progress_shows_expected_totals() {
    write_server_list h1 h2 h3 >/dev/null
    install_progress_fake_ssh
    PATH="$FAKE_BIN:$PATH" run_orch status
    # 3 hosts, host-flows=1 -> each host owes 2 directed tests.
    assert_contains "$RUN_OUT" "2/2 tests" "finished host shows logs/expected" || return 1
    assert_contains "$RUN_OUT" "1/2 tests" "mid-run host shows logs/expected" || return 1
}

progress_answer() { printf '%s\n' "$2" > "$FAKE_BIN/progress_$1"; }

# The record run-tests writes as a run starts (IO-074): its mode, and the
# --single-server target if any.
record_run() {
    mkdir -p "$RESULTS_BASE/test-run"
    printf '%s\n' "$@" > "$RESULTS_BASE/test-run/.run_start"
}

# HOST's line in status's Progress block.
progress_line() { printf '%s\n' "$RUN_OUT" | sed -n '/^Progress (run/,$p' | grep -E "^ +$1 "; }

# A sequential-pair host's status file ends in DONE after each of its
# rounds; between them it is waiting, not done (IO-074).
test_status_sequential_pair_host_between_rounds_is_not_done() {
    write_server_list h1 h2 h3 >/dev/null
    install_progress_fake_ssh
    record_run mode=sequential-pair
    progress_answer h1 '1|2026-08-19 10:00:12 DONE'
    PATH="$FAKE_BIN:$PATH" run_orch status
    assert_status 0 "$RUN_RC" || return 1
    local line; line=$(progress_line h1)
    assert_not_contains "$line" "DONE" "h1 has a round to come: $line" || return 1
    assert_contains "$line" "WAITING" || return 1
    assert_contains "$line" "1/2 tests" || return 1
    # All of its rounds in: DONE.
    assert_contains "$(progress_line h3)" "1/2 tests" || return 1
    progress_answer h3 '2|2026-08-19 10:00:30 DONE'
    PATH="$FAKE_BIN:$PATH" run_orch status
    assert_contains "$(progress_line h3)" "DONE      2/2 tests" || return 1
    # Once the run has ended (.run_mode is written then), a host short of
    # its count is DONE with what it has: its other round never came.
    printf 'sequential-pair\n' > "$RESULTS_BASE/test-run/.run_mode"
    PATH="$FAKE_BIN:$PATH" run_orch status
    assert_contains "$(progress_line h1)" "DONE      1/2 tests" || return 1
}

# With --single-server each sender owes one test, and the target, which
# sends none, is shown as the target (IO-074).
test_status_single_server_shows_the_target_and_one_test_per_sender() {
    write_server_list h1 h2 h3 >/dev/null
    install_progress_fake_ssh
    record_run mode=sequential-host single_server=h1
    progress_answer h1 NOT-STARTED
    progress_answer h2 '1|2026-08-19 10:00:12 DONE'
    progress_answer h3 '0|2026-08-19 10:00:05 testing -> h1 [h1] (x1)'
    PATH="$FAKE_BIN:$PATH" run_orch status
    assert_status 0 "$RUN_RC" || return 1
    local line; line=$(progress_line h1)
    assert_not_contains "$line" "NOT-STARTED" "the target: $line" || return 1
    assert_contains "$line" "TARGET    receiving from 2 host(s)" || return 1
    assert_contains "$(progress_line h2)" "DONE      1/1 tests" || return 1
    assert_contains "$(progress_line h3)" "RUNNING   0/1 tests" || return 1
    printf 'sequential-host\n' > "$RESULTS_BASE/test-run/.run_mode"
    PATH="$FAKE_BIN:$PATH" run_orch status
    assert_contains "$(progress_line h1)" "TARGET    received from 2 host(s)" || return 1
}

# The same through real runs (sandbox ssh): run-tests records the mode as
# it starts, and status reads each finished host and the target rightly.
test_status_after_sequential_pair_and_single_server_runs() {
    install_sandbox_ssh
    write_server_list h1 h2 h3 >/dev/null
    PATH="$FAKE_BIN:$PATH" run_orch --duration 1 run-tests sequential-pair
    assert_status 0 "$RUN_RC" "sequential-pair: $RUN_OUT" || return 1
    assert_eq "mode=sequential-pair" "$(cat "$RESULTS_BASE/test-run/.run_start")" || return 1
    PATH="$FAKE_BIN:$PATH" run_orch status
    local h
    for h in h1 h2 h3; do
        assert_contains "$(progress_line $h)" "DONE      2/2 tests" || return 1
    done
    PATH="$FAKE_BIN:$PATH" run_orch --run-id one --start-delay 0 --duration 1 --single-server h1 run-tests sequential-host
    assert_status 0 "$RUN_RC" "single-server: $RUN_OUT" || return 1
    assert_eq "mode=sequential-host
single_server=h1" "$(cat "$RESULTS_BASE/one/.run_start")" || return 1
    PATH="$FAKE_BIN:$PATH" run_orch --run-id one status
    assert_contains "$(progress_line h1)" "TARGET    received from 2 host(s)" || return 1
    assert_contains "$(progress_line h2)" "DONE      1/1 tests" || return 1
    assert_contains "$(progress_line h3)" "DONE      1/1 tests" || return 1
}

# A rolling run has no count to reach (no /N); a host is RUNNING with its
# count so far until its loop writes DONE (IO-061).
test_status_reads_a_rolling_run() {
    write_server_list h1 h2 h3 >/dev/null
    install_progress_fake_ssh
    record_run mode=rolling
    progress_answer h1 '5|2026-08-19 10:00:00 START h1 rolling'
    progress_answer h2 '3|2026-08-19 10:05:02 DONE'
    progress_answer h3 '2|2026-08-19 10:01:00 INTERRUPTED'
    PATH="$FAKE_BIN:$PATH" run_orch status
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$(progress_line h1)" "RUNNING   5 tests so far" || return 1
    assert_contains "$(progress_line h2)" "DONE      3 tests" || return 1
    assert_contains "$(progress_line h3)" "INTERRUPTED 2 tests" || return 1
    assert_not_contains "$(printf '%s\n' "$RUN_OUT" | sed -n '/^Progress (run/,$p')" "/" "no expected total" || return 1
}

# Through a real rolling run (sandbox ssh): once it has ended, every host
# is DONE, the one with no enabled peers (a blank grid row) too (IO-061).
test_status_shows_a_finished_rolling_run_as_done() {
    install_sandbox_ssh
    cat > "$IPERF_SERVERS" <<'EOF'
src\dst,h1,h2,h3
h1,,x,
h2,x,,
h3,,,
EOF
    PATH="$FAKE_BIN:$PATH" run_orch --duration 1 --total-time 2 run-tests rolling
    assert_status 0 "$RUN_RC" "rolling: $RUN_OUT" || return 1
    PATH="$FAKE_BIN:$PATH" run_orch status
    local h line
    for h in h1 h2 h3; do
        line=$(progress_line $h)
        assert_contains "$line" "DONE" "$h after the run" || return 1
        assert_not_contains "$line" "/" "$h: no expected total" || return 1
    done
    assert_contains "$(progress_line h3)" "DONE      0 tests" || return 1
}

test_status_progress_skipped_without_a_run() {
    # No explicit run-id and no latest symlink: nothing to probe.
    write_server_list h1 h2 >/dev/null
    install_progress_fake_ssh
    RUN_OUT="$(env -u IPERF_RUN_ID PATH="$FAKE_BIN:$PATH" bash "$ORCH" status 2>&1)"
    RUN_RC=$?
    assert_status 0 "$RUN_RC" || return 1
    assert_not_contains "$RUN_OUT" "Progress (run" || return 1
}

test_status_mentions_plan_file_state() {
    run_orch status
    assert_contains "$RUN_OUT" "Plan file:" || return 1
}

# ---- results-summary hints -------------------------------------------------

_write_results_csv() {
    # _write_results_csv <mbps triplets: src dst mbps>...
    local out="$RESULTS_BASE/test-run/iperf_results.csv"
    mkdir -p "$RESULTS_BASE/test-run"
    echo "timestamp,source,target,status,protocol,duration_s,parallel_streams,bind_iface,bind_ip,bytes_transferred,bps,mbps,src_port,dst_port,pair_a,pair_b,filename,error,test_start" > "$out"
    while [ $# -ge 3 ]; do
        echo "x,$1,$2,OK,TCP,10,1,,,1,1,$3,5,5001,$1,$2,f,," >> "$out"
        shift 3
    done
}

test_summary_hints_flag_a_slow_outlier_pair() {
    _write_results_csv h1 h2 940.0 h2 h1 900.0 h1 h3 100.0 h3 h1 920.0
    run_orch results-summary
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "What next:" || return 1
    assert_contains "$RUN_OUT" "below" "should call out the below-median pair" || return 1
    assert_contains "$RUN_OUT" "sequential-pair" || return 1
}

test_summary_hints_suggest_raising_a_clean_load() {
    _write_results_csv h1 h2 1000.0 h2 h1 995.0 h1 h3 1005.0 h3 h1 998.0
    run_orch results-summary
    assert_contains "$RUN_OUT" "What next:" || return 1
    assert_contains "$RUN_OUT" "Raise the load" || return 1
}

test_summary_hints_flag_cpu_bound_hosts() {
    _write_results_csv h1 h2 1000.0 h2 h1 995.0
    mkdir -p "$RESULTS_BASE/test-run"
    {
        echo "host,source,n_cpus,peak_total_pct,mean_total_pct,peak_softirq_pct,peak_softirq_cpu,peak_sys_pct,peak_user_pct,peak_idle_floor_pct,filename"
        echo "h2,mpstat,8,96.5,70.0,40.0,3,30.0,20.0,2.0,cpu_h2.log"
    } > "$RESULTS_BASE/test-run/cpu_summary.csv"
    run_orch results-summary
    assert_contains "$RUN_OUT" "h2 peaked at 96% CPU" || return 1
    assert_contains "$RUN_OUT" "CPU-bound" || return 1
}

# one_line TEXT: TEXT with its line breaks and runs of spaces folded, so
# a wrapped hint can be matched whole.
one_line() { printf '%s' "$1" | tr -s ' \n' '  '; }

test_summary_hints_flag_the_slower_of_two_directions() {
    # IO-052: with two directions the nearest-rank median is the slower
    # one, so "below half the median" could never fire. One direction at
    # a third of the other is flagged against the fastest.
    _write_results_csv h1 h2 4885 h2 h1 13966
    run_orch results-summary
    assert_status 0 "$RUN_RC" || return 1
    local out; out=$(one_line "$RUN_OUT")
    assert_contains "$out" "What next:" || return 1
    assert_contains "$out" "the slowest direction (h1 -> h2 at 4885 Mbps) runs below half the fastest (13966 Mbps)" || return 1
}

test_summary_hints_do_not_call_a_fabric_with_a_failure_clean() {
    # IO-052: one direction measured, the other produced no number. The
    # spread of one value is 0, but that is no clean fabric.
    _write_results_csv h1 h2 1000 h2 h1 ""
    run_orch results-summary
    assert_status 0 "$RUN_RC" || return 1
    local out; out=$(one_line "$RUN_OUT")
    assert_contains "$out" "1 direction(s) produced no measurement" || return 1
    assert_not_contains "$out" "the fabric is clean" || return 1
}

_write_cpu_summary() {
    # _write_cpu_summary <cpu_summary.csv data rows>...
    mkdir -p "$RESULTS_BASE/test-run"
    {
        echo "host,source,n_cpus,peak_total_pct,mean_total_pct,peak_softirq_pct,peak_softirq_cpu,peak_sys_pct,peak_user_pct,peak_idle_floor_pct,filename"
        printf '%s\n' "$@"
    } > "$RESULTS_BASE/test-run/cpu_summary.csv"
}

test_summary_hints_flag_one_saturated_cpu() {
    # IO-053: h2's CPU 0 spent 97.77% in softirq while the host as a whole
    # peaked at 19.52%. The whole-host rule (85%) misses it; the per-core
    # columns do not.
    _write_results_csv h1 h2 1000.0 h2 h1 995.0
    _write_cpu_summary "h2,mpstat,16,19.52,14.2,97.77,0,9.64,3.56,1.53,cpu_h2.log"
    run_orch results-summary
    local out; out=$(one_line "$RUN_OUT")
    assert_contains "$out" "CPU 0 of h2 reached 98% softirq" || return 1
    assert_contains "$out" "the host as a whole peaked at 20%" || return 1
    assert_contains "$out" "may be capped by that one CPU" || return 1
}

test_summary_hints_judge_a_proc_stat_host_on_the_whole_host() {
    # IO-053: a /proc/stat host has no per-core columns; at 40% for the
    # whole host it gets no CPU hint.
    _write_results_csv h1 h2 1000.0 h2 h1 995.0
    _write_cpu_summary "h2,proc_stat,,40.0,30.0,,,10.0,20.0,,cpu_h2.log"
    run_orch results-summary
    assert_status 0 "$RUN_RC" || return 1
    assert_not_contains "$RUN_OUT" "cpu_summary.csv" "no CPU hint for a 40% /proc/stat host" || return 1
}

test_summary_stats_still_lead_the_output() {
    _write_results_csv h1 h2 500.0 h2 h1 400.0
    run_orch results-summary
    assert_contains "$RUN_OUT" "Throughput summary across 2 measured directions" || return 1
    assert_contains "$RUN_OUT" "Slowest 5" || return 1
}

# ---- runner ----------------------------------------------------------------

run_test test_status_shows_one_progress_line_per_host
run_test test_status_progress_shows_expected_totals
run_test test_status_sequential_pair_host_between_rounds_is_not_done
run_test test_status_single_server_shows_the_target_and_one_test_per_sender
run_test test_status_after_sequential_pair_and_single_server_runs
run_test test_status_reads_a_rolling_run
run_test test_status_shows_a_finished_rolling_run_as_done
run_test test_status_progress_skipped_without_a_run
run_test test_status_mentions_plan_file_state
run_test test_summary_hints_flag_a_slow_outlier_pair
run_test test_summary_hints_suggest_raising_a_clean_load
run_test test_summary_hints_flag_cpu_bound_hosts
run_test test_summary_hints_flag_the_slower_of_two_directions
run_test test_summary_hints_do_not_call_a_fabric_with_a_failure_clean
run_test test_summary_hints_flag_one_saturated_cpu
run_test test_summary_hints_judge_a_proc_stat_host_on_the_whole_host
run_test test_summary_stats_still_lead_the_output

report_tests
