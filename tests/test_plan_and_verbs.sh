#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Tests for the mx-style surface: the `gen` plan file (write, load,
# precedence), and the plan-driven verbs (start, summarize, stop, clean,
# run, hints).

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

# Like run_orch, but with IPERF_SERVERS scrubbed from the environment so
# the plan file's own host list (and settings) get exercised instead of
# the test harness's exported server list.
run_orch_noenv() {
    RUN_OUT="$(env -u IPERF_SERVERS bash "$ORCH" "$@" 2>&1)"
    RUN_RC=$?
    export RUN_OUT RUN_RC
}

# ---- gen: writing the plan -------------------------------------------------

test_gen_writes_plan_with_hosts_and_settings() {
    write_server_list h1 h2 h3 >/dev/null
    run_orch gen
    assert_status 0 "$RUN_RC" "gen should succeed" || return 1
    assert_file_exists "iperf_plan.conf" || return 1
    local plan; plan=$(cat iperf_plan.conf)
    assert_contains "$plan" "h1" "plan should list host h1" || return 1
    assert_contains "$plan" "h3" "plan should list host h3" || return 1
    assert_contains "$plan" "mode=parallel" || return 1
    assert_contains "$plan" "port=5001" || return 1
    assert_contains "$plan" "duration=10" || return 1
}

test_gen_records_flag_overrides_and_mode() {
    write_server_list h1 h2 >/dev/null
    run_orch --port 9999 --duration 3 gen rolling
    assert_status 0 "$RUN_RC" "gen with flags should succeed" || return 1
    local plan; plan=$(cat iperf_plan.conf)
    assert_contains "$plan" "port=9999" || return 1
    assert_contains "$plan" "duration=3" || return 1
    assert_contains "$plan" "mode=rolling" || return 1
}

test_gen_without_server_list_dies() {
    run_orch gen
    assert_ne 0 "$RUN_RC" "gen with no server list should fail" || return 1
    assert_contains "$RUN_OUT" "no server list" || return 1
}

test_gen_rejects_unknown_argument() {
    write_server_list h1 h2 >/dev/null
    run_orch gen bogus-mode
    [ "$RUN_RC" -ne 0 ] || { echo "gen bogus-mode should fail" >&2; return 1; }
    assert_contains "$RUN_OUT" "unknown argument" || return 1
}

# ---- plan loading + precedence --------------------------------------------

test_plan_settings_become_defaults() {
    write_server_list h1 h2 >/dev/null
    run_orch --port 9876 gen
    assert_status 0 "$RUN_RC" || return 1
    # help-advanced echoes the effective config values.
    run_orch_noenv help-advanced
    assert_contains "$RUN_OUT" "IPERF_PORT=9876" "plan port should be the default" || return 1
}

test_cli_flag_beats_plan_value() {
    write_server_list h1 h2 >/dev/null
    run_orch --port 9876 gen
    run_orch_noenv --port 1234 help-advanced
    assert_contains "$RUN_OUT" "IPERF_PORT=1234" "CLI flag should beat the plan" || return 1
}

test_env_var_beats_plan_value() {
    write_server_list h1 h2 >/dev/null
    run_orch --port 9876 gen
    RUN_OUT="$(env -u IPERF_SERVERS IPERF_PORT=2222 bash "$ORCH" help-advanced 2>&1)"
    assert_contains "$RUN_OUT" "IPERF_PORT=2222" "env var should beat the plan" || return 1
}

# An empty variable is unset for a setting whose empty value means "the
# default": the plan's value applies (IO-027). 2.13.2 took the built-in
# default instead: 10, the local user and /tmp/iperf_orchestrator.
test_empty_env_var_leaves_the_plan_value() {
    printf '# duration=20 remote_dir=/x/y ssh_user=ops bandwidth=1g\nh1\nh2\n' > iperf_plan.conf
    RUN_OUT="$(env -u IPERF_SERVERS IPERF_DURATION= REMOTE_DIR= SSH_USER= bash "$ORCH" -q help-advanced 2>&1)"
    assert_contains "$RUN_OUT" "    IPERF_DURATION=20" || return 1
    assert_contains "$RUN_OUT" "    REMOTE_DIR=/x/y" || return 1
    assert_contains "$RUN_OUT" "    SSH_USER=ops" || return 1
    assert_contains "$RUN_OUT" "    IPERF_BANDWIDTH=1g" || return 1
}

