#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# End-to-end tests for cmd_all -- the convenience entry point that
# runs the full pipeline (check-iperf, check-servers,
# start-servers, create-scripts, distribute-scripts, run-tests,
# collect-results, stop-servers, cleanup, parse-csv, parse-cpu,
# make-pivot, make-heatmap).
#
# Stateless mode: rather than checking state-file flags, we verify the
# expected output artifacts ended up in the active run directory.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

install_smart_fake_ssh() {
    cat > "$FAKE_BIN/ssh" <<SHIM
#!/usr/bin/env bash
set -u
LOG="\${FAKE_SSH_LOG:-\$(dirname "\$0")/calls.log}"
target=""
while [ \$# -gt 0 ]; do
    case "\$1" in
        -o) shift; [ \$# -gt 0 ] && shift ;;
        -[a-zA-Z]) shift ;;
        *@*) target="\$1"; shift; break ;;
        *) shift ;;
    esac
done
remote_cmd="\$*"
host="\${target#*@}"
printf 'ssh\t%s\t%s\n' "\$host" "\$remote_cmd" >> "\$LOG"

fake_remote="$TEST_TMPDIR/remote-\$host"
mkdir -p "\$fake_remote"

case "\$remote_cmd" in
    *"iperf -v"*)
        echo "iperf version 2.1.9 (1 March 2023) pthreads"
        exit 0 ;;
    *"command -v mpstat"*)
        echo "yes"
        exit 0 ;;
    ": iperf-orchestrator start-server"*)
        touch "\$fake_remote/_running"
        exit 0 ;;
    ": iperf-orchestrator stop-server"*)
        rm -f "\$fake_remote/_running"
        exit 0 ;;
    ": iperf-orchestrator check-server"*)
        [ -f "\$fake_remote/_running" ] && echo "12345 iperf -p 5001 -s"
        exit 0 ;;
esac

local_cmd=\$(echo "\$remote_cmd" | sed -e "s|$REMOTE_DIR|\$fake_remote|g")
( cd "\$fake_remote" && bash -c "\$local_cmd" )
exit \$?
SHIM
    chmod +x "$FAKE_BIN/ssh"

    cat > "$FAKE_BIN/scp" <<'SHIM'
#!/usr/bin/env bash
set -u
LOG="${FAKE_SSH_LOG:-$(dirname "$0")/calls.log}"
args=()
while [ $# -gt 0 ]; do
    case "$1" in
        -o) shift; [ $# -gt 0 ] && shift ;;
        --) shift ;;
        -[a-zA-Z]) shift ;;
        *) args+=("$1"); shift ;;
    esac
done
n=${#args[@]}
[ $n -lt 2 ] && exit 2
src="${args[0]}"
dst="${args[$((n-1))]}"
printf 'scp\t%s\t%s\n' "$src" "$dst" >> "$LOG"
trans() {
    local p="$1"
    case "$p" in
        *@*:*)
            local h="${p%%:*}"; h="${h#*@}"
            local path="${p#*:}"
            echo "$path" | sed -e "s|@FAKE_REMOTE_DIR@|@TT@/remote-$h|g"
            ;;
        *) echo "$p" ;;
    esac
}
real_src=$(trans "$src")
real_dst=$(trans "$dst")
cp "$real_src" "$real_dst" 2>/dev/null
SHIM
    sed -i "s|@FAKE_REMOTE_DIR@|$REMOTE_DIR|g; s|@TT@|$TEST_TMPDIR|g" "$FAKE_BIN/scp"
    chmod +x "$FAKE_BIN/scp"

    cat > "$FAKE_BIN/iperf" <<'SHIM'
