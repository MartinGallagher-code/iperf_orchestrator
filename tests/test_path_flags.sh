#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Tests for the path-related global flags --output, --servers,
# --remote-dir, --python, --ssh-user. Each must propagate to the right
# place(s) so that overriding it actually changes behavior.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

# ---- --output -------------------------------------------------------------

test_output_flag_writes_to_chosen_path() {
    install_fake_ssh
    local custom="$TEST_TMPDIR/elsewhere/results"
    write_server_list a b >/dev/null
    PATH="$FAKE_BIN:$PATH" run_orch --output "$custom" --run-id myrun create-scripts >/dev/null
    assert_status 0 "$RUN_RC" || return 1
    [ -d "$custom/myrun" ] || { echo "missing: $custom/myrun" >&2; return 1; }
    [ -d "$custom/myrun/scripts" ] || return 1
    [ -f "$custom/myrun/scripts/run_a_myrun.sh" ] || return 1
    [ -f "$custom/myrun/scripts/run_b_myrun.sh" ] || return 1
    [ -L "$custom/latest" ] || { echo "expected latest symlink" >&2; return 1; }
    assert_eq "myrun" "$(readlink "$custom/latest")" "latest should point at myrun" || return 1
}

test_output_flag_default_results_dir_no_state_in_home() {
    install_fake_ssh
    write_server_list a b >/dev/null
    PATH="$FAKE_BIN:$PATH" run_orch --run-id myrun --output "$RESULTS_BASE" create-scripts >/dev/null
    assert_status 0 "$RUN_RC" || return 1
    # Nothing should have been written to $HOME/.iperf_orchestrator
    [ ! -e "$HOME/.iperf_orchestrator" ] || {
        echo "should NOT have created \$HOME/.iperf_orchestrator" >&2
        return 1
    }
}

test_run_id_resolves_existing_run_for_read_commands() {
    # Pre-fab two run dirs with iperf_results.csv stubs
    mkdir -p "$RESULTS_BASE/old/scripts" "$RESULTS_BASE/new/scripts"
    cat > "$RESULTS_BASE/old/iperf_results.csv" <<'EOF'
timestamp,source,target,status,protocol,duration_s,parallel_streams,bytes_transferred,bps,mbps,src_port,dst_port,pair_a,pair_b,filename,error
,a,b,OK,TCP,10,1,1000,800,0.001,5001,40000,a,b,fake,
,b,a,OK,TCP,10,1,1000,800,0.001,5001,40000,a,b,fake,
EOF
    cp "$RESULTS_BASE/old/iperf_results.csv" "$RESULTS_BASE/new/iperf_results.csv"
    ln -sfn new "$RESULTS_BASE/latest"
    run_orch --run-id old results-summary
    assert_status 0 "$RUN_RC" || return 1
}

test_read_command_uses_latest_when_no_run_id() {
    mkdir -p "$RESULTS_BASE/r1"
    cat > "$RESULTS_BASE/r1/iperf_results.csv" <<'EOF'
timestamp,source,target,status,protocol,duration_s,parallel_streams,bytes_transferred,bps,mbps,src_port,dst_port,pair_a,pair_b,filename,error
,a,b,OK,TCP,10,1,1000,800,0.001,5001,40000,a,b,fake,
EOF
    ln -sfn r1 "$RESULTS_BASE/latest"
    unset IPERF_RUN_ID
    run_orch results-summary
    assert_status 0 "$RUN_RC" "results-summary via 'latest' symlink should work" || return 1
}

test_read_command_dies_without_runs() {
    unset IPERF_RUN_ID
    rm -rf "$RESULTS_BASE"
    run_orch results-summary
    assert_status 1 "$RUN_RC" "should die when no runs exist" || return 1
    assert_contains "$RUN_OUT" "no results found" || return 1
}

# A stand-in date whose run-id clock stands still, so every run "starts"
# in the same second; any other format goes to the real date.
_same_second_date() {
    local real; real=$(command -v date)
    cat > "$FAKE_BIN/date" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = '+%Y-%m-%d_%H-%M-%S' ] && { echo 2026-12-15_20-10-43; exit 0; }