# ... but an empty iperf value or bind still clears the plan's value.
test_empty_iperf_value_still_clears_the_plan_value() {
    printf '# bandwidth=1g bind=eth1\nh1\nh2\n' > iperf_plan.conf
    RUN_OUT="$(env -u IPERF_SERVERS IPERF_BANDWIDTH= IPERF_BIND= bash "$ORCH" -q help-advanced 2>&1)"
    assert_contains "$RUN_OUT" "    IPERF_BANDWIDTH=   # iperf2 -b" || return 1
    assert_contains "$RUN_OUT" "    IPERF_BIND=             # iperf2 -B" || return 1
}

test_plan_doubles_as_server_list() {
    write_server_list h1 h2 >/dev/null
    run_orch gen
    run_orch_noenv help-advanced
    assert_contains "$RUN_OUT" "iperf_plan.conf" "plan should serve as the server list" || return 1
}

test_regenerating_preserves_unoverridden_settings() {
    write_server_list h1 h2 >/dev/null
    run_orch --port 7777 gen
    # Second gen without flags: the existing plan's settings are this
    # invocation's defaults, so port must round-trip.
    run_orch_noenv gen
    assert_status 0 "$RUN_RC" "re-gen should succeed" || return 1
    assert_contains "$(cat iperf_plan.conf)" "port=7777" \
        "re-running gen must not lose plan settings" || return 1
}

# gen writes server_bind= as --server-bind was given, and leaves it empty
# when it only follows --bind, so a later --bind, or bind= edited in the
# plan, moves the daemons too (shared_tools IO-040). 2.13.2 wrote the
# copied pattern, which then kept the daemons on the old one.
test_gen_leaves_server_bind_empty_when_it_follows_bind() {
    write_server_list h1 h2 >/dev/null
    run_orch --bind eth1 gen
    assert_status 0 "$RUN_RC" "gen --bind eth1: $RUN_OUT" || return 1
    grep -qx '# bind=eth1 server_bind=' iperf_plan.conf || {
        echo "expected '# bind=eth1 server_bind=':" >&2; grep '^# bind=' iperf_plan.conf >&2; return 1; }
    run_orch_noenv --bind eth2 help-advanced
    assert_contains "$RUN_OUT" "IPERF_SERVER_BIND=eth2 " "a later --bind moves the daemons too" || return 1
    sed -i 's/^# bind=eth1 /# bind=eth3 /' iperf_plan.conf
    run_orch_noenv help-advanced
    assert_contains "$RUN_OUT" "IPERF_SERVER_BIND=eth3 " "so does bind= edited in the plan" || return 1
}

test_gen_writes_server_bind_as_given() {
    write_server_list h1 h2 >/dev/null
    local sb
    for sb in eth0 eth1 any; do
        rm -f iperf_plan.conf
        run_orch --bind eth1 --server-bind "$sb" gen
        assert_status 0 "$RUN_RC" "gen --server-bind $sb: $RUN_OUT" || return 1
        grep -qx "# bind=eth1 server_bind=$sb" iperf_plan.conf || {
            echo "expected '# bind=eth1 server_bind=$sb':" >&2; grep '^# bind=' iperf_plan.conf >&2; return 1; }
    done
    # A plan an older gen --bind wrote keeps its server_bind= when gen runs
    # again: nothing changes that was not asked for.
    printf '# bind=eth1 server_bind=eth1\nh1\nh2\n' > iperf_plan.conf
    run_orch_noenv gen
    assert_status 0 "$RUN_RC" "re-gen: $RUN_OUT" || return 1
    grep -qx '# bind=eth1 server_bind=eth1' iperf_plan.conf || {
        echo "re-gen should keep server_bind=eth1:" >&2; grep '^# bind=' iperf_plan.conf >&2; return 1; }
}

