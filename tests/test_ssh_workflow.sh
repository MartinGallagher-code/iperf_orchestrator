#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# End-to-end style tests for the SSH-driven subcommands. We replace
# `ssh`/`scp` on PATH with a shim (see test_helper.bash :: install_fake_ssh)
# that records every invocation and returns canned responses for the
# probes the orchestrator runs (iperf -v, mpstat, pgrep, etc.).
#
# These tests prove the orchestrator drives the right commands at the
# right hosts -- they don't exercise real iperf2 traffic.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

# Set up: fake bin on PATH, server list written, ssh shim ready.
prep_workflow() {
    install_fake_ssh
    write_server_list "$@" >/dev/null
}

# Run the orchestrator with the fake bin first on PATH.
run_with_fake_path() {
    PATH="$FAKE_BIN:$PATH" run_orch "$@"
}

ssh_call_count() {
    local host="$1"
    grep -c -E "^ssh"$'\t'"$host"$'\t' "$FAKE_SSH_LOG" 2>/dev/null || echo 0
}

test_check_iperf_marks_hosts_installed() {
    prep_workflow alpha bravo charlie
    run_with_fake_path check-iperf
    assert_status 0 "$RUN_RC" || return 1
    # The shim returns "iperf version 2.1.9..." for `iperf -v`, so all
    # three hosts should be classed INSTALLED.
    assert_contains "$RUN_OUT" "alpha" "should mention alpha" || return 1
    assert_contains "$RUN_OUT" "INSTALLED" "should mark INSTALLED" || return 1
    local n
    n=$(echo "$RUN_OUT" | grep -c INSTALLED)
    assert_eq "3" "$n" "all three hosts should be INSTALLED" || return 1
}

test_check_iperf_handles_unreachable_host() {
    prep_workflow alpha bravo charlie
    echo "bravo" >> "$FAKE_BIN/unreachable"
    run_with_fake_path check-iperf
    # Every host is still checked, and the host not ready makes check-iperf
    # exit 1 (IO-020; it used to exit 0).
    assert_status 1 "$RUN_RC" "subcommand should complete and fail for bravo" || return 1
    # Not MISSING (IO-018): nothing was asked, so nothing is known about iperf.
    assert_contains "$(echo "$RUN_OUT" | grep '^bravo ')" "UNREACHABLE" "should report UNREACHABLE for unreachable host" || return 1
    assert_eq 2 "$(echo "$RUN_OUT" | grep -c INSTALLED)" "the other two hosts" || return 1
}

test_check_servers_reports_stopped_when_none_running() {
    prep_workflow alpha bravo
    run_with_fake_path check-servers
    assert_status 0 "$RUN_RC" || return 1
    local stopped
    stopped=$(echo "$RUN_OUT" | grep -c STOPPED)
    assert_eq "2" "$stopped" "both hosts should be STOPPED" || return 1
}

test_check_servers_reports_running_for_its_daemon() {
    prep_workflow bravo
    run_with_fake_path start-servers
    assert_status 0 "$RUN_RC" "start-servers on bravo: $RUN_OUT" || return 1
    write_server_list alpha bravo >/dev/null
    run_with_fake_path check-servers
    assert_status 0 "$RUN_RC" || return 1
    local running stopped
    running=$(echo "$RUN_OUT" | grep -c RUNNING)
    stopped=$(echo "$RUN_OUT" | grep -c STOPPED)
    assert_eq "1" "$running" "bravo should be RUNNING" || return 1
    assert_eq "1" "$stopped" "alpha should be STOPPED" || return 1
}

test_start_servers_dispatches_per_host() {
    prep_workflow a b c
    run_with_fake_path start-servers
    assert_status 0 "$RUN_RC" || return 1
    # The shim left a flag file per host showing the daemon was "started".
    for h in a b c; do
        [ -f "$FAKE_BIN/iperf_running_$h" ] || {
            echo "shim never saw start sequence for $h" >&2; return 1; }
    done
}

test_stop_servers_kills_iperf_on_each_host() {
    prep_workflow a b c
    run_with_fake_path start-servers
    assert_status 0 "$RUN_RC" "start-servers: $RUN_OUT" || return 1
    run_with_fake_path stop-servers
    assert_status 0 "$RUN_RC" || return 1
    for h in a b c; do
        [ ! -f "$FAKE_BIN/iperf_running_$h" ] || {
            echo "$h still flagged running after stop-servers" >&2; return 1; }
    done
}

test_cleanup_removes_remote_dir() {
    prep_workflow a b
    # cleanup removes $REMOTE_DIR (only the tool's own files, then the
    # dir: IO-004); requires --yes when run directly.
    run_with_fake_path cleanup --yes
    assert_status 0 "$RUN_RC" || return 1
    local rm_count
    rm_count=$(grep -c "rmdir -- " "$FAKE_SSH_LOG")
    assert_eq "2" "$rm_count" "the removal should reach each of 2 hosts" || return 1
}

