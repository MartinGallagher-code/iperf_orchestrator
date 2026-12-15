#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Smoke tests for the help/usage text and the top-level subcommand
# dispatcher.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

test_help_with_no_args_prints_first_run_banner() {
    run_orch
    assert_status 0 "$RUN_RC" "no-args invocation should exit 0" || return 1
    assert_contains "$RUN_OUT" "iperf-orchestrator.sh" "banner missing program name" || return 1
    assert_contains "$RUN_OUT" "Quick start" "banner missing 'Quick start' header" || return 1
    assert_contains "$RUN_OUT" "--servers" "banner should mention --servers" || return 1
    assert_contains "$RUN_OUT" "all" "banner should mention 'all'" || return 1
    assert_contains "$RUN_OUT" "--help" "banner should mention --help" || return 1
    assert_contains "$RUN_OUT" "--version" "banner should mention --version" || return 1
    # Banner should be terse, not the full usage.
    if echo "$RUN_OUT" | grep -q '^USAGE:$'; then
        echo "no-args output should be the brief banner, not full usage" >&2
        return 1
    fi
}

test_help_explicit_subcommand() {
    run_orch help
    assert_status 0 "$RUN_RC" "help subcommand should exit 0" || return 1
    assert_contains "$RUN_OUT" "USAGE:" "help should print usage" || return 1
}

test_help_dash_h_flag() {
    run_orch -h
    assert_status 0 "$RUN_RC" "-h should exit 0" || return 1
    assert_contains "$RUN_OUT" "USAGE:" "-h should print usage" || return 1
}

test_help_double_dash_help_flag() {
    run_orch --help
    assert_status 0 "$RUN_RC" "--help should exit 0" || return 1
    assert_contains "$RUN_OUT" "USAGE:" "--help should print usage" || return 1
}

test_version_flag() {
    run_orch --version
    assert_status 0 "$RUN_RC" "--version should exit 0" || return 1
    if ! echo "$RUN_OUT" | grep -qE '^iperf-orchestrator [0-9]+\.[0-9]+\.[0-9]+$'; then
        echo "--version should print 'iperf-orchestrator <semver>', got: $RUN_OUT" >&2
        return 1
    fi
}

test_version_subcommand() {
    run_orch version
    assert_status 0 "$RUN_RC" "version subcommand should exit 0" || return 1
    assert_contains "$RUN_OUT" "iperf-orchestrator" "version output missing program name" || return 1
}

test_version_matches_pyproject() {
    run_orch --version
    local pkg_ver
    pkg_ver=$(sed -nE 's/^version = "([^"]+)"$/\1/p' "$REPO_ROOT/pyproject.toml" | head -n1)
    [ -n "$pkg_ver" ] || {
        echo "could not read version from pyproject.toml" >&2
        return 1
    }
    # Only the first line is the machine-readable identity; the copyright
    # and warranty notice follow it (GNU --version convention).
    assert_eq "iperf-orchestrator $pkg_ver" "$(echo "$RUN_OUT" | head -n 1)" \
        "--version should match the version in pyproject.toml" || return 1
}

test_package_version_matches_pyproject() {
    # The version lives in three places: pyproject.toml, the script's
    # ORCH_VERSION (checked above through --version), and __init__.py,
    # which the docs site scrapes for its title. A pull request that bumps two
    # of them ships a third that lies.
    local pkg_ver init_ver
    pkg_ver=$(sed -nE 's/^version = "([^"]+)"$/\1/p' "$REPO_ROOT/pyproject.toml" | head -n1)
    init_ver=$(sed -nE 's/^__version__ = "([^"]+)"$/\1/p' "$REPO_ROOT/iperf_orchestrator/__init__.py")
    assert_eq "$pkg_ver" "$init_ver" \
        "__version__ in __init__.py should match pyproject.toml" || return 1
}