test_explicit_missing_plan_dies_for_non_gen_commands() {
    run_orch --plan "$TEST_TMPDIR/nope.conf" status
    [ "$RUN_RC" -ne 0 ] || { echo "missing --plan should fail for status" >&2; return 1; }
    assert_contains "$RUN_OUT" "plan file not found" || return 1
}

test_gen_may_name_a_plan_that_does_not_exist_yet() {
    write_server_list h1 h2 >/dev/null
    run_orch --plan "$TEST_TMPDIR/new_plan.conf" gen
    assert_status 0 "$RUN_RC" "gen should create a brand-new --plan path" || return 1
    assert_file_exists "$TEST_TMPDIR/new_plan.conf" || return 1
}

test_plan_mode_key_sets_default_run_mode() {
    write_server_list h1 h2 >/dev/null
    run_orch gen rolling
    # A dry-run through run-tests shows the mode line without SSHing (its
    # files go to a directory of its own under TMPDIR, IO-036).
    TMPDIR="$TEST_TMPDIR" run_orch_noenv --dry-run run-tests
    assert_contains "$RUN_OUT" "Mode: rolling" "plan mode= should drive run-tests" || return 1
}

# ---- what the plan reader takes as a setting (IO-025) ----------------------

# run_plan ARGS...: the orchestrator with the plan's own hosts (as
# run_orch_noenv), stdout in RUN_OUT and stderr in RUN_ERR.
run_plan() {
    RUN_OUT="$(env -u IPERF_SERVERS bash "$ORCH" "$@" 2>"$TEST_TMPDIR/stderr")"
    RUN_RC=$?
    RUN_ERR="$(cat "$TEST_TMPDIR/stderr")"
}

# A key the tool does not know is reported, with its line and the plan.
test_plan_unknown_key_is_reported() {
    write_server_list h1 h2 >/dev/null
    run_orch gen
    echo "# duraton=60" >> iperf_plan.conf
    local n; n=$(wc -l < iperf_plan.conf)
    run_plan -q help-advanced
    assert_contains "$RUN_ERR" "WARN: the plan ./iperf_plan.conf, line $n: unknown key duraton= (ignored)" || return 1
    assert_contains "$RUN_OUT" "IPERF_DURATION=10" || return 1
}

# A note that holds a key=value word among other words is a comment: it
# sets nothing, and the word is reported.
test_plan_note_holding_a_setting_is_not_read() {
    write_server_list h1 h2 >/dev/null
    run_orch gen
    sed -i '1i # node02 moved to port=5003 last week' iperf_plan.conf
    run_plan -q help-advanced
    assert_contains "$RUN_OUT" "IPERF_PORT=5001" "the note must not set the port" || return 1
    assert_contains "$RUN_ERR" "WARN: the plan ./iperf_plan.conf, line 1: port= is not read" || return 1
    assert_contains "$RUN_ERR" "# node02 moved to port=5003 last week" || return 1
}

# A key given twice is reported, naming both lines, and the later value is
# the one used: a line added at the end of a plan changes it.
test_plan_key_given_twice_takes_the_later_value() {
    write_server_list h1 h2 >/dev/null
    run_orch gen
    local first; first=$(grep -n '^# port=' iperf_plan.conf | cut -d: -f1)
    echo "# duration=60" >> iperf_plan.conf
    local n; n=$(wc -l < iperf_plan.conf)
    run_plan -q help-advanced
    assert_contains "$RUN_OUT" "IPERF_DURATION=60" "the later value wins" || return 1
    assert_contains "$RUN_ERR" "line $n: duration= was already given on line $first; the value on line $n ('60') is used" || return 1
}

# Every plan gen writes loads with nothing on stderr but the announcement.
test_plans_from_gen_load_without_warnings() {
    write_server_list h1 h2 h3 >/dev/null
    local args
    for args in "" "--grid" "rolling --grid"; do
        rm -f iperf_plan.conf
        # shellcheck disable=SC2086
        run_orch --bandwidth 1g --bind eth0 gen $args
        assert_status 0 "$RUN_RC" "gen $args: $RUN_OUT" || return 1
        run_plan hints
        assert_status 0 "$RUN_RC" "$RUN_ERR" || return 1
        assert_eq "1" "$(printf '%s\n' "$RUN_ERR" | grep -c .)" "gen $args: stderr: $RUN_ERR" || return 1
        assert_contains "$RUN_ERR" "Using plan ./iperf_plan.conf from the current directory" || return 1
        # And again after gen has rewritten its own plan.
        run_plan gen $args
        assert_not_contains "$RUN_ERR" "WARN" "re-gen $args" || return 1
    done
}