test_cleanup_without_yes_dies() {
    prep_workflow a b
    run_with_fake_path cleanup
    assert_status 1 "$RUN_RC" "cleanup without --yes should die" || return 1
    assert_contains "$RUN_OUT" "--yes" "should mention --yes" || return 1
    if grep -q "rm -f\|rmdir" "$FAKE_SSH_LOG"; then
        echo "a removal was dispatched without --yes" >&2
        return 1
    fi
}

test_check_iperf_uses_parallel_jobs() {
    prep_workflow a b c d e f
    # Each host triggers 2 ssh probes (iperf -v + command -v mpstat).
    run_with_fake_path check-iperf >/dev/null
    local total
    total=$(wc -l < "$FAKE_SSH_LOG")
    if [ "$total" -lt 12 ]; then
        echo "expected at least 12 ssh calls (6 hosts x 2 probes), got $total" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    fi
}

test_workflow_subcommands_are_idempotent() {
    prep_workflow a b
    run_with_fake_path start-servers
    run_with_fake_path stop-servers
    assert_status 0 "$RUN_RC" "first stop should succeed" || return 1
    run_with_fake_path stop-servers
    assert_status 0 "$RUN_RC" "second stop should also succeed" || return 1
}

run_test test_check_iperf_marks_hosts_installed
run_test test_check_iperf_handles_unreachable_host
run_test test_check_servers_reports_stopped_when_none_running
run_test test_check_servers_reports_running_for_its_daemon
test_start_servers_embeds_server_bind_resolver_when_set() {
    prep_workflow a b
    run_with_fake_path --server-bind eth0 start-servers >/dev/null 2>&1
    assert_status 0 "$RUN_RC" || return 1
    grep -q "BIND_RAW='eth0'" "$FAKE_SSH_LOG" || {
        echo "--server-bind value not embedded in start-servers worker" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    }
    grep -q 'ip -o -4 addr show' "$FAKE_SSH_LOG" || {
        echo "start-servers worker should embed the resolver" >&2; return 1
    }
    grep -q 'no interface matched' "$FAKE_SSH_LOG" || {
        echo "start-servers worker missing no-match error path" >&2; return 1
    }
    grep -qE 'exec iperf -p "\$_ioport" \$BIND_FLAG -s' "$FAKE_SSH_LOG" || {
        echo "iperf -s invocation should reference \$BIND_FLAG" >&2
        grep "iperf -p" "$FAKE_SSH_LOG" >&2
        return 1
    }
}

test_start_servers_omits_server_bind_when_unset() {
    prep_workflow a b
    run_with_fake_path start-servers >/dev/null 2>&1
    assert_status 0 "$RUN_RC" || return 1
    # When --server-bind isn't given, BIND_RAW='' and the resolver
    # block runs but does nothing; the iperf -s invocation should
    # still appear with an empty BIND_FLAG.
    grep -q "BIND_RAW=''" "$FAKE_SSH_LOG" || {
        echo "expected empty BIND_RAW='' when --server-bind not given" >&2
        grep BIND_RAW "$FAKE_SSH_LOG" >&2
        return 1
    }
}

test_start_servers_defaults_server_bind_to_bind() {
    # Split-NIC fleets: when --bind is set but --server-bind is not,
    # the orchestrator mirrors --bind into --server-bind so the daemon
    # only accepts on the data-plane NIC (otherwise a misrouted client
    # would land on a 0.0.0.0 listener and we'd silently measure the
    # wrong interface).
    prep_workflow a b
    run_with_fake_path --bind mlx5 start-servers >/dev/null 2>&1
    assert_status 0 "$RUN_RC" || return 1
    grep -q "BIND_RAW='mlx5'" "$FAKE_SSH_LOG" || {
        echo "expected --bind value to default into --server-bind" >&2
        grep BIND_RAW "$FAKE_SSH_LOG" >&2
        return 1
    }
}

test_start_servers_explicit_server_bind_wins_over_bind_default() {
    # If --server-bind is given explicitly, it takes precedence over
    # the --bind-derived default.
    prep_workflow a b
    run_with_fake_path --bind mlx5 --server-bind bond0 start-servers >/dev/null 2>&1
    assert_status 0 "$RUN_RC" || return 1
    grep -q "BIND_RAW='bond0'" "$FAKE_SSH_LOG" || {
        echo "explicit --server-bind should override --bind default" >&2
        grep BIND_RAW "$FAKE_SSH_LOG" >&2
        return 1
    }
    grep -q "BIND_RAW='mlx5'" "$FAKE_SSH_LOG" && {
        echo "--bind value should not appear when --server-bind explicitly set" >&2
        return 1
    }
    return 0
}

run_test test_start_servers_dispatches_per_host
run_test test_start_servers_embeds_server_bind_resolver_when_set
run_test test_start_servers_omits_server_bind_when_unset
run_test test_start_servers_defaults_server_bind_to_bind
run_test test_start_servers_explicit_server_bind_wins_over_bind_default
run_test test_stop_servers_kills_iperf_on_each_host
run_test test_cleanup_removes_remote_dir
run_test test_cleanup_without_yes_dies
run_test test_check_iperf_uses_parallel_jobs
run_test test_workflow_subcommands_are_idempotent

report_tests
