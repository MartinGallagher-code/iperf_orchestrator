#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Tests for the `run-tests` subcommand and its three execution modes:
#   parallel         (sync-start, all hosts simultaneously)
#   sequential-host  (one host at a time)
#   sequential-pair  (one pair at a time, single-target arg)

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

prep_workflow() {
    install_fake_ssh
    write_server_list "$@" >/dev/null
    PATH="$FAKE_BIN:$PATH" run_orch create-scripts >/dev/null 2>&1
    PATH="$FAKE_BIN:$PATH" run_orch distribute-scripts >/dev/null 2>&1
    : > "$FAKE_SSH_LOG"
}

# Match only the run_iperf_<host>_<run-id>.sh dispatch lines of hosts that
# send. Since IO-055 a sequential round also runs the script of each host
# that only receives in it, as "<script> <start> '' receive", to sample its
# CPU; receive_dispatch_count counts those.
run_iperf_dispatch_count() {
    grep -E "run_iperf_[^[:space:]]+\.sh'[[:space:]]+[0-9]+" "$FAKE_SSH_LOG" | grep -vc " '' receive\$"
}
receive_dispatch_count() {
    grep -cE "run_iperf_[^[:space:]]+\.sh'[[:space:]]+[0-9]+ '' receive\$" "$FAKE_SSH_LOG"
}

run_with_fake_path() {
    PATH="$FAKE_BIN:$PATH" run_orch "$@"
}

test_run_tests_unknown_mode_is_rejected() {
    prep_workflow alpha bravo
    run_with_fake_path run-tests gibberish
    assert_status 1 "$RUN_RC" "unknown mode should die" || return 1
    # Refused as an argument, as run and start refuse one (IO-035).
    assert_contains "$RUN_OUT" "run-tests: unknown argument: gibberish" || return 1
}

test_run_tests_parallel_default_mode() {
    prep_workflow alpha bravo charlie
    run_with_fake_path --start-delay=0 run-tests
    assert_status 0 "$RUN_RC" "parallel mode should succeed" || return 1
    local n
    n=$(run_iperf_dispatch_count)
    assert_eq "3" "$n" "should ssh to all 3 hosts" || return 1
    [ -f "$RESULTS_BASE/$IPERF_RUN_ID/.run_mode" ] || return 1
    [ "$(cat "$RESULTS_BASE/$IPERF_RUN_ID/.run_mode")" = "parallel" ] || {
        echo "expected .run_mode=parallel" >&2; return 1
    }
}

test_run_tests_parallel_uses_synchronized_start() {
    prep_workflow a b c
    run_with_fake_path --start-delay=5 run-tests parallel
    assert_status 0 "$RUN_RC" || return 1
    local times
    times=$(grep -oE "run_iperf_[^[:space:]]+\.sh' [0-9]+" "$FAKE_SSH_LOG" | awk '{print $2}' | sort -u | wc -l)
    assert_eq "1" "$times" "all parallel invocations should share one start_time" || return 1
}

test_run_tests_sequential_host_mode() {
    prep_workflow a b c
    run_with_fake_path run-tests sequential-host
    assert_status 0 "$RUN_RC" "sequential-host should succeed" || return 1
    local n
    n=$(run_iperf_dispatch_count)
    assert_eq "3" "$n" || return 1
    # Each host's round: the other two receive, and are sampled (IO-055).
    assert_eq "6" "$(receive_dispatch_count)" "receivers sampled in each round" || return 1
    if ! grep -qE "run_iperf_[^[:space:]]+\.sh' 0$" "$FAKE_SSH_LOG"; then
        echo "expected start_time=0 in sequential-host invocations" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    fi
    [ "$(cat "$RESULTS_BASE/$IPERF_RUN_ID/.run_mode")" = "sequential-host" ] || return 1
}