# ---- what re-running gen keeps (IO-026) ------------------------------------

# A plan from gen for h1..h4, then edited by hand: a note, a host commented
# out, and two keys gen did not write.
hand_edited_plan() {
    write_server_list h1 h2 h3 h4 >/dev/null
    run_orch gen
    sed -i 's/^h3$/# h3  (PSU fault, back on Friday)/' iperf_plan.conf
    printf '%s\n' '# the rack 2 hosts share a switch' '# start_delay=10 ssh_jobs=4' >> iperf_plan.conf
}

test_regen_keeps_comments_hosts_and_hand_added_keys() {
    hand_edited_plan
    local before; before=$(grep -v '^# [a-z_]*=' iperf_plan.conf)
    run_orch_noenv --port 5201 gen
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    local plan; plan=$(cat iperf_plan.conf)
    assert_contains "$plan" "port=5201" || return 1
    assert_contains "$plan" "# h3  (PSU fault, back on Friday)" "the commented-out host" || return 1
    assert_contains "$plan" "# the rack 2 hosts share a switch" "the note" || return 1
    assert_contains "$plan" "ssh_jobs=4" || return 1
    assert_contains "$plan" "start_delay=10" || return 1
    # Every line but the settings lines is as it was, in its order.
    assert_eq "$before" "$(grep -v '^# [a-z_]*=' iperf_plan.conf)" "the plan's other lines" || return 1
    # And the next command uses the keys it kept.
    run_orch_noenv help-advanced
    assert_contains "$RUN_OUT" "START_DELAY=10" || return 1
    assert_contains "$RUN_OUT" "IPERF_SSH_JOBS=4" || return 1
}

# With --servers the hosts come from that list; the lines of the old plan
# that are not carried over are named.
test_regen_with_servers_names_what_it_drops() {
    hand_edited_plan
    printf 'n1\nn2\n' > "$TEST_TMPDIR/other.txt"
    run_orch_noenv --servers "$TEST_TMPDIR/other.txt" gen
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "WARN: gen: not carried over from the old plan iperf_plan.conf:" || return 1
    assert_contains "$RUN_OUT" "# h3  (PSU fault, back on Friday)" || return 1
    assert_contains "$RUN_OUT" "# the rack 2 hosts share a switch" || return 1
    assert_contains "$RUN_OUT" "3 host line(s), replaced by the hosts in $TEST_TMPDIR/other.txt" || return 1
    assert_contains "$(cat iperf_plan.conf)" "# ssh_jobs=4 start_delay=10" "the plan's keys are still in force" || return 1
}

# Re-run on a grid plan, gen keeps its blanked cells and its comment lines.
test_regen_keeps_a_grids_blanked_cells_and_comments() {
    write_server_list h1 h2 h3 >/dev/null
    run_orch gen --grid
    sed -i 's/^h1,,x,x$/h1,,,x/' iperf_plan.conf
    echo "# h1 -> h2 is a known slow path" >> iperf_plan.conf
    run_orch_noenv --duration 7 gen
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    local plan; plan=$(cat iperf_plan.conf)
    assert_contains "$plan" "h1,,,x" "the blanked cell" || return 1
    assert_contains "$plan" "# h1 -> h2 is a known slow path" || return 1
    assert_contains "$plan" "duration=7" || return 1
}

