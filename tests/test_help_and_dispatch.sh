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

report_tests