test_version_shows_copyright_and_license() {
    run_orch --version
    assert_contains "$RUN_OUT" "Copyright (C) 2026 Martin J. Gallagher" || return 1
    assert_contains "$RUN_OUT" "GPL-3.0-or-later" "license identifier" || return 1
    assert_contains "$RUN_OUT" "no warranty" "warranty notice" || return 1
    # The copyright line must agree with the script's own file header,
    # so the two can't drift apart.
    local hdr
    hdr=$(grep -m1 '^# Copyright (C) ' "$REPO_ROOT/iperf_orchestrator/iperf_orchestrator.sh" | sed 's/^# //')
    assert_contains "$RUN_OUT" "$hdr" "copyright must match the file header" || return 1
}

test_unknown_subcommand_is_rejected() {
    run_orch this-is-not-a-real-command
    assert_status 2 "$RUN_RC" "unknown subcommand should exit 2" || return 1
    assert_contains "$RUN_OUT" "Unknown command" "should mention unknown command" || return 1
}

# ---- Help and version after a command (IO-031) ------------------------------
#
# 2.13.2 turned `stop --help` into `stop help`; stop takes no arguments,
# so it dropped the word and stopped every daemon. Asking for help must
# never act on a host.

_fleet_for_help() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
}

test_help_flag_after_stop_prints_help_and_contacts_no_host() {
    _fleet_for_help
    PATH="$FAKE_BIN:$PATH" run_orch stop --help
    assert_status 0 "$RUN_RC" "stop --help should exit 0" || return 1
    assert_contains "$RUN_OUT" "USAGE:" "stop --help should print the help" || return 1
    assert_eq "" "$(cat "$FAKE_SSH_LOG")" "stop --help must contact no host" || return 1
}

test_help_flags_after_daemon_commands_contact_no_host() {
    _fleet_for_help
    local c
    for c in stop-servers start-servers start; do
        PATH="$FAKE_BIN:$PATH" run_orch "$c" -h
        assert_status 0 "$RUN_RC" "$c -h should exit 0" || return 1
        assert_contains "$RUN_OUT" "USAGE:" "$c -h should print the help" || return 1
    done
    assert_eq "" "$(cat "$FAKE_SSH_LOG")" "help after a command must contact no host" || return 1
}

test_help_flag_after_run_prints_help() {
    _fleet_for_help
    PATH="$FAKE_BIN:$PATH" run_orch run --help
    assert_status 0 "$RUN_RC" "run --help should exit 0, not refuse 'help'" || return 1
    assert_contains "$RUN_OUT" "USAGE:" || return 1
    assert_not_contains "$RUN_OUT" "unknown argument" || return 1
    assert_eq "" "$(cat "$FAKE_SSH_LOG")" "run --help must contact no host" || return 1
}

test_help_advanced_flag_after_a_command() {
    _fleet_for_help
    PATH="$FAKE_BIN:$PATH" run_orch check-servers --help-advanced
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "GLOBAL FLAGS" "should print the long help" || return 1
    assert_eq "" "$(cat "$FAKE_SSH_LOG")" || return 1
}

test_version_flag_after_start_servers_prints_version() {
    _fleet_for_help
    PATH="$FAKE_BIN:$PATH" run_orch start-servers --version
    assert_status 0 "$RUN_RC" "start-servers --version should exit 0" || return 1
    if ! echo "$RUN_OUT" | grep -qE '^iperf-orchestrator [0-9]+\.[0-9]+\.[0-9]+$'; then
        echo "start-servers --version should print the version line, got: $RUN_OUT" >&2
        return 1
    fi
    assert_eq "" "$(cat "$FAKE_SSH_LOG")" "start-servers --version must contact no host" || return 1
}

test_help_flag_after_double_dash_is_the_commands_argument() {
    _fleet_for_help
    PATH="$FAKE_BIN:$PATH" run_orch cleanup -- --help
    assert_status 1 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "cleanup: unknown argument: --help" || return 1
    assert_eq "" "$(cat "$FAKE_SSH_LOG")" || return 1
}