# ssh_jobs=, start_delay= and output= are written when a flag, a variable
# or the plan set them, and not for their built-in defaults.
test_gen_writes_the_optional_keys_only_when_set() {
    write_server_list h1 h2 >/dev/null
    RUN_OUT=$(env -u RESULTS_BASE bash "$ORCH" -q gen 2>&1)
    local plan; plan=$(cat iperf_plan.conf)
    assert_not_contains "$plan" "ssh_jobs=" || return 1
    assert_not_contains "$plan" "start_delay=" || return 1
    assert_not_contains "$plan" "output=" || return 1
    rm -f iperf_plan.conf
    RUN_OUT=$(env -u RESULTS_BASE START_DELAY=12 bash "$ORCH" -q --ssh-jobs 3 --output "$TEST_TMPDIR/out" gen 2>&1)
    assert_contains "$(cat iperf_plan.conf)" "# ssh_jobs=3 start_delay=12 output=$TEST_TMPDIR/out" || return 1
}

# ---- mode= is checked before any host is contacted (IO-023) ----------------
#
# 2.13.2 took the plan's mode= as it was: gen copied a misspelt one into the
# plan it wrote, run and all refused it as "cmd_all: unknown argument", and
# start started every daemon before it died at the tests.

_plan_with_bad_mode() {
    install_fake_ssh
    printf '# mode=paralel\nh1\nh2\n' > iperf_plan.conf
}

test_start_with_a_bad_plan_mode_starts_no_daemon() {
    _plan_with_bad_mode
    PATH="$FAKE_BIN:$PATH" run_orch_noenv start
    assert_ne 0 "$RUN_RC" "start with mode=paralel should fail" || return 1
    assert_contains "$RUN_OUT" "start: unknown mode 'paralel' from IPERF_MODE / mode= in the plan ./iperf_plan.conf" || return 1
    if grep -q "start-server" "$FAKE_SSH_LOG"; then
        echo "start started a daemon before refusing the mode:" >&2; cat "$FAKE_SSH_LOG" >&2
        return 1
    fi
    [ ! -s "$FAKE_SSH_LOG" ] || { echo "start contacted a host" >&2; return 1; }
}

test_run_with_a_bad_plan_mode_names_mode_not_cmd_all() {
    _plan_with_bad_mode
    PATH="$FAKE_BIN:$PATH" run_orch_noenv run
    assert_ne 0 "$RUN_RC" "run with mode=paralel should fail" || return 1
    assert_contains "$RUN_OUT" "run: unknown mode 'paralel'" || return 1
    assert_contains "$RUN_OUT" "mode= in the plan ./iperf_plan.conf" || return 1
    assert_contains "$RUN_OUT" "IPERF_MODE" || return 1
    assert_contains "$RUN_OUT" "parallel, sequential-host, sequential-pair or rolling" || return 1
    assert_not_contains "$RUN_OUT" "cmd_all" || return 1
    [ ! -s "$FAKE_SSH_LOG" ] || { echo "run contacted a host" >&2; return 1; }
}

test_all_and_run_tests_refuse_a_bad_plan_mode() {
    _plan_with_bad_mode
    local c
    for c in all run-tests; do
        PATH="$FAKE_BIN:$PATH" run_orch_noenv "$c"
        assert_ne 0 "$RUN_RC" "$c with mode=paralel should fail" || return 1
        assert_contains "$RUN_OUT" "$c: unknown mode 'paralel'" || return 1
    done
    [ ! -s "$FAKE_SSH_LOG" ] || { echo "a host was contacted" >&2; return 1; }
}

test_gen_refuses_a_bad_plan_mode_and_a_given_mode_repairs_it() {
    _plan_with_bad_mode
    run_orch_noenv gen
    assert_ne 0 "$RUN_RC" "gen should refuse mode=paralel" || return 1
    assert_contains "$RUN_OUT" "gen: unknown mode 'paralel'" || return 1
    assert_contains "$(cat iperf_plan.conf)" "mode=paralel" "the refused gen must not rewrite the plan" || return 1
    IPERF_MODE=paralel run_orch --servers iperf_plan.conf --plan "$TEST_TMPDIR/new.conf" gen
    assert_ne 0 "$RUN_RC" "gen should refuse IPERF_MODE=paralel" || return 1
    [ ! -e "$TEST_TMPDIR/new.conf" ] || { echo "gen wrote a plan with a bad mode" >&2; return 1; }
    run_orch_noenv gen parallel
    assert_status 0 "$RUN_RC" "gen parallel should repair the plan: $RUN_OUT" || return 1
    assert_contains "$(cat iperf_plan.conf)" "mode=parallel" || return 1
    assert_not_contains "$(cat iperf_plan.conf)" "mode=paralel" || return 1
}