test_run_tests_sequential_pair_mode() {
    prep_workflow h0 h1 h2 h3
    run_with_fake_path run-tests sequential-pair
    assert_status 0 "$RUN_RC" "sequential-pair should succeed" || return 1
    local n
    n=$(run_iperf_dispatch_count)
    # Full mesh: 4 hosts -> 4*3 = 12 directed edges, one per round.
    assert_eq "12" "$n" "4 hosts -> 12 directed edges" || return 1
    assert_eq "12" "$(receive_dispatch_count)" "each round's receiver is sampled (IO-055)" || return 1
    if ! grep -qE "run_iperf_[^[:space:]]+\.sh' 0 '" "$FAKE_SSH_LOG"; then
        echo "expected SINGLE_TARGET arg in sequential-pair calls" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    fi
    [ "$(cat "$RESULTS_BASE/$IPERF_RUN_ID/.run_mode")" = "sequential-pair" ] || return 1
}

test_run_tests_dies_with_no_server_list() {
    install_fake_ssh
    unset IPERF_SERVERS
    PATH="$FAKE_BIN:$PATH" run_orch --servers /nope.txt run-tests parallel
    assert_ne 0 "$RUN_RC" "should fail without server list" || return 1
}

test_run_tests_writes_per_host_logs() {
    prep_workflow a b c
    run_with_fake_path --start-delay=0 run-tests parallel >/dev/null
    for h in a b c; do
        assert_file_exists "$RESULTS_BASE/$IPERF_RUN_ID/logs/run_$h.log" \
            "missing per-host log for $h" || return 1
    done
}

test_run_tests_sequential_host_runs_in_order() {
    prep_workflow first second third
    run_with_fake_path run-tests sequential-host >/dev/null
    local order
    order=$(grep -E "run_iperf_[^[:space:]]+\.sh'[[:space:]]+[0-9]+" "$FAKE_SSH_LOG" \
            | grep -v " '' receive\$" | awk -F'\t' '{print $2}')
    local expected="first
second
third"
    assert_eq "$expected" "$order" "sequential-host should visit hosts in list order" || return 1
}

test_run_tests_rolling_mode_dispatches_per_host_loop() {
    install_fake_ssh
    write_server_list a b c >/dev/null
    run_with_fake_path --total-time 1 --duration 1 run-tests rolling
    assert_status 0 "$RUN_RC" "rolling mode should succeed" || return 1
    # One ssh per host, each carrying the inline probe script (look for END_TIME).
    local n
    n=$(grep -c "END_TIME=" "$FAKE_SSH_LOG")
    assert_eq "3" "$n" "rolling should dispatch one inline probe per host" || return 1
    [ -f "$RESULTS_BASE/$IPERF_RUN_ID/.run_mode" ] || return 1
    [ "$(cat "$RESULTS_BASE/$IPERF_RUN_ID/.run_mode")" = "rolling" ] || {
        echo "expected .run_mode=rolling" >&2; return 1
    }
}

run_test test_run_tests_unknown_mode_is_rejected
test_run_tests_rolling_passes_perf_flags_to_iperf() {
    install_fake_ssh
    write_server_list a b c >/dev/null
    IPERF_BANDWIDTH=500M IPERF_LENGTH=64K \
        run_with_fake_path --total-time 1 --duration 1 run-tests rolling
    assert_status 0 "$RUN_RC" || return 1
    grep -q -- '-b 500M' "$FAKE_SSH_LOG" || {
        echo "rolling probe should include -b 500M in iperf -c" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    }
    grep -q -- '-l 64K' "$FAKE_SSH_LOG" || {
        echo "rolling probe should include -l 64K" >&2
        return 1
    }
}

test_run_tests_rolling_passes_streams_to_iperf() {
    install_fake_ssh
    write_server_list a b c >/dev/null
    IPERF_STREAMS=4 \
        run_with_fake_path --total-time 1 --duration 1 run-tests rolling
    assert_status 0 "$RUN_RC" || return 1
    grep -qE '[-]P[[:space:]]+4' "$FAKE_SSH_LOG" || {
        echo "rolling probe should include -P 4 in iperf -c" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    }
    grep -q 'parallel=4' "$FAKE_SSH_LOG" || {
        echo "rolling probe header should report parallel=4" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    }
}