# ---- Help and version run whatever is set (IO-034) ---------------------------
#
# They are what someone runs to find out what is wrong. 2.13.2 stopped them
# on a named plan that does not exist (exit 1) and on a number out of range
# (exit 2); every other command still refuses both.

test_help_runs_with_a_missing_named_plan() {
    run_orch --plan nope.conf help
    assert_status 0 "$RUN_RC" "help should run with a missing plan" || return 1
    assert_contains "$RUN_OUT" "USAGE:" || return 1
    assert_not_contains "$RUN_OUT" "plan file not found" || return 1
}

test_version_flag_runs_with_a_missing_named_plan() {
    run_orch --plan nope.conf --version
    assert_status 0 "$RUN_RC" "--version should run with a missing plan" || return 1
    assert_contains "$RUN_OUT" "iperf-orchestrator " || return 1
    assert_not_contains "$RUN_OUT" "plan file not found" || return 1
}

test_banner_runs_with_a_missing_named_plan() {
    run_orch --plan nope.conf
    assert_status 0 "$RUN_RC" "the banner should run with a missing plan" || return 1
    assert_contains "$RUN_OUT" "Quick start" || return 1
}

test_version_runs_with_a_port_out_of_range() {
    run_orch --port 70000 version
    assert_status 0 "$RUN_RC" "version should run with --port 70000" || return 1
    if ! echo "$RUN_OUT" | grep -qE '^iperf-orchestrator [0-9]+\.[0-9]+\.[0-9]+$'; then
        echo "version should print the version line, got: $RUN_OUT" >&2
        return 1
    fi
}

test_help_advanced_shows_and_flags_a_refused_number() {
    run_orch --ssh-jobs x help-advanced
    assert_status 0 "$RUN_RC" "help-advanced should run with --ssh-jobs x" || return 1
    assert_contains "$RUN_OUT" "GLOBAL FLAGS" || return 1
    assert_contains "$RUN_OUT" "IPERF_SSH_JOBS=x" "the value as it stands" || return 1
    assert_contains "$RUN_OUT" "WARN: IPERF_SSH_JOBS / --ssh-jobs must be a non-negative integer (got 'x')" \
        "help-advanced should say the value would be refused" || return 1
}

test_help_advanced_marks_a_missing_plan_not_found() {
    run_orch --plan nope.conf help-advanced
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "Plan file:    nope.conf (not found" || return 1
}

test_help_flag_runs_with_a_bad_number_in_the_cwd_plan() {
    printf '# streams=four\nh1\nh2\n' > iperf_plan.conf
    run_orch --help
    assert_status 0 "$RUN_RC" "--help should run despite streams=four in the plan" || return 1
    assert_contains "$RUN_OUT" "USAGE:" || return 1
    assert_not_contains "$RUN_OUT" "must be a non-negative integer" || return 1
    # IPERF_VERBOSITY is one of the numbers too.
    IPERF_VERBOSITY=x run_orch --help
    assert_status 0 "$RUN_RC" "--help should run despite IPERF_VERBOSITY=x" || return 1
    assert_not_contains "$RUN_OUT" "integer expression" || return 1
}

test_other_commands_still_refuse_them() {
    run_orch --port 70000 hints
    assert_status 2 "$RUN_RC" "hints should still refuse --port 70000" || return 1
    assert_contains "$RUN_OUT" "IPERF_PORT / --port must be <= 65535 (got 70000)" || return 1
    run_orch --plan nope.conf status
    assert_status 1 "$RUN_RC" "status should still refuse a missing plan" || return 1
    assert_contains "$RUN_OUT" "plan file not found: nope.conf" || return 1
}

# ---- Commands refuse arguments they do not take (IO-035) ---------------------
#
# 2.13.2 called most commands without their arguments, so a host name or a
# misspelt flag after one was dropped and the command did its whole job:
# `stop-servers node03` stopped the daemon on every host.