test_all_names_itself_for_an_unknown_argument() {
    write_server_list h1 h2 >/dev/null
    install_fake_ssh
    PATH="$FAKE_BIN:$PATH" run_orch all foo
    assert_ne 0 "$RUN_RC" "all foo should fail" || return 1
    assert_contains "$RUN_OUT" "ERROR: all: unknown argument: foo" || return 1
    assert_not_contains "$RUN_OUT" "cmd_all" || return 1
}

# ---- the verbs (function-level, via sourced stubs) -------------------------

test_start_runs_servers_then_tests_in_order() {
    cmd_start_servers() { PARALLEL_FAILED=(); echo "STUB start-servers"; }
    cmd_run_tests()     { echo "STUB run-tests mode=$1"; }
    local out; out=$(cmd_start sequential-host)
    assert_contains "$out" "STUB start-servers" || return 1
    assert_contains "$out" "STUB run-tests mode=sequential-host" || return 1
}

test_start_mode_defaults_to_plan_mode() {
    cmd_start_servers() { PARALLEL_FAILED=(); }
    cmd_run_tests()     { echo "STUB mode=$1"; }
    IPERF_MODE=rolling
    local out; out=$(cmd_start)
    assert_contains "$out" "STUB mode=rolling" || return 1
}

test_start_dies_when_daemons_fail_without_keep_going() {
    cmd_start_servers() { PARALLEL_FAILED=(h1); }
    cmd_run_tests()     { echo "STUB run-tests"; }
    local out rc
    out=$( (cmd_start) 2>&1 ); rc=$?
    [ "$rc" -ne 0 ] || { echo "cmd_start should die on daemon failures" >&2; return 1; }
    assert_not_contains "$out" "STUB run-tests" "must not run tests after failed start" || return 1
    out=$( (cmd_start --keep-going) 2>&1 ) || return 1
    assert_contains "$out" "STUB run-tests" "--keep-going should press on" || return 1
}

test_run_for_maps_to_total_time_in_rolling_mode() {
    cmd_all()             { echo "STUB all mode=$1 total=$IPERF_TOTAL_TIME dur=$IPERF_DURATION"; }
    cmd_results_summary() { :; }
    local out; out=$(cmd_run rolling --for 77)
    assert_contains "$out" "STUB all mode=rolling total=77" || return 1
}

test_run_for_maps_to_duration_in_other_modes() {
    cmd_all()             { echo "STUB all mode=$1 total=$IPERF_TOTAL_TIME dur=$IPERF_DURATION"; }
    cmd_results_summary() { :; }
    local out; out=$(cmd_run --for 5)
    assert_contains "$out" "STUB all mode=parallel" || return 1
    assert_contains "$out" "dur=5" || return 1
}

test_run_runs_summary_after_all() {
    cmd_all()             { echo "STUB all"; }
    cmd_results_summary() { echo "STUB summary"; }
    local out; out=$(cmd_run)
    assert_contains "$out" "STUB all" || return 1
    assert_contains "$out" "STUB summary" || return 1
}

test_run_rejects_non_numeric_for() {
    run_orch run --for abc
    [ "$RUN_RC" -ne 0 ] || { echo "run --for abc should fail" >&2; return 1; }
}

test_summarize_shows_pivot_then_summary() {
    cmd_process()         { RESULTS_DIR="$RESULTS_BASE/test-run"; }
    cmd_results_summary() { echo "STUB summary"; }
    mkdir -p "$RESULTS_BASE/test-run"
    echo "STUB pivot table" > "$RESULTS_BASE/test-run/iperf_pivot.txt"
    local out; out=$(cmd_summarize)
    assert_contains "$out" "STUB pivot table" || return 1
    assert_contains "$out" "STUB summary" || return 1
}

# ---- stop / clean over the fake fleet --------------------------------------