run_test test_run_tests_rolling_mode_dispatches_per_host_loop
run_test test_run_tests_rolling_passes_perf_flags_to_iperf
run_test test_run_tests_rolling_passes_streams_to_iperf
test_run_tests_rolling_header_marks_logs_one_way() {
    # Each rolling probe is a single one-way iperf -c, and its log header
    # must say so: without full_duplex=0, parse-csv falls back to the legacy
    # two-direction parse and invents a DIRECTION_MISSING row per probe.
    install_fake_ssh
    write_server_list a b >/dev/null
    run_with_fake_path --total-time 1 --duration 1 run-tests rolling
    assert_status 0 "$RUN_RC" || return 1
    grep -qE '# pair_a=.* full_duplex=0' "$FAKE_SSH_LOG" || {
        echo "rolling probe header should carry full_duplex=0" >&2
        grep 'pair_a=' "$FAKE_SSH_LOG" >&2; return 1
    }
}

test_run_tests_rolling_embeds_bind_resolver() {
    install_fake_ssh
    write_server_list a b c >/dev/null
    IPERF_BIND="eth0" \
        run_with_fake_path --total-time 1 --duration 1 run-tests rolling
    assert_status 0 "$RUN_RC" || return 1
    grep -q 'BIND_RAW="eth0"' "$FAKE_SSH_LOG" || {
        echo "rolling probe should set BIND_RAW=\"eth0\"" >&2
        cat "$FAKE_SSH_LOG" >&2; return 1
    }
    grep -q 'ip -o -4 addr show' "$FAKE_SSH_LOG" || {
        echo "rolling probe should embed the ip-addr resolver" >&2; return 1
    }
    grep -q 'no interface matched' "$FAKE_SSH_LOG" || {
        echo "rolling probe should include the no-match error path" >&2; return 1
    }
    grep -qE 'iperf -c .*\$BIND_ARG' "$FAKE_SSH_LOG" || {
        echo "rolling iperf invocation should reference \$BIND_ARG" >&2
        grep 'iperf -c' "$FAKE_SSH_LOG" >&2; return 1
    }
}

test_run_tests_rolling_writes_cmd_and_traps_failures() {
    install_fake_ssh
    write_server_list a b >/dev/null
    run_with_fake_path --total-time 1 --duration 1 run-tests rolling
    assert_status 0 "$RUN_RC" || return 1
    # As in the generated run scripts, the assignment may carry the
    # optional timeout wrapper prefix ahead of iperf.
    grep -qE 'cmd=".*iperf -c \$conn_ip' "$FAKE_SSH_LOG" || {
        echo "rolling probe should build cmd= string for the log" >&2
        cat "$FAKE_SSH_LOG" >&2; return 1
    }
    grep -q 'echo "# cmd: \$cmd"' "$FAKE_SSH_LOG" || {
        echo "rolling probe should write '# cmd:' line into log" >&2; return 1
    }
    grep -q '\[FAIL\] ' "$FAKE_SSH_LOG" || {
        echo "rolling probe should surface [FAIL] on errors" >&2; return 1
    }
    grep -q 'connect failed' "$FAKE_SSH_LOG" || {
        echo "rolling probe should include error-token grep" >&2; return 1
    }
}

test_run_tests_rolling_omits_bind_when_unset() {
    install_fake_ssh
    write_server_list a b c >/dev/null
    run_with_fake_path --total-time 1 --duration 1 run-tests rolling
    assert_status 0 "$RUN_RC" || return 1
    grep -q 'BIND_RAW=""' "$FAKE_SSH_LOG" || {
        echo "rolling probe should set BIND_RAW=\"\" when --bind not given" >&2
        grep BIND_RAW "$FAKE_SSH_LOG" >&2; return 1
    }
}
run_test test_run_tests_rolling_embeds_bind_resolver
run_test test_run_tests_rolling_header_marks_logs_one_way
run_test test_run_tests_rolling_omits_bind_when_unset
run_test test_run_tests_rolling_writes_cmd_and_traps_failures

