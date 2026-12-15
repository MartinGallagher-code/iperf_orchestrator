#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# The installed command: iperf_orchestrator/cli.py, the wrapper pip puts on
# the PATH as `iperf-orchestrator`, which execs the bash script. Every other
# test file runs the script directly; this one runs the wrapper, as
# `python3 -m iperf_orchestrator` with PYTHONPATH at this repository (the
# same cli.main the console script calls).
#
# Its defaults (./results, ./servers.txt) lose to the plan's output= and
# host lines (shared_tools IO-017): 2.13.2 set RESULTS_BASE and
# IPERF_SERVERS, which the script reads as the user's own choice.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

# wrap ARGS...: the installed command, run from $WORK, with stdout and stderr
# together in RUN_OUT. RESULTS_BASE and IPERF_SERVERS (which setup_orch_env
# exports) are left out, as for someone who set neither.
wrap() {
    RUN_OUT=$(cd "$WORK" && env -u RESULTS_BASE -u IPERF_SERVERS \
        PYTHONPATH="$REPO_ROOT${PYTHONPATH:+:$PYTHONPATH}" python3 -m iperf_orchestrator "$@" 2>&1)
    RUN_RC=$?
}

# The script run directly, from $WORK, the same way.
direct() {
    RUN_OUT=$(cd "$WORK" && env -u RESULTS_BASE -u IPERF_SERVERS bash "$ORCH" "$@" 2>&1)
    RUN_RC=$?
}

# A directory holding a four-host servers.txt and a two-host plan two.conf
# whose output= is $WORK/out.
four_and_two() {
    WORK=$(cd "$TEST_TMPDIR" && pwd -P)/work
    mkdir -p "$WORK"
    printf 'h1\nh2\nh3\nh4\n' > "$WORK/servers.txt"
    printf 'h1\nh2\n' > "$WORK/two.txt"
    wrap gen -q --plan two.conf --servers two.txt
    assert_status 0 "$RUN_RC" "gen: $RUN_OUT" || return 1
    echo "# output=$WORK/out" >> "$WORK/two.conf"
}

test_a_named_plan_keeps_its_hosts_and_output() {
    command -v python3 >/dev/null || { echo "  (no python3; skipped)"; return 0; }
    four_and_two || return 1
    wrap --plan two.conf hints
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "Sized for your fleet (2 hosts from two.conf)" || return 1
    wrap --plan two.conf help-advanced
    assert_contains "$RUN_OUT" "Server list:  two.conf" || return 1
    assert_contains "$RUN_OUT" "Results base: $WORK/out" || return 1
}

test_a_plan_named_by_iperf_plan_keeps_its_hosts_and_output() {
    command -v python3 >/dev/null || { echo "  (no python3; skipped)"; return 0; }
    four_and_two || return 1
    IPERF_PLAN=two.conf wrap hints
    assert_contains "$RUN_OUT" "Sized for your fleet (2 hosts from two.conf)" || return 1
    IPERF_PLAN=two.conf wrap help-advanced
    assert_contains "$RUN_OUT" "Server list:  two.conf" || return 1
    assert_contains "$RUN_OUT" "Results base: $WORK/out" || return 1
}

test_the_plan_in_the_current_directory_keeps_its_output() {
    command -v python3 >/dev/null || { echo "  (no python3; skipped)"; return 0; }
    four_and_two || return 1
    mv "$WORK/two.conf" "$WORK/iperf_plan.conf"
    wrap -q help-advanced
    assert_contains "$RUN_OUT" "Server list:  iperf_plan.conf" || return 1
    assert_contains "$RUN_OUT" "Results base: $WORK/out" || return 1
}

# Without a plan the defaults are ./results and ./servers.txt, as before.
test_without_a_plan_the_defaults_are_the_current_directory() {
    command -v python3 >/dev/null || { echo "  (no python3; skipped)"; return 0; }
    four_and_two || return 1
    rm -f "$WORK/two.conf"
    wrap help-advanced
    assert_contains "$RUN_OUT" "Results base: $WORK/results" || return 1
    assert_contains "$RUN_OUT" "Server list:  $WORK/servers.txt" || return 1
    wrap hints
    assert_contains "$RUN_OUT" "Sized for your fleet (4 hosts from servers.txt)" || return 1
}

# A flag or the user's own variable still beats the plan.
test_flags_and_variables_still_beat_the_plan() {
    command -v python3 >/dev/null || { echo "  (no python3; skipped)"; return 0; }
    four_and_two || return 1
    wrap --plan two.conf --servers servers.txt --output "$WORK/flag" help-advanced
    assert_contains "$RUN_OUT" "Server list:  servers.txt" || return 1
    assert_contains "$RUN_OUT" "Results base: $WORK/flag" || return 1
    RUN_OUT=$(cd "$WORK" && PYTHONPATH="$REPO_ROOT" IPERF_SERVERS=servers.txt RESULTS_BASE="$WORK/var" \
        python3 -m iperf_orchestrator --plan two.conf help-advanced 2>&1)
    assert_contains "$RUN_OUT" "Server list:  servers.txt" || return 1
    assert_contains "$RUN_OUT" "Results base: $WORK/var" || return 1
}

# The installed command and the script agree on the same plan and flags.
test_the_installed_command_and_the_script_agree() {
    command -v python3 >/dev/null || { echo "  (no python3; skipped)"; return 0; }
    four_and_two || return 1
    local a b args
    for args in "--plan two.conf" "--plan two.conf --servers servers.txt" "--plan two.conf --output elsewhere"; do
        # shellcheck disable=SC2086
        wrap $args help-advanced; a=$(printf '%s\n' "$RUN_OUT" | grep -E '^    (Server list|Results base):')
        # shellcheck disable=SC2086
        direct $args help-advanced; b=$(printf '%s\n' "$RUN_OUT" | grep -E '^    (Server list|Results base):')
        assert_eq "$b" "$a" "$args" || return 1
    done
}

CLI_TESTS=(
    test_a_named_plan_keeps_its_hosts_and_output
    test_a_plan_named_by_iperf_plan_keeps_its_hosts_and_output
    test_the_plan_in_the_current_directory_keeps_its_output
    test_without_a_plan_the_defaults_are_the_current_directory
    test_flags_and_variables_still_beat_the_plan
    test_the_installed_command_and_the_script_agree
)
for t in "${CLI_TESTS[@]}"; do
    [ -n "${CLI_ONLY:-}" ] && [ "$t" != "$CLI_ONLY" ] && continue
    run_test "$t"
done

report_tests