test_stop_kills_daemons_and_points_at_next_steps() {
    write_server_list h1 h2 >/dev/null
    install_fake_ssh
    PATH="$FAKE_BIN:$PATH" run_orch stop
    assert_status 0 "$RUN_RC" || return 1
    grep -q ": iperf-orchestrator stop-server" "$FAKE_SSH_LOG" || { echo "stop should stop the daemons" >&2; return 1; }
    assert_contains "$RUN_OUT" "summarize" "stop should mention summarize" || return 1
    assert_contains "$RUN_OUT" "clean" "stop should mention clean" || return 1
}

test_clean_reports_verified_removal() {
    write_server_list h1 h2 >/dev/null
    install_fake_ssh
    PATH="$FAKE_BIN:$PATH" run_orch clean --yes
    assert_status 0 "$RUN_RC" "clean should succeed on a healthy fleet" || return 1
    assert_contains "$RUN_OUT" "CLEAN" || return 1
    assert_contains "$RUN_OUT" "no trace left" || return 1
}

test_clean_fails_loudly_when_a_host_is_left_dirty() {
    write_server_list h1 h2 >/dev/null
    install_fake_ssh
    echo h2 > "$FAKE_BIN/unreachable"
    PATH="$FAKE_BIN:$PATH" run_orch clean --yes
    [ "$RUN_RC" -ne 0 ] || { echo "clean must fail when a host keeps leftovers" >&2; return 1; }
    assert_contains "$RUN_OUT" "LEFTOVER" || return 1
}

# clean on a terminal asks (IO-004): 'n' stops before any host is
# contacted, 'y' goes on. A pty from Python's standard library stands in
# for the terminal.
_clean_on_a_tty() {
    python3 - "$1" bash "$ORCH" clean <<'PY'
import os, pty, sys
ans = sys.argv[1]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])
out, sent = b"", False
while True:
    try:
        d = os.read(fd, 4096)
    except OSError:
        break
    if not d:
        break
    out += d
    if not sent and b"[y/N]" in out:
        os.write(fd, (ans + "\n").encode())
        sent = True
_, st = os.waitpid(pid, 0)
sys.stdout.write(out.decode("utf-8", "replace"))
sys.exit(1 if st else 0)
PY
}

test_clean_asks_on_a_terminal() {
    command -v python3 >/dev/null || { echo "  (no python3; skipped)"; return 0; }
    write_server_list h1 h2 >/dev/null
    install_fake_ssh
    local out rc
    out=$(PATH="$FAKE_BIN:$PATH" _clean_on_a_tty n 2>&1); rc=$?
    assert_ne 0 "$rc" "clean answered 'n' must fail" || return 1
    assert_contains "$out" "Continue? [y/N]" || return 1
    assert_contains "$out" "not confirmed; nothing was stopped or removed" || return 1
    [ ! -s "$FAKE_SSH_LOG" ] || { echo "clean answered 'n' contacted a host" >&2; return 1; }
    out=$(PATH="$FAKE_BIN:$PATH" _clean_on_a_tty y 2>&1); rc=$?
    assert_eq 0 "$rc" "clean answered 'y' should succeed: $out" || return 1
    assert_contains "$out" "no trace left" || return 1
}

test_clean_without_yes_refuses_off_a_terminal() {
    write_server_list h1 h2 >/dev/null
    install_fake_ssh
    PATH="$FAKE_BIN:$PATH" run_orch clean < /dev/null
    assert_ne 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "Pass --yes to confirm" || return 1
    [ ! -s "$FAKE_SSH_LOG" ] || { echo "clean without --yes contacted a host" >&2; return 1; }
}

# ---- hints -----------------------------------------------------------------

test_hints_prints_goal_to_command_cheatsheet() {
    run_orch hints
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "What do you want to know?" || return 1
    assert_contains "$RUN_OUT" "sequential-pair" || return 1
    assert_contains "$RUN_OUT" "rolling" || return 1
}

test_hints_sizes_estimates_to_the_fleet() {
    write_server_list h1 h2 h3 h4 >/dev/null
    run_orch hints
    assert_contains "$RUN_OUT" "Sized for your fleet (4 hosts" || return 1
    assert_contains "$RUN_OUT" "12 directed tests" "4 hosts = 12 directed edges" || return 1
}