test_run_tests_rolling_embeds_peer_conn_ips_when_bind_set() {
    # With --bind, the rolling heredoc gets a PEER_CONN_IPS associative
    # array populated by _resolve_peer_bind_ips, and iperf -c connects
    # to the resolved data-plane IP per peer instead of the login IP.
    install_fake_ssh
    write_server_list alpha bravo charlie >/dev/null
    IPERF_BIND="eth0" \
        run_with_fake_path --total-time 1 --duration 1 run-tests rolling
    assert_status 0 "$RUN_RC" || return 1
    grep -q 'declare -A PEER_CONN_IPS=' "$FAKE_SSH_LOG" || {
        echo "rolling probe should declare PEER_CONN_IPS" >&2
        cat "$FAKE_SSH_LOG" >&2; return 1
    }
    grep -qE '\["(alpha|bravo|charlie)"\]="10\.99\.0\.[0-9]+"' "$FAKE_SSH_LOG" || {
        echo "PEER_CONN_IPS should map peer names to resolved IPs" >&2
        return 1
    }
    grep -qF 'conn_ip=${PEER_CONN_IPS["$target"]:-$target}' "$FAKE_SSH_LOG" || {
        echo "rolling loop should look up conn_ip per target" >&2; return 1
    }
    grep -qF 'iperf -c "$conn_ip"' "$FAKE_SSH_LOG" || {
        echo "rolling iperf -c should use \$conn_ip, not \$target" >&2
        grep 'iperf -c' "$FAKE_SSH_LOG" >&2; return 1
    }
}
run_test test_run_tests_rolling_embeds_peer_conn_ips_when_bind_set

# ---- --single-server: the all->one incast round --------------------------

test_single_server_runs_every_other_host_against_one_target() {
    prep_workflow a b c d
    run_with_fake_path --start-delay=0 --single-server c run-tests sequential-host
    assert_status 0 "$RUN_RC" "single-server round should succeed" || return 1
    local n
    n=$(run_iperf_dispatch_count)
    # 4 hosts, one of them the target: the other 3 send to it, in one round.
    assert_eq "3" "$n" "every host but the target should dispatch" || return 1
    # The target itself must not run a client against itself. Match only
    # dispatch lines (script + start_time): run-tests re-runs create- and
    # distribute-scripts, so every host's script is named in the log by
    # the scp/chmod setup regardless of who ends up sending. Since IO-055
    # it runs its script once, to receive: sampling its CPU, no client.
    if grep -E "run_iperf_c_[^[:space:]]+\.sh'[[:space:]]+[0-9]+" "$FAKE_SSH_LOG" | grep -qv " '' receive\$"; then
        echo "the target should not run its own client script" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    fi
    assert_eq "1" "$(receive_dispatch_count)" "the target runs its script once, to receive" || return 1
    # Every dispatch carries the single target as SINGLE_TARGET.
    local targeted
    targeted=$(grep -cE "run_iperf_[^[:space:]]+\.sh' [0-9]+ 'c'" "$FAKE_SSH_LOG")
    assert_eq "3" "$targeted" "each sender should be given 'c' as its target" || return 1
    [ "$(cat "$RESULTS_BASE/$IPERF_RUN_ID/.run_mode")" = "sequential-host" ] || return 1
}

test_single_server_uses_a_synchronized_start() {
    # The whole point is incast: the flows have to overlap, so the round
    # shares one future start_time the way parallel mode does, rather
    # than the 0 that sequential-host uses.
    prep_workflow a b c
    run_with_fake_path --start-delay=5 --single-server a run-tests sequential-host
    assert_status 0 "$RUN_RC" || return 1
    local times
    times=$(grep -oE "run_iperf_[^[:space:]]+\.sh' [0-9]+" "$FAKE_SSH_LOG" | awk '{print $2}' | sort -u)
    local count
    count=$(printf '%s\n' "$times" | wc -l)
    assert_eq "1" "$count" "all senders should share one start_time" || return 1
    [ "$times" -gt 0 ] || {
        echo "expected a future start_time, got $times" >&2; return 1
    }
}

test_single_server_rejects_a_host_not_in_the_list() {
    prep_workflow a b c
    run_with_fake_path --single-server nosuchhost run-tests sequential-host
    assert_ne 0 "$RUN_RC" "unknown target should die" || return 1
    assert_contains "$RUN_OUT" "not in the server list" || return 1
}