exec $(printf '%q' "$real") "\$@"
EOF
    chmod +x "$FAKE_BIN/date"
}

test_two_runs_in_the_same_second_get_their_own_directories() {
    # IO-078: the second create-scripts used to write into the first's run.
    install_fake_ssh
    _same_second_date
    unset IPERF_RUN_ID
    printf 'a1\na2\na3\n' > "$TEST_TMPDIR/one.txt"
    printf 'b1\nb2\n' > "$TEST_TMPDIR/two.txt"
    PATH="$FAKE_BIN:$PATH" run_orch --servers "$TEST_TMPDIR/one.txt" create-scripts >/dev/null
    assert_status 0 "$RUN_RC" || return 1
    PATH="$FAKE_BIN:$PATH" run_orch --servers "$TEST_TMPDIR/two.txt" create-scripts >/dev/null
    assert_status 0 "$RUN_RC" || return 1
    local t=2026-12-15_20-10-43
    assert_eq "run_a1_$t.sh run_a2_$t.sh run_a3_$t.sh" \
        "$(cd "$RESULTS_BASE/$t/scripts" && echo *)" "the first run's scripts" || return 1
    assert_eq "run_b1_${t}_2.sh run_b2_${t}_2.sh" \
        "$(cd "$RESULTS_BASE/${t}_2/scripts" && echo *)" "the second run's scripts" || return 1
    assert_eq "${t}_2" "$(readlink "$RESULTS_BASE/latest")" "latest should point at the second run" || return 1
    PATH="$FAKE_BIN:$PATH" run_orch --servers "$TEST_TMPDIR/two.txt" status
    assert_contains "$RUN_OUT" "  ${t}_2  <- latest" "status lists the second run as the latest" || return 1
}

test_runs_started_together_each_claim_a_directory() {
    install_fake_ssh
    _same_second_date
    unset IPERF_RUN_ID
    local i pids=()
    for i in 1 2 3 4; do
        printf 'h%sa\nh%sb\n' "$i" "$i" > "$TEST_TMPDIR/s$i.txt"
        PATH="$FAKE_BIN:$PATH" bash "$ORCH" --servers "$TEST_TMPDIR/s$i.txt" create-scripts \
            > "$TEST_TMPDIR/out$i" 2>&1 &
        pids+=("$!")
    done
    for i in "${pids[@]}"; do wait "$i" || { echo "a create-scripts failed" >&2; cat "$TEST_TMPDIR"/out* >&2; return 1; }; done
    local t=2026-12-15_20-10-43 d n
    for d in "$t" "${t}_2" "${t}_3" "${t}_4"; do
        [ -d "$RESULTS_BASE/$d/scripts" ] || { echo "missing run directory $d" >&2; ls "$RESULTS_BASE" >&2; return 1; }
        # Each directory holds one command's two scripts, nothing more.
        n=$(cd "$RESULTS_BASE/$d/scripts" && ls | sed 's/^run_\(h[0-9]\)[ab]_.*/\1/' | sort -u | wc -l)
        assert_eq "1 2" "$n $(ls "$RESULTS_BASE/$d/scripts" | wc -l)" "$d should hold one run's scripts" || return 1
    done
}

test_an_explicit_run_id_that_exists_is_used_as_is() {
    # Only the generated run id moves on to a free name: --run-id and
    # IPERF_RUN_ID still address the run they name.
    install_fake_ssh
    write_server_list a b >/dev/null
    mkdir -p "$RESULTS_BASE/myrun" "$RESULTS_BASE/test-run"
    PATH="$FAKE_BIN:$PATH" run_orch --run-id myrun create-scripts >/dev/null
    assert_status 0 "$RUN_RC" || return 1
    [ -f "$RESULTS_BASE/myrun/scripts/run_a_myrun.sh" ] || { echo "scripts not in myrun" >&2; return 1; }
    PATH="$FAKE_BIN:$PATH" run_orch create-scripts >/dev/null
    assert_status 0 "$RUN_RC" || return 1
    [ -f "$RESULTS_BASE/test-run/scripts/run_a_test-run.sh" ] || { echo "scripts not in test-run" >&2; return 1; }
    assert_eq "latest myrun test-run" "$(cd "$RESULTS_BASE" && echo *)" "no suffixed run directory" || return 1
}