test_hints_count_the_cpu_samplers_tail_in_each_round() {
    # IO-072: every run script samples the CPU for --duration + 4 s and
    # waits for it, so a round lasts at least 14 s at the default 10 s
    # tests. Four hosts: 12 sequential-pair rounds of 14 s = 2m48s; the
    # parallel round also waits --start-delay 30: 44 s.
    write_server_list h1 h2 h3 h4 >/dev/null
    run_orch hints
    assert_contains "$RUN_OUT" "12 rounds of 14s; about 2m48s wall" || return 1
    assert_contains "$RUN_OUT" "12 directed tests at once; about 44s wall" || return 1
    assert_contains "$RUN_OUT" "leave out the time to open each round's SSH sessions" || return 1
    # The estimate and the run script's sampler follow from one value.
    grep -qF 'SAMPLE_DURATION=\$(( DURATION + $CPU_SAMPLE_TAIL ))' "$ORCH" || {
        echo "the run script's sampler should use CPU_SAMPLE_TAIL" >&2; return 1; }
    ! grep -q 'DURATION + 4 ))' "$ORCH" || {
        echo "a literal 4-second tail is left in the script" >&2; return 1; }
}

# ---- runner ----------------------------------------------------------------

run_test test_gen_writes_plan_with_hosts_and_settings
run_test test_gen_records_flag_overrides_and_mode
run_test test_gen_without_server_list_dies
run_test test_gen_rejects_unknown_argument
run_test test_plan_settings_become_defaults
run_test test_cli_flag_beats_plan_value
run_test test_env_var_beats_plan_value
run_test test_empty_env_var_leaves_the_plan_value
run_test test_empty_iperf_value_still_clears_the_plan_value
run_test test_plan_doubles_as_server_list
run_test test_regenerating_preserves_unoverridden_settings
run_test test_gen_leaves_server_bind_empty_when_it_follows_bind
run_test test_gen_writes_server_bind_as_given
run_test test_explicit_missing_plan_dies_for_non_gen_commands
run_test test_gen_may_name_a_plan_that_does_not_exist_yet
run_test test_plan_mode_key_sets_default_run_mode
run_test test_plan_unknown_key_is_reported
run_test test_plan_note_holding_a_setting_is_not_read
run_test test_plan_key_given_twice_takes_the_later_value
run_test test_plans_from_gen_load_without_warnings
run_test test_regen_keeps_comments_hosts_and_hand_added_keys
run_test test_regen_with_servers_names_what_it_drops
run_test test_regen_keeps_a_grids_blanked_cells_and_comments
run_test test_gen_writes_the_optional_keys_only_when_set
run_test test_start_with_a_bad_plan_mode_starts_no_daemon
run_test test_run_with_a_bad_plan_mode_names_mode_not_cmd_all
run_test test_all_and_run_tests_refuse_a_bad_plan_mode
run_test test_gen_refuses_a_bad_plan_mode_and_a_given_mode_repairs_it
run_test test_all_names_itself_for_an_unknown_argument
run_test test_start_runs_servers_then_tests_in_order
run_test test_start_mode_defaults_to_plan_mode
run_test test_start_dies_when_daemons_fail_without_keep_going
run_test test_run_for_maps_to_total_time_in_rolling_mode
run_test test_run_for_maps_to_duration_in_other_modes
run_test test_run_runs_summary_after_all
run_test test_run_rejects_non_numeric_for
run_test test_summarize_shows_pivot_then_summary
run_test test_stop_kills_daemons_and_points_at_next_steps
run_test test_clean_reports_verified_removal
run_test test_clean_fails_loudly_when_a_host_is_left_dirty
run_test test_clean_asks_on_a_terminal
run_test test_clean_without_yes_refuses_off_a_terminal
run_test test_hints_prints_goal_to_command_cheatsheet
run_test test_hints_sizes_estimates_to_the_fleet
run_test test_hints_count_the_cpu_samplers_tail_in_each_round

report_tests