test_single_server_rejects_other_modes() {
    prep_workflow a b c
    run_with_fake_path --single-server a run-tests parallel
    assert_ne 0 "$RUN_RC" "--single-server outside sequential-host should die" || return 1
    assert_contains "$RUN_OUT" "only applies to sequential-host" || return 1
}
# The run directories under RESULTS_BASE, one per line ('latest' aside).
run_dirs() {
    (cd "$RESULTS_BASE" && for d in *; do
        [ "$d" = latest ] || [ ! -d "$d" ] || printf '%s\n' "$d"
    done)
}

# create-scripts, distribute-scripts, then run-tests without --run-id
# make one run: run-tests runs the run the first two staged (IO-046).
test_run_tests_runs_the_run_create_scripts_staged() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    unset IPERF_RUN_ID
    run_with_fake_path create-scripts
    assert_status 0 "$RUN_RC" "create-scripts: $RUN_OUT" || return 1
    sleep 1
    run_with_fake_path distribute-scripts
    assert_status 0 "$RUN_RC" "distribute-scripts: $RUN_OUT" || return 1
    sleep 1
    run_with_fake_path --start-delay 0 run-tests
    assert_status 0 "$RUN_RC" "run-tests: $RUN_OUT" || return 1
    local runs; runs=$(run_dirs)
    assert_eq 1 "$(printf '%s\n' "$runs" | grep -c .)" "run directories: $runs" || return 1
    assert_contains "$RUN_OUT" "Run ID: $runs (staged by create-scripts)" || return 1
    [ -f "$RESULTS_BASE/$runs/.run_mode" ] || {
        echo "the staged run did not have its round" >&2; return 1
    }
    local mine others
    mine=$(cd "$REMOTE_DIR" && ls | grep -c "^run_iperf_.*_$runs\.sh\$")
    others=$(cd "$REMOTE_DIR" && ls | grep '^run_iperf_' | grep -v "_$runs\.sh\$")
    assert_eq 2 "$mine" "this run's scripts in REMOTE_DIR" || return 1
    assert_eq "" "$others" "scripts of another run in REMOTE_DIR" || return 1
}

# A run that has had its round is not run again: two run-tests in a row
# make two runs, and --run-id still chooses the run.
test_run_tests_after_a_round_or_with_run_id_starts_a_new_run() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    unset IPERF_RUN_ID
    run_with_fake_path --start-delay 0 run-tests
    assert_status 0 "$RUN_RC" "first run-tests: $RUN_OUT" || return 1
    sleep 1
    run_with_fake_path --start-delay 0 run-tests
    assert_status 0 "$RUN_RC" "second run-tests: $RUN_OUT" || return 1
    assert_not_contains "$RUN_OUT" "staged by create-scripts" || return 1
    assert_eq 2 "$(run_dirs | grep -c .)" "run directories: $(run_dirs)" || return 1
    sleep 1
    run_with_fake_path create-scripts
    assert_status 0 "$RUN_RC" "create-scripts: $RUN_OUT" || return 1
    run_with_fake_path --start-delay 0 --run-id mine run-tests
    assert_status 0 "$RUN_RC" "run-tests --run-id: $RUN_OUT" || return 1
    assert_not_contains "$RUN_OUT" "staged by create-scripts" || return 1
    [ -f "$RESULTS_BASE/mine/.run_mode" ] || {
        echo "--run-id mine did not have the round" >&2; return 1
    }
    assert_eq 4 "$(run_dirs | grep -c .)" "run directories: $(run_dirs)" || return 1
}

run_test test_single_server_runs_every_other_host_against_one_target
run_test test_single_server_uses_a_synchronized_start
run_test test_single_server_rejects_a_host_not_in_the_list
run_test test_single_server_rejects_other_modes

# ---- sequential rounds, run for real (sandbox ssh) ------------------------

# The sandbox ssh runs the generated run scripts, with stand-in iperf and
# mpstat; its mpstat prints one 'all' sample per run.
sandbox_hosts() {
    install_sandbox_ssh
    write_server_list "$@" >/dev/null
}