# A dry run with no run id claims no directory under RESULTS_BASE: the run
# id it shows is the timestamp, and its files go to a temporary directory
# (IO-036, kept when IO-078 began claiming the generated run id).
test_a_dry_run_claims_no_run_directory() {
    install_fake_ssh
    _same_second_date
    unset IPERF_RUN_ID
    write_server_list a b >/dev/null
    TMPDIR="$TEST_TMPDIR" PATH="$FAKE_BIN:$PATH" run_orch --dry-run create-scripts
    assert_status 0 "$RUN_RC" "--dry-run create-scripts: $RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "Run ID: 2026-12-15_20-10-43" || return 1
    assert_eq "" "$(ls -A "$RESULTS_BASE" 2>/dev/null)" "nothing under RESULTS_BASE" || return 1
}

# ---- --remote-dir --------------------------------------------------------

test_remote_dir_propagates_to_generated_scripts() {
    install_fake_ssh
    write_server_list a b >/dev/null
    : > "$FAKE_SSH_LOG"
    # Inside the test's temp dir, so the sandbox ssh (run_tests.sh
    # --sandbox) can really create it.
    local rd="$TEST_TMPDIR/var/myremote"
    PATH="$FAKE_BIN:$PATH" run_orch --remote-dir="$rd" --run-id myrun create-scripts >/dev/null
    PATH="$FAKE_BIN:$PATH" run_orch --remote-dir="$rd" --run-id myrun distribute-scripts >/dev/null
    # Created private when new (IO-003): the guard names it, then mkdir -m 700.
    grep -F "_iod='$rd'" "$FAKE_SSH_LOG" | grep -qF "mkdir -p -m 700" || {
        echo "expected a private mkdir of '$rd' on remote" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    }
    # Copied to a temp name, then renamed onto the real one (IO-003).
    grep -E '^scp' "$FAKE_SSH_LOG" | awk -F'\t' '{print $3}' \
        | grep -qF "$rd/.run_iperf_a_myrun.sh." || {
        echo "expected scp dst at $rd/.run_iperf_a_myrun.sh.<tmp>" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    }
    grep -qF "'$rd/run_iperf_a_myrun.sh'" "$FAKE_SSH_LOG" || {
        echo "expected the script renamed to $rd/run_iperf_a_myrun.sh" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    }
}

# ---- --ssh-user ----------------------------------------------------------

test_ssh_user_propagates_to_ssh_invocations() {
    install_fake_ssh
    write_server_list a b >/dev/null
    cat > "$FAKE_BIN/ssh" <<'SHIM'
#!/usr/bin/env bash
LOG="${FAKE_SSH_LOG}"
target=""
for arg in "$@"; do
    case "$arg" in
        *@*) target="$arg"; break ;;
    esac
done
echo "TARGET=$target" >> "$LOG"
exit 1
SHIM
    chmod +x "$FAKE_BIN/ssh"
    : > "$FAKE_SSH_LOG"
    PATH="$FAKE_BIN:$PATH" run_orch --ssh-user=alice check-servers >/dev/null
    grep -q "TARGET=alice@a" "$FAKE_SSH_LOG" || {
        echo "ssh target should be alice@a" >&2; cat "$FAKE_SSH_LOG" >&2; return 1
    }
    grep -q "TARGET=alice@b" "$FAKE_SSH_LOG" || return 1
}

# ---- --python ------------------------------------------------------------