test_commands_that_take_no_arguments_refuse_one() {
    _fleet_for_help
    local args
    for args in "stop-servers node03" "check-iperf --typo" "make-pivot extra"; do
        : > "$FAKE_SSH_LOG"
        # shellcheck disable=SC2086
        PATH="$FAKE_BIN:$PATH" run_orch $args
        assert_status 1 "$RUN_RC" "$args should be refused" || return 1
        assert_contains "$RUN_OUT" "${args%% *}: unknown argument: ${args#* } (${args%% *} takes no arguments)" || return 1
        assert_eq "" "$(cat "$FAKE_SSH_LOG")" "$args must contact no host" || return 1
    done
}

test_run_tests_refuses_a_second_word() {
    _fleet_for_help
    local args word
    for args in "parallel --for 60" "parallel rolling"; do
        : > "$FAKE_SSH_LOG"
        word=${args#parallel }; word=${word%% *}
        # shellcheck disable=SC2086
        PATH="$FAKE_BIN:$PATH" run_orch --start-delay 0 --duration 1 run-tests $args
        assert_status 1 "$RUN_RC" "run-tests $args should be refused" || return 1
        assert_contains "$RUN_OUT" "run-tests: unknown argument: $word " || return 1
        assert_eq "" "$(cat "$FAKE_SSH_LOG")" "run-tests $args must contact no host" || return 1
    done
}

test_run_tests_still_takes_a_mode_and_keep_going() {
    _fleet_for_help
    PATH="$FAKE_BIN:$PATH" run_orch --start-delay 0 --duration 1 run-tests parallel --keep-going
    assert_status 0 "$RUN_RC" "run-tests parallel --keep-going: $RUN_OUT" || return 1
    assert_not_contains "$RUN_OUT" "unknown argument" || return 1
    assert_contains "$RUN_OUT" "Mode: parallel" || return 1
}

test_help_and_version_still_run_whatever_follows() {
    run_orch version extra
    assert_status 0 "$RUN_RC" "version extra" || return 1
    assert_contains "$RUN_OUT" "iperf-orchestrator " || return 1
    run_orch help extra
    assert_status 0 "$RUN_RC" "help extra" || return 1
    assert_contains "$RUN_OUT" "USAGE:" || return 1
}

run_test test_help_with_no_args_prints_first_run_banner
run_test test_help_explicit_subcommand
run_test test_help_dash_h_flag
run_test test_help_double_dash_help_flag
run_test test_version_flag
run_test test_version_subcommand
run_test test_version_matches_pyproject
run_test test_package_version_matches_pyproject
run_test test_version_shows_copyright_and_license
run_test test_unknown_subcommand_is_rejected
run_test test_help_flag_after_stop_prints_help_and_contacts_no_host
run_test test_help_flags_after_daemon_commands_contact_no_host
run_test test_help_flag_after_run_prints_help
run_test test_help_advanced_flag_after_a_command
run_test test_version_flag_after_start_servers_prints_version
run_test test_help_flag_after_double_dash_is_the_commands_argument
run_test test_help_runs_with_a_missing_named_plan
run_test test_version_flag_runs_with_a_missing_named_plan
run_test test_banner_runs_with_a_missing_named_plan
run_test test_version_runs_with_a_port_out_of_range
run_test test_help_advanced_shows_and_flags_a_refused_number
run_test test_help_advanced_marks_a_missing_plan_not_found
run_test test_help_flag_runs_with_a_bad_number_in_the_cwd_plan
run_test test_other_commands_still_refuse_them
run_test test_commands_that_take_no_arguments_refuse_one
run_test test_run_tests_refuses_a_second_word
run_test test_run_tests_still_takes_a_mode_and_keep_going
run_test test_help_and_version_still_run_whatever_follows

report_tests