#!/usr/bin/env bash
target="-"
for ((i=1; i<=$#; i++)); do
    if [ "${!i}" = "-c" ]; then j=$((i+1)); target="${!j}"; fi
done
ts=$(date +%Y%m%d%H%M%S)
echo "$ts.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000"
echo "$ts.000,10.0.0.2,5001,10.0.0.1,54321,3,0.0-10.0,1100000000,880000000"
SHIM
    chmod +x "$FAKE_BIN/iperf"

    cat > "$FAKE_BIN/mpstat" <<'SHIM'
#!/usr/bin/env bash
echo "Linux fake (host)   01/01/2026  _x86_64_    (1 CPU)"
echo
echo "12:00:00     CPU    %usr   %nice    %sys %iowait    %irq   %soft  %steal  %guest  %gnice   %idle"
echo "12:00:01     all    1.00    0.00    0.50    0.00    0.00    0.20    0.00    0.00    0.00   98.30"
echo "12:00:01       0    1.00    0.00    0.50    0.00    0.00    0.20    0.00    0.00    0.00   98.30"
SHIM
    chmod +x "$FAKE_BIN/mpstat"

    mkdir -p "$TEST_TMPDIR/home/.ssh"
    : > "$TEST_TMPDIR/home/.ssh/id_ed25519"
    : > "$TEST_TMPDIR/home/.ssh/id_ed25519.pub"
    chmod 600 "$TEST_TMPDIR/home/.ssh/id_ed25519"
    export HOME="$TEST_TMPDIR/home"

    export FAKE_SSH_LOG="$FAKE_BIN/calls.log"
    : > "$FAKE_SSH_LOG"
}

prep_workflow() {
    install_smart_fake_ssh
    write_server_list "$@" >/dev/null
    : > "$FAKE_SSH_LOG"
}

run_with_fakes() {
    PATH="$FAKE_BIN:$PATH" run_orch "$@"
}

run_dir() { echo "$RESULTS_BASE/$IPERF_RUN_ID"; }

# ---- Happy path -----------------------------------------------------------

test_cmd_all_runs_full_pipeline() {
    prep_workflow alpha bravo
    run_with_fakes --start-delay=0 --duration=1 -- all --keep-going
    local rd; rd=$(run_dir)
    [ -d "$rd" ] || { echo "no run dir" >&2; return 1; }
    # check-iperf and check-servers print to stdout (no files); verify
    # the rest of the pipeline left its artifacts.
    assert_contains "$RUN_OUT" "INSTALLED" "check-iperf should report INSTALLED" || return 1
    find "$rd/scripts" -name 'run_*.sh' | grep -q . || { echo "missing generated scripts"; return 1; }
    find "$rd/logs" -name 'run_*.log' | grep -q . || { echo "missing per-host logs"; return 1; }
    [ -f "$rd/iperf_results.csv" ]   || { echo "missing iperf_results.csv"; return 1; }
    [ -f "$rd/cpu_summary.csv" ]     || { echo "missing cpu_summary.csv"; return 1; }
    [ -f "$rd/iperf_pivot.txt" ]     || { echo "missing iperf_pivot.txt"; return 1; }
    [ -f "$rd/.run_mode" ]           || { echo "missing .run_mode marker"; return 1; }
    # The banner names --keep-going, which was given (IO-032).
    assert_contains "$RUN_OUT" "=== Running full pipeline (run-tests mode: parallel, --keep-going)" || return 1
}

# Without --keep-going the banner must not say it (IO-032): 2.13.2's
# ${keep_going:+...} expanded for 0 as for 1, so every run's banner, and
# the orchestrator.log that keeps it, claimed --keep-going. Every host is
# unreachable so the run stops at the first failed step, after the banner,
# and a python that passes doctor stands in for numpy and matplotlib.
test_cmd_all_banner_names_keep_going_only_when_given() {
    install_fake_ssh
    write_server_list alpha bravo >/dev/null
    printf 'alpha\nbravo\n' > "$FAKE_BIN/unreachable"
    printf '#!/bin/sh\nexit 0\n' > "$FAKE_BIN/python-ok"
    chmod +x "$FAKE_BIN/python-ok"
    run_with_fakes --python "$FAKE_BIN/python-ok" --start-delay=0 --duration=1 all
    assert_ne 0 "$RUN_RC" "all should stop at the unreachable hosts" || return 1
    assert_contains "$RUN_OUT" "=== Running full pipeline (run-tests mode: parallel)  ===" || return 1
    assert_not_contains "$RUN_OUT" "--keep-going)" "the banner must not claim --keep-going" || return 1
    local log; log="$(run_dir)/logs/orchestrator.log"
    assert_file_exists "$log" || return 1
    assert_not_contains "$(grep 'Running full pipeline' "$log")" "--keep-going" \
        "orchestrator.log must not claim --keep-going" || return 1
}

test_cmd_all_produces_results_csv_and_pivot() {
    prep_workflow alpha bravo
    run_with_fakes --start-delay=0 --duration=1 -- all --keep-going >/dev/null 2>&1
    local rd; rd=$(run_dir)
    [ -f "$rd/iperf_results.csv" ] || {
        echo "no iperf_results.csv after cmd_all" >&2
        return 1
    }
    local n
    n=$(($(wc -l < "$rd/iperf_results.csv") - 1))
    if [ "$n" -lt 2 ]; then
        echo "expected at least 2 result rows, got $n" >&2
        cat "$rd/iperf_results.csv" >&2
        return 1
    fi
    [ -f "$rd/iperf_pivot.txt" ] || {
        echo "no iperf_pivot.txt" >&2
        return 1
    }
}

test_cmd_all_default_mode_is_parallel() {
    prep_workflow a b
    run_with_fakes --start-delay=0 --duration=1 -- all --keep-going >/dev/null 2>&1
    local rd; rd=$(run_dir)
    [ "$(cat "$rd/.run_mode")" = "parallel" ] || {
        echo "default mode should be parallel" >&2
        cat "$rd/.run_mode" >&2
        return 1
    }
}

test_cmd_all_accepts_alternate_mode() {
    prep_workflow a b c
    run_with_fakes --start-delay=0 --duration=1 -- all --keep-going sequential-host >/dev/null 2>&1
    local rd; rd=$(run_dir)
    [ "$(cat "$rd/.run_mode")" = "sequential-host" ] || {
        echo "expected mode=sequential-host" >&2
        cat "$rd/.run_mode" >&2
        return 1
    }
}

test_cmd_all_dies_when_no_server_list() {
    install_smart_fake_ssh
    unset IPERF_SERVERS
    PATH="$FAKE_BIN:$PATH" run_orch --servers /nope.txt all
    assert_ne 0 "$RUN_RC" "cmd_all should fail without a server list" || return 1
}

test_cmd_all_lists_results_at_end() {
    prep_workflow x y
    run_with_fakes --start-delay=0 --duration=1 -- all --keep-going >/dev/null 2>&1
    local rd; rd=$(run_dir)
    [ "$(ls -1 "$rd" | wc -l)" -gt 0 ] || {
        echo "results dir empty after cmd_all" >&2
        return 1
    }
}

test_cmd_all_prints_pivot_table_at_end() {
    prep_workflow alpha bravo
    run_with_fakes --start-delay=0 --duration=1 -- all --keep-going
    assert_contains "$RUN_OUT" "iperf2 full-mesh throughput" \
        "cmd_all should cat the pivot table to stdout after the pipeline completes" \
        || return 1
}

# ---- A run that stops on an error stops its daemons (IO-024) --------------
#
# These use the sandbox ssh (test_helper.bash): its daemons are real
# processes, listed in $SANDBOX_ROOT/daemons/<host> while they run. Every
# one failed on 2.13.2, where the daemons that had started stayed up.

# How many sandbox daemons are still running, on every host.
sandbox_daemons_left() { cat "$SANDBOX_ROOT"/daemons/* 2>/dev/null | grep -c .; }

# all_stops_its_daemons STATUS: the run exited STATUS, said it was stopping
# the daemons, left none running, and check-servers agrees.
all_stops_its_daemons() {
    local want="$1" out="$RUN_OUT"
    assert_eq 0 "$(sandbox_daemons_left)" "sandbox daemons still running" || return 1
    assert_status "$want" "$RUN_RC" "exit status: $out" || return 1
    assert_contains "$out" "stopping this run and the iperf servers on all hosts before exiting" || return 1
    run_with_fakes check-servers
    assert_not_contains "$RUN_OUT" "RUNNING" "check-servers after the stop" || return 1
}

# Without --keep-going doctor must pass to get this far: skip where the
# Python stack is missing (the Python 3.6 job).
test_all_stopped_at_the_start_servers_gate_stops_its_daemons() {
    if ! python3 -c 'import numpy, matplotlib' 2>/dev/null; then
        echo "    SKIP test_all_stopped_at_the_start_servers_gate_stops_its_daemons: no numpy/matplotlib"
        return 0
    fi
    install_sandbox_ssh
    write_server_list h1 h2 h3 >/dev/null
    # h2 has someone else's iperf on the port, which check-iperf and
    # check-servers cannot see; h1's and h3's daemons start. (A host that
    # cannot be reached stops all at check-iperf now, before any daemon
    # starts: IO-020.)
    sandbox_foreign_daemon h2 5001
    run_with_fakes --start-delay 0 --duration 1 all
    rm -f "$SANDBOX_ROOT/daemons/h2"     # the foreign one is not the tool's
    assert_contains "$RUN_OUT" "start-servers had 1 failure(s); aborting" || return 1
    all_stops_its_daemons 1 || return 1
}

# --keep-going goes past start-servers, but not past the --bind check: a
# pattern only h1 matches. h1's daemon (--server-bind follows --bind) is up.
test_all_stopped_by_the_bind_check_stops_its_daemons_with_keep_going() {
    install_sandbox_ssh
    write_server_list h1 h2 h3 >/dev/null
    local n; n=$(printf '%s' h1 | cksum | awk '{print ($1 % 250) + 1}')
    run_with_fakes --start-delay 0 --duration 1 --bind "10.99.0.$n/" all --keep-going
    assert_contains "$RUN_OUT" "no interface matched on host(s): h2 h3" || return 1
    all_stops_its_daemons 1 || return 1
}

# A step of the analysis that cannot go on at all, after every test:
# parse-csv with no Python to run it (doctor's complaint is passed over
# with --keep-going). Every value is refused at startup now, before any
# daemon starts (IO-037), so this is how a run ends in the analysis.
test_all_stopped_in_process_stops_its_daemons() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    run_with_fakes --start-delay 0 --duration 1 --python "$TEST_TMPDIR/no-such-python3" all --keep-going
    assert_contains "$RUN_OUT" "no-such-python3 not found" || return 1
    assert_contains "$RUN_OUT" "Parsing iperf2 CSV logs" || return 1
    all_stops_its_daemons 1 || return 1
}

# --single-server is checked before any host is contacted: a mode it does
# not apply to, or a host that is not in the list, starts nothing.
test_run_refuses_a_single_server_it_cannot_use_before_any_host() {
    install_fake_ssh
    write_server_list h1 h2 h3 >/dev/null
    local args
    for args in "--single-server h2 run" "--single-server nohost run sequential-host" \
                "--single-server h2 all parallel" "--single-server nohost start sequential-host"; do
        : > "$FAKE_SSH_LOG"
        # shellcheck disable=SC2086
        run_with_fakes $args
        assert_status 1 "$RUN_RC" "($args)" || return 1
        assert_contains "$RUN_OUT" "--single-server" "($args)" || return 1
        [ ! -s "$FAKE_SSH_LOG" ] || { echo "($args) contacted a host:" >&2; cat "$FAKE_SSH_LOG" >&2; return 1; }
    done
}

# ---- Logs that were not collected are not deleted (IO-079) ----------------
#
# On 3.6.2 every one of these lost the logs: the cleanup at the end emptied
# REMOTE_DIR on every host, whatever collect-results had done.

# break_tool TOOL MATCH [STATUS]: TOOL, here on this machine, fails when its
# arguments hold MATCH and is itself otherwise.
break_tool() {
    local real; real=$(PATH="$FAKE_BIN:$PATH" command -v "$1")
    [ "$real" != "$FAKE_BIN/$1" ] || { mv "$real" "$FAKE_BIN/$1.real"; real="$FAKE_BIN/$1.real"; }
    printf '#!/usr/bin/env bash\ncase "$*" in *%q*) exit %s ;; esac\nexec %q "$@"\n' \
        "$2" "${3:-1}" "$real" > "$FAKE_BIN/$1"
    chmod +x "$FAKE_BIN/$1"
}
mend_tool() { if [ -e "$FAKE_BIN/$1.real" ]; then mv -f "$FAKE_BIN/$1.real" "$FAKE_BIN/$1"; else rm -f "$FAKE_BIN/$1"; fi; }

# logs_in DIR: how many of this run's test logs DIR holds.
logs_in() { find "$1" -name "iperf_test_*_$IPERF_RUN_ID.log" 2>/dev/null | wc -l | tr -d ' '; }

test_run_keeps_the_logs_of_a_host_it_could_not_collect_from() {
    install_sandbox_ssh
    write_server_list h1 h2 h3 >/dev/null
    break_tool scp _results_h1_
    run_with_fakes --start-delay 0 --duration 10 --remote-dir work run --keep-going
    assert_status 1 "$RUN_RC" "run with h1's scp failing" || return 1
    local h1; h1="$(sandbox_host_root h1)/work"
    assert_ne 0 "$(logs_in "$h1")" "h1's logs must still be on h1" || return 1
    [ ! -e "$(sandbox_host_root h2)/work" ] || { echo "h2 should be clean" >&2; return 1; }
    assert_contains "$RUN_OUT" "h1: REMOTE_DIR work kept" || return 1
    assert_contains "$RUN_OUT" "--run-id $IPERF_RUN_ID process" "how to fetch them" || return 1
    local last; last=$(printf '%s\n' "$RUN_OUT" | tail -n 1)
    assert_contains "$last" "collect-results (h1)" "the last line" || return 1
    # What the message says to do works.
    mend_tool scp
    run_with_fakes --remote-dir work --run-id "$IPERF_RUN_ID" process
    [ -n "$(find "$(run_dir)" -name "iperf_test_h1_to_*")" ] || { echo "h1's logs were not fetched" >&2; return 1; }
    run_with_fakes --remote-dir work clean --yes
    assert_status 0 "$RUN_RC" "clean" || return 1
    [ ! -e "$h1" ] || { echo "clean left h1's directory" >&2; return 1; }
}

# One directory for every host (NFS): emptying it from h2 would take h1's
# files with it.
test_run_keeps_a_shared_directory_when_one_host_was_not_collected() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    break_tool scp _results_h1_
    run_with_fakes --start-delay 0 --duration 10 all --keep-going
    assert_status 1 "$RUN_RC" "all with h1's scp failing" || return 1
    [ -f "$REMOTE_DIR/iperf_run_h1_$IPERF_RUN_ID.status" ] || { echo "h1's files are gone" >&2; return 1; }
    assert_contains "$RUN_OUT" "h2: REMOTE_DIR $REMOTE_DIR kept: other hosts share it" || return 1
}

test_run_keeps_the_logs_when_tar_fails_on_a_host() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    cat > "$SANDBOX_BIN/tar" <<SHIM
#!/usr/bin/env bash
case "\$*" in *_results_h1_*) echo "tar: no space left" >&2; exit 2 ;; esac
exec $(command -v tar) "\$@"
SHIM
    chmod +x "$SANDBOX_BIN/tar"
    run_with_fakes --start-delay 0 --duration 10 --remote-dir work run --keep-going
    assert_status 1 "$RUN_RC" "run with h1's tar failing" || return 1
    assert_contains "$RUN_OUT" "tar: no space left" "the host's own message" || return 1
    assert_not_contains "$RUN_OUT" "nothing to collect" || return 1
    assert_ne 0 "$(logs_in "$(sandbox_host_root h1)/work")" "h1's logs must still be on h1" || return 1
}

# A host that cannot even write the list of files to pack (its disk is full,
# or the directory read-only): that is not "nothing to collect". A directory
# in the list's place, since root may write anywhere.
test_collect_fails_when_a_host_cannot_list_its_files() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    run_with_fakes --start-delay 0 --duration 10 --remote-dir work run-tests parallel
    mkdir "$(sandbox_host_root h1)/work/_iperf_files_h1_$IPERF_RUN_ID.list"
    run_with_fakes --remote-dir work --run-id "$IPERF_RUN_ID" collect-results
    assert_status 1 "$RUN_RC" "collect-results" || return 1
    assert_contains "$RUN_OUT" "h1: could not pack its results" || return 1
    assert_not_contains "$RUN_OUT" "nothing to collect" || return 1
}

# The disk here is full: the tarball came, and its files did not come out.
test_run_keeps_the_logs_when_they_do_not_unpack_here() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    break_tool tar "-xzf $RESULTS_BASE/$IPERF_RUN_ID/_results_h1_" 2
    run_with_fakes --start-delay 0 --duration 10 --remote-dir work run --keep-going
    assert_status 1 "$RUN_RC" "run with h1's tarball not unpacking" || return 1
    assert_contains "$RUN_OUT" "h1: could not unpack all of its results" || return 1
    assert_ne 0 "$(logs_in "$(sandbox_host_root h1)/work")" "h1's logs must still be on h1" || return 1
    [ -f "$(run_dir)/_results_h1_$IPERF_RUN_ID.tar.gz" ] || { echo "the tarball here is gone" >&2; return 1; }
}

run_test test_cmd_all_runs_full_pipeline
run_test test_cmd_all_banner_names_keep_going_only_when_given
run_test test_cmd_all_produces_results_csv_and_pivot
run_test test_cmd_all_default_mode_is_parallel
run_test test_cmd_all_accepts_alternate_mode
run_test test_cmd_all_dies_when_no_server_list
run_test test_cmd_all_lists_results_at_end
run_test test_cmd_all_prints_pivot_table_at_end
run_test test_all_stopped_at_the_start_servers_gate_stops_its_daemons
run_test test_all_stopped_by_the_bind_check_stops_its_daemons_with_keep_going
run_test test_all_stopped_in_process_stops_its_daemons
run_test test_run_refuses_a_single_server_it_cannot_use_before_any_host
run_test test_run_keeps_the_logs_of_a_host_it_could_not_collect_from
run_test test_run_keeps_a_shared_directory_when_one_host_was_not_collected
run_test test_run_keeps_the_logs_when_tar_fails_on_a_host
run_test test_run_keeps_the_logs_when_they_do_not_unpack_here
run_test test_collect_fails_when_a_host_cannot_list_its_files

report_tests