test_python_flag_uses_alternate_interpreter() {
    local fakepy="$TEST_TMPDIR/python-wrap"
    cat > "$fakepy" <<'EOF'
#!/usr/bin/env bash
echo "PYTHON_WRAPPER_INVOKED" >&2
exec python3 "$@"
EOF
    chmod +x "$fakepy"
    mkdir -p "$RESULTS_BASE/myrun"
    cat > "$RESULTS_BASE/myrun/iperf_test_a_to_b_myrun.log" <<'EOF'
# pair_a=a pair_b=b duration=10 port=5001 parallel=1 test_start=1700000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000
20260101120000.000,10.0.0.2,5001,10.0.0.1,54321,3,0.0-10.0,1100000000,880000000
EOF
    run_orch --run-id myrun --python "$fakepy" parse-csv
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "PYTHON_WRAPPER_INVOKED" \
        "expected the wrapper python to be invoked" || return 1
}

test_python_flag_dies_when_interpreter_missing() {
    mkdir -p "$RESULTS_BASE/myrun"
    cat > "$RESULTS_BASE/myrun/iperf_test_a_to_b_myrun.log" <<'EOF'
# pair_a=a pair_b=b duration=10 port=5001 parallel=1 test_start=1700000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000
EOF
    run_orch --run-id myrun --python /no/such/python parse-csv
    assert_ne 0 "$RUN_RC" "missing python should exit non-zero" || return 1
    assert_contains "$RUN_OUT" "not found" || return 1
}

# ---- multiple flags chained ---------------------------------------------

test_multiple_global_flags_take_effect_together() {
    local custom="$TEST_TMPDIR/multi"
    run_orch --output "$custom" --port=7777 --ssh-jobs=4 --duration=30 status
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "$custom" || return 1
}

run_test test_output_flag_writes_to_chosen_path
run_test test_output_flag_default_results_dir_no_state_in_home
run_test test_run_id_resolves_existing_run_for_read_commands
run_test test_read_command_uses_latest_when_no_run_id
run_test test_read_command_dies_without_runs
run_test test_two_runs_in_the_same_second_get_their_own_directories
run_test test_runs_started_together_each_claim_a_directory
run_test test_an_explicit_run_id_that_exists_is_used_as_is
run_test test_a_dry_run_claims_no_run_directory
run_test test_remote_dir_propagates_to_generated_scripts
run_test test_ssh_user_propagates_to_ssh_invocations
run_test test_python_flag_uses_alternate_interpreter
run_test test_python_flag_dies_when_interpreter_missing
run_test test_multiple_global_flags_take_effect_together

# ---- global flags after the subcommand ----------------------------------

test_global_flag_after_subcommand_is_recognized() {
    # Prior to this test the pre-pass stopped consuming global flags as
    # soon as it saw the subcommand, so `run-tests rolling --streams 4`
    # silently dropped --streams. The pre-pass now scans the full line.
    install_fake_ssh
    write_server_list a b >/dev/null
    PATH="$FAKE_BIN:$PATH" run_orch run-tests rolling --total-time 1 --duration 1 --streams 4
    assert_status 0 "$RUN_RC" "post-subcommand global flags must be honored" || return 1
    grep -qE '[-]P[[:space:]]+4' "$FAKE_SSH_LOG" || {
        echo "expected -P 4 in iperf invocation" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    }
    grep -q 'parallel=4' "$FAKE_SSH_LOG" || {
        echo "expected parallel=4 in rolling header" >&2
        return 1
    }
}

test_global_flag_interleaved_with_subcommand_args() {
    install_fake_ssh
    write_server_list a b >/dev/null
    PATH="$FAKE_BIN:$PATH" run_orch run-tests --streams 2 rolling --total-time 1 --duration 1
    assert_status 0 "$RUN_RC" || return 1
    grep -qE '[-]P[[:space:]]+2' "$FAKE_SSH_LOG" || {
        echo "expected -P 2 with flag interleaved before mode arg" >&2
        cat "$FAKE_SSH_LOG" >&2
        return 1
    }
}

run_test test_global_flag_after_subcommand_is_recognized
run_test test_global_flag_interleaved_with_subcommand_args

report_tests