# A sequential-pair host runs its script once per target. Every round's
# CPU samples and session output are kept, not only the last (IO-054).
# Since IO-055 it is sampled in the rounds it receives in too: h1 sends in
# two rounds and receives in two.
test_sequential_pair_keeps_every_rounds_cpu_samples_and_run_log() {
    sandbox_hosts h1 h2 h3
    run_with_fake_path --duration 1 run-tests sequential-pair
    assert_status 0 "$RUN_RC" "sequential-pair: $RUN_OUT" || return 1
    run_with_fake_path collect-results
    assert_status 0 "$RUN_RC" "collect-results: $RUN_OUT" || return 1
    local rd="$RESULTS_BASE/$IPERF_RUN_ID"
    local cpu="$rd/cpu_h1_$IPERF_RUN_ID.log" runlog="$rd/logs/run_h1.log"
    assert_file_exists "$cpu" || return 1
    assert_eq 4 "$(grep -c ' all ' "$cpu")" "h1's CPU log: a sample from each of its four rounds" || return 1
    assert_contains "$(cat "$runlog")" "h1 -> h2 ===" "h1's run log names its round to h2" || return 1
    assert_contains "$(cat "$runlog")" "h1 -> h3 ===" "h1's run log names its round to h3" || return 1
}

# Each round samples the host receiving in it as well as its sender
# (IO-055): on two hosts, each host's CPU log holds the round it sent in
# and the round it received in, and its run log names both.
test_sequential_pair_samples_the_receiving_host() {
    sandbox_hosts h1 h2
    run_with_fake_path --duration 1 run-tests sequential-pair
    assert_status 0 "$RUN_RC" "sequential-pair: $RUN_OUT" || return 1
    run_with_fake_path collect-results
    assert_status 0 "$RUN_RC" "collect-results: $RUN_OUT" || return 1
    local rd="$RESULTS_BASE/$IPERF_RUN_ID" h other
    for h in h1 h2; do
        other=h2; [ "$h" = h2 ] && other=h1
        assert_eq 2 "$(grep -c ' all ' "$rd/cpu_${h}_$IPERF_RUN_ID.log")" \
            "$h's CPU log: its sending round and its receiving round" || return 1
        assert_eq 2 "$(grep -c "^# host=$h\$" "$rd/cpu_${h}_$IPERF_RUN_ID.log")" "$h: two sampling runs" || return 1
        assert_contains "$(cat "$rd/logs/run_$h.log")" "$other -> $h (receiving: CPU samples only)" || return 1
        # Receiving starts no client and leaves the status file to the
        # host's own round: one START, one DONE.
        assert_eq 1 "$(grep -c ' DONE$' "$rd/iperf_run_${h}_$IPERF_RUN_ID.status")" "$h's status file" || return 1
    done
    assert_eq 2 "$(wc -l < "$SANDBOX_ROOT/iperf_clients.log")" "one client per directed pair" || return 1
}

# With --single-server the target, which receives every test of the run,
# is sampled for the round and has a row in cpu_summary.csv (IO-055).
test_single_server_target_has_a_cpu_log() {
    sandbox_hosts h1 h2 h3
    run_with_fake_path --start-delay 0 --duration 1 --single-server h1 run-tests sequential-host
    assert_status 0 "$RUN_RC" "single-server: $RUN_OUT" || return 1
    run_with_fake_path collect-results
    assert_status 0 "$RUN_RC" "collect-results: $RUN_OUT" || return 1
    local rd="$RESULTS_BASE/$IPERF_RUN_ID"
    assert_file_exists "$rd/cpu_h1_$IPERF_RUN_ID.log" "the target's CPU log" || return 1
    run_with_fake_path parse-cpu
    assert_status 0 "$RUN_RC" "parse-cpu: $RUN_OUT" || return 1
    grep -q '^h1,mpstat,' "$rd/cpu_summary.csv" || {
        echo "no row for the target h1 in cpu_summary.csv:" >&2; cat "$rd/cpu_summary.csv" >&2; return 1
    }
    assert_contains "$(cat "$rd/logs/run_h1.log")" "h2 h3 -> h1 (receiving: CPU samples only)" || return 1
}

# A rolling host starts no probe once --total-time is up, even when a
# slot frees after it (IO-073): with probes that take 3 s and a 2 s
# window, each host's first probe is still running when the window
# closes, so it is the only one.
test_rolling_starts_no_probe_after_the_window() {
    sandbox_hosts h1 h2
    export SANDBOX_IPERF_SECONDS=3
    run_with_fake_path --duration 3 --total-time 2 run-tests rolling
    unset SANDBOX_IPERF_SECONDS
    assert_status 0 "$RUN_RC" "rolling: $RUN_OUT" || return 1
    local h n
    for h in h1 h2; do
        n=$(cd "$REMOTE_DIR" && ls iperf_test_"$h"_to_*_"$IPERF_RUN_ID".log 2>/dev/null | wc -l)
        assert_eq 1 "$n" "$h's probe logs" || return 1
    done
}

# ...and its CPU sampler runs until the probes still in flight at the end
# have finished (IO-073), not for --total-time only. This mpstat stand-in
# prints one sample a second, stamped with the epoch second, for as many
# seconds as it is asked (or until it is stopped).
test_rolling_samples_the_cpu_until_the_last_probe_ends() {
    sandbox_hosts h1 h2
    cat > "$SANDBOX_BIN/mpstat" <<'SHIM'
#!/usr/bin/env bash
printf 'Linux 6.0 (sandbox) \t01/01/2026 \t_x86_64_\t(2 CPU)\n\n'
for ((i = 0; i < ${4:-1}; i++)); do
    sleep 1
    echo "$(date +%s)     CPU    %usr   %nice    %sys %iowait    %irq   %soft  %steal  %guest  %gnice   %idle"
    echo "$(date +%s)     all    1.00    0.00    1.00    0.00    0.00    1.00    0.00    0.00    0.00   97.00"
done
SHIM
    chmod +x "$SANDBOX_BIN/mpstat"
    export SANDBOX_IPERF_SECONDS=4
    run_with_fake_path --duration 4 --total-time 2 run-tests rolling
    unset SANDBOX_IPERF_SECONDS
    assert_status 0 "$RUN_RC" "rolling: $RUN_OUT" || return 1
    local h start last
    for h in h1 h2; do
        start=$(sed -n 's/.* test_start=\([0-9]*\).*/\1/p' "$REMOTE_DIR/iperf_test_${h}_to_"*"_1_$IPERF_RUN_ID.log")
        last=$(awk '$2 == "all" {t = $1} END {print t}' "$REMOTE_DIR/cpu_${h}_$IPERF_RUN_ID.log")
        [ -n "$start" ] && [ -n "$last" ] || { echo "$h: no probe start ($start) or sample ($last)" >&2; return 1; }
        [ "$last" -ge $((start + 3)) ] || {
            echo "$h: the last CPU sample ($last) came before its 4 s probe from $start ended" >&2; return 1
        }
    done
    # Stopped once the probes were done, not left to run out its bound.
    if command -v pgrep >/dev/null; then
        assert_eq "" "$(pgrep -f "$SANDBOX_BIN/mpstat")" "a sampler still running" || return 1
    fi
}

run_test test_sequential_pair_keeps_every_rounds_cpu_samples_and_run_log
run_test test_rolling_starts_no_probe_after_the_window
run_test test_rolling_samples_the_cpu_until_the_last_probe_ends
run_test test_sequential_pair_samples_the_receiving_host
run_test test_single_server_target_has_a_cpu_log

run_test test_run_tests_parallel_default_mode
run_test test_run_tests_parallel_uses_synchronized_start
run_test test_run_tests_sequential_host_mode
run_test test_run_tests_sequential_pair_mode
run_test test_run_tests_dies_with_no_server_list
run_test test_run_tests_writes_per_host_logs
run_test test_run_tests_sequential_host_runs_in_order
run_test test_run_tests_runs_the_run_create_scripts_staged
run_test test_run_tests_after_a_round_or_with_run_id_starts_a_new_run

report_tests
