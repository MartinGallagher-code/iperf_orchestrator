#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Values that can never be a host, path, run id or iperf value are refused
# before any host is contacted (shared_tools IO-002; the owner chose the
# character sets).
#
# Since 2.6.4 (IO-001) every value reaches a host quoted, as one literal,
# so none of these could run anything; but nothing was refused either.
# --run-id ../../x wrote its run two levels above --output, an empty
# --remote-dir was taken, and a host name holding a quote or a space
# failed only when ssh tried it. Every refusal test below failed on 2.9.0;
# the last two check that ordinary values, IPv6 in both forms among them,
# are still accepted, and that help and version still run.
#
# "No host was contacted" is checked on the stand-in ssh's calls.log,
# which records every ssh and scp. Every test runs under the plain
# stand-in and under the sandbox (run_tests.sh --sandbox).
#
# VALUE_ONLY=<test name> runs just that test (the mutation file,
# test_value_checks_mutations.sh, uses it).

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

orch() { PATH="$FAKE_BIN:$PATH" run_orch "$@"; }

two_hosts() {
    install_fake_ssh
    write_server_list h1 h2 >/dev/null
}

no_host_contacted() {
    [ ! -s "$FAKE_SSH_LOG" ] && return 0
    echo "a host was contacted:" >&2; cat "$FAKE_SSH_LOG" >&2
    return 1
}

# refused NAMES: the last run was refused at startup (exit 2), naming
# NAMES, and touched no host.
refused() {
    assert_status 2 "$RUN_RC" "should be refused: $RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "$1" || return 1
    assert_contains "$RUN_OUT" "is refused" || return 1
    no_host_contacted || return 1
}

test_run_id_that_leaves_the_results_dir_is_refused() {
    two_hosts
    mkdir -p "$TEST_TMPDIR/a/b"
    RESULTS_BASE="$TEST_TMPDIR/a/b/results" orch --run-id ../../escape create-scripts
    refused "--run-id / IPERF_RUN_ID: '../../escape' is refused" || return 1
    [ ! -e "$TEST_TMPDIR/a/escape" ] || { echo "the run was written above --output" >&2; return 1; }
    [ ! -e "$TEST_TMPDIR/a/b/results/latest" ] || { echo "'latest' was pointed at it" >&2; return 1; }
}

test_run_id_outside_the_set_is_refused() {
    two_hosts
    local rid
    for rid in a/b 'nightly run' . .. 'r;x' 'r$(x)' "r'x" $'r\nx'; do
        : > "$FAKE_SSH_LOG"
        orch --run-id "$rid" check-servers
        refused "--run-id / IPERF_RUN_ID:" || { echo "run id: $rid" >&2; return 1; }
        IPERF_RUN_ID="$rid" orch check-servers
        refused "--run-id / IPERF_RUN_ID:" || { echo "IPERF_RUN_ID: $rid" >&2; return 1; }
    done
    # --run-id= names a run, and an empty one is not one.
    orch --run-id= check-servers
    refused "--run-id / IPERF_RUN_ID: '' is refused" || return 1
}

test_empty_remote_dir_is_refused() {
    two_hosts
    orch --remote-dir= check-servers
    refused "--remote-dir / REMOTE_DIR / remote_dir= in the plan: '' is refused" || return 1
}

test_remote_dir_with_a_control_character_is_refused() {
    two_hosts
    orch --remote-dir $'keep\n' check-servers
    refused "--remote-dir / REMOTE_DIR / remote_dir= in the plan: \$'keep\\n' is refused" || return 1
    REMOTE_DIR=$'a\tb' orch check-servers
    refused "--remote-dir / REMOTE_DIR" || return 1
    # From a plan: the tokens are split on whitespace, so a newline or a
    # tab cannot be in one, but any other control character can.
    unset REMOTE_DIR
    printf '# remote_dir=/tmp/a\001b\nh1\nh2\n' > "$TEST_TMPDIR/plan.conf"
    orch --plan "$TEST_TMPDIR/plan.conf" check-servers
    refused "remote_dir= in the plan: \$'/tmp/a\\001b' is refused" || return 1
}

test_ssh_user_outside_the_set_is_refused() {
    two_hosts
    local u
    for u in -oProxyCommand=x '-x' 'a b' 'a;b' 'a$(x)' "a'b" 'a/b'; do
        : > "$FAKE_SSH_LOG"
        orch --ssh-user "$u" check-servers
        refused "--ssh-user / SSH_USER / ssh_user= in the plan:" || { echo "user: $u" >&2; return 1; }
    done
    orch --ssh-user= check-servers
    refused "--ssh-user / SSH_USER / ssh_user= in the plan: '' is refused" || return 1
    unset SSH_USER
    printf '# ssh_user=-oProxyCommand=x\nh1\nh2\n' > "$TEST_TMPDIR/plan.conf"
    orch --plan "$TEST_TMPDIR/plan.conf" check-servers
    refused "ssh_user= in the plan: '-oProxyCommand=x' is refused" || return 1
}

test_iperf_value_outside_the_set_is_refused() {
    two_hosts
    local flag v
    for flag in --bandwidth --length --window --mss; do
        for v in '1g;touch x' '1g$(x)' "1g'x" '1g|x' '1g&' $'1g\tx' '1g`x`' '1g>x'; do
            : > "$FAKE_SSH_LOG"
            orch "$flag" "$v" check-servers
            refused "$flag / IPERF_" || { echo "$flag $v" >&2; return 1; }
        done
    done
    printf '# bandwidth=1g;x\nh1\nh2\n' > "$TEST_TMPDIR/plan.conf"
    orch --plan "$TEST_TMPDIR/plan.conf" check-servers
    refused "bandwidth= in the plan: '1g;x' is refused" || return 1
}

test_single_server_outside_the_set_is_refused() {
    two_hosts
    orch --single-server 'h2$(x)' --start-delay 0 --duration 1 run-tests sequential-host
    refused "--single-server / IPERF_SINGLE_SERVER: 'h2\$(x)' is refused" || return 1
}

# Every command that contacts hosts checks the list first, and names every
# entry it refuses.
test_host_outside_the_set_is_refused() {
    install_fake_ssh
    write_server_list h1 'http://h2' 'h3 h4' "h'5" 'me@h6' '[h7' 'h8$(x)' >/dev/null
    local cmd
    for cmd in check-servers check-iperf start-servers create-scripts distribute-scripts \
               "run-tests parallel" collect-results stop-servers "cleanup --yes" "clean --yes" status; do
        : > "$FAKE_SSH_LOG"
        # shellcheck disable=SC2086
        orch --start-delay 0 --duration 1 $cmd
        assert_ne 0 "$RUN_RC" "$cmd with a bad host" || return 1
        assert_contains "$RUN_OUT" "not a host name or address: 'http://h2', 'h3 h4', 'h'5', 'me@h6', '[h7', 'h8\$(x)' (a host is" "$cmd" || return 1
        assert_contains "$RUN_OUT" "No host was contacted." "$cmd" || return 1
        no_host_contacted || { echo "$cmd" >&2; return 1; }
    done
}

# status asks every host too, so it checks the list as the others do.
test_status_checks_the_server_list_before_asking_hosts() {
    install_fake_ssh
    write_server_list h1 'h2 h3' >/dev/null
    orch status
    assert_status 1 "$RUN_RC" "status with a bad host" || return 1
    assert_contains "$RUN_OUT" "not a host name or address: 'h2 h3'" || return 1
    no_host_contacted || return 1
}

test_gen_refuses_to_write_a_plan_with_a_bad_host() {
    install_fake_ssh
    write_server_list h1 'h2;x' >/dev/null
    orch --plan "$TEST_TMPDIR/new.conf" gen
    assert_ne 0 "$RUN_RC" "gen with a bad host" || return 1
    assert_contains "$RUN_OUT" "not a host name or address: 'h2;x'" || return 1
    [ ! -e "$TEST_TMPDIR/new.conf" ] || { echo "gen wrote the plan anyway" >&2; return 1; }
}

# Nothing an ordinary fleet uses is refused.
test_ordinary_values_are_still_accepted() {
    install_fake_ssh
    write_server_list h1 node-01.example.com 10.0.0.1 2001:db8::1 '[2001:db8::2]' \
        'fe80::1%eth0' '[fe80::1%eth0]' under_score >/dev/null
    local rd="$TEST_TMPDIR/remote dir é" rid
    for rid in 2026-11-16_21-45-17 nightly.v2 -leading-dash; do
        : > "$FAKE_SSH_LOG"
        orch --run-id "$rid" --remote-dir "$rd" --ssh-user a.b@corp \
            --bandwidth '1g -N' --length 128K --window 4M --mss 1460 check-servers
        assert_status 0 "$RUN_RC" "run id $rid: $RUN_OUT" || return 1
        assert_not_contains "$RUN_OUT" "refused" || return 1
        grep -q 'fe80::1%eth0' "$FAKE_SSH_LOG" || { echo "the hosts were not asked" >&2; cat "$FAKE_SSH_LOG" >&2; return 1; }
    done
    TMPDIR="$TEST_TMPDIR" orch --bandwidth 1m,2m --ssh-user svc-iperf_2 --single-server '[2001:db8::2]' \
        --start-delay 0 --duration 1 --dry-run run-tests sequential-host
    assert_not_contains "$RUN_OUT" "refused" "$RUN_OUT" || return 1
    # Overlay values an export takes (IO-037).
    : > "$TEST_TMPDIR/map.txt"
    orch --overlay-window 600 --overlay-line-rate 25000 --overlay-format ndjson \
        --overlay-run ' nightly-2.v1 ' --overlay-map "$TEST_TMPDIR/map.txt" hints
    assert_status 0 "$RUN_RC" "overlay values: $RUN_OUT" || return 1
    orch --overlay-window 0 --overlay-format tsv hints
    assert_status 0 "$RUN_RC" "overlay values: $RUN_OUT" || return 1
}

# The --overlay-* values are checked with the others at startup (IO-037).
# 2.13.2 checked them only when export-overlay ran -- in a run, after every
# test -- and --overlay-window not at all: 'abc' ended in a Python traceback.
test_overlay_values_are_refused_at_startup() {
    two_hosts
    local args
    for args in "--overlay-window abc|IPERF_OVERLAY_WINDOW / --overlay-window must be a non-negative integer (got 'abc')" \
                "--overlay-line-rate 0|IPERF_OVERLAY_LINE_RATE / --overlay-line-rate must be >= 1 (got 0)" \
                "--overlay-format csv|--overlay-format / IPERF_OVERLAY_FORMAT: 'csv' is refused: expected 'tsv' or 'ndjson'" \
                "--overlay-run a b|--overlay-run / IPERF_OVERLAY_RUN: 'a b' is refused" \
                "--overlay-run a\"b|--overlay-run / IPERF_OVERLAY_RUN: 'a\"b' is refused" \
                "--overlay-map $TEST_TMPDIR/no-such-map|--overlay-map / IPERF_OVERLAY_MAP: no such file: '$TEST_TMPDIR/no-such-map'"; do
        : > "$FAKE_SSH_LOG"
        orch "${args%% *}" "$(a=${args#* }; printf '%s' "${a%%|*}")" hints
        assert_status 2 "$RUN_RC" "${args%%|*}: $RUN_OUT" || return 1
        assert_contains "$RUN_OUT" "${args#*|}" || return 1
        assert_not_contains "$RUN_OUT" "Traceback" || return 1
        no_host_contacted || return 1
    done
    # From the environment too.
    IPERF_OVERLAY_WINDOW=abc orch hints
    assert_status 2 "$RUN_RC" "IPERF_OVERLAY_WINDOW=abc" || return 1
    # A map is needed only when an overlay was asked for.
    IPERF_OVERLAY_MAP="$TEST_TMPDIR/no-such-map" orch hints
    assert_status 0 "$RUN_RC" "no overlay asked for: $RUN_OUT" || return 1
    IPERF_OVERLAY_MAP="$TEST_TMPDIR/no-such-map" orch export-overlay
    assert_status 2 "$RUN_RC" "export-overlay with a missing map: $RUN_OUT" || return 1
}

# A run with a bad overlay value stops before it starts, not after the round.
test_a_run_with_a_bad_overlay_value_contacts_no_host() {
    two_hosts
    orch --start-delay 0 --duration 1 run --overlay-window abc
    assert_status 2 "$RUN_RC" "run --overlay-window abc: $RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "--overlay-window must be a non-negative integer (got 'abc')" || return 1
    assert_not_contains "$RUN_OUT" "Traceback" || return 1
    no_host_contacted || return 1
}

# A number from the plan that is not one, or is out of range, names the
# plan's key and the plan as well as the flag and the variable
# (shared_tools IO-022); 2.13.2 named only the flag and the variable.
test_a_number_from_the_plan_names_the_plan_key() {
    two_hosts
    printf '# streams=four\nh1\nh2\n' > "$TEST_TMPDIR/plan.conf"
    orch --plan "$TEST_TMPDIR/plan.conf" hints
    assert_status 2 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "IPERF_STREAMS / --streams / streams= in the plan $TEST_TMPDIR/plan.conf must be a non-negative integer (got 'four')" || return 1
    printf '# port=70000\nh1\nh2\n' > "$TEST_TMPDIR/plan.conf"
    orch --plan "$TEST_TMPDIR/plan.conf" hints
    assert_status 2 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "IPERF_PORT / --port / port= in the plan $TEST_TMPDIR/plan.conf must be <= 65535 (got 70000)" || return 1
    local kv
    for kv in port=x duration=10s host_flows=0 total_time=-1 ssh_jobs=many start_delay=1.5; do
        printf '# %s\nh1\nh2\n' "$kv" > "$TEST_TMPDIR/plan.conf"
        orch --plan "$TEST_TMPDIR/plan.conf" hints
        assert_status 2 "$RUN_RC" "$kv: $RUN_OUT" || return 1
        assert_contains "$RUN_OUT" "${kv%%=*}= in the plan $TEST_TMPDIR/plan.conf must be" "$kv" || return 1
    done
    no_host_contacted || return 1
}

# The same number from a flag or a variable is reported as before.
test_a_number_from_a_flag_names_no_plan() {
    two_hosts
    orch --streams four hints
    assert_status 2 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "iperf-orchestrator: IPERF_STREAMS / --streams must be a non-negative integer (got 'four')" || return 1
    # Over a plan that sets it too: the flag's value is the one refused.
    printf '# streams=2 port=5001\nh1\nh2\n' > "$TEST_TMPDIR/plan.conf"
    orch --plan "$TEST_TMPDIR/plan.conf" --streams four hints
    assert_contains "$RUN_OUT" "iperf-orchestrator: IPERF_STREAMS / --streams must be a non-negative integer (got 'four')" || return 1
    IPERF_PORT=70000 orch --plan "$TEST_TMPDIR/plan.conf" hints
    assert_status 2 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "iperf-orchestrator: IPERF_PORT / --port must be <= 65535 (got 70000)" || return 1
}

# An on/off setting is 0 or 1 (shared_tools IO-028). On 2.13.2 anything
# else was silently off: no_nagle=yes ran without -N, and IPERF_DRY_RUN=true
# was no dry run, so start-servers contacted every host.
test_an_on_off_setting_other_than_0_or_1_is_refused() {
    two_hosts
    printf '# no_nagle=yes\nh1\nh2\n' > "$TEST_TMPDIR/plan.conf"
    orch --plan "$TEST_TMPDIR/plan.conf" hints
    refused "--no-nagle / IPERF_NO_NAGLE / no_nagle= in the plan: 'yes' is refused" || return 1
    IPERF_DRY_RUN=true orch start-servers
    refused "--dry-run / IPERF_DRY_RUN: 'true' is refused" || return 1
    local v
    for v in IPERF_ALLOW_SHARED_REMOTE_DIR IPERF_OVERLAY IPERF_OVERLAY_APPEND IPERF_OVERLAY_REDUCE IPERF_OVERLAY_META; do
        env "$v=on" PATH="$FAKE_BIN:$PATH" bash "$ORCH" check-servers > "$TEST_TMPDIR/out" 2>&1
        RUN_RC=$?; RUN_OUT=$(cat "$TEST_TMPDIR/out")
        refused "'on' is refused" || { echo "$v" >&2; return 1; }
        assert_contains "$RUN_OUT" "$v" || return 1
    done
    # gen writes no plan with such a value.
    IPERF_NO_NAGLE=true orch --plan "$TEST_TMPDIR/new.conf" gen
    refused "IPERF_NO_NAGLE" || return 1
    [ ! -e "$TEST_TMPDIR/new.conf" ] || { echo "gen wrote the plan anyway" >&2; return 1; }
}

# 0 and 1 work as before, and IPERF_NO_NAGLE=0 still undoes a plan's
# no_nagle=1 for one command.
test_on_off_settings_0_and_1_work_as_before() {
    two_hosts
    local s
    printf '# no_nagle=1\nh1\nh2\n' > "$TEST_TMPDIR/plan.conf"
    IPERF_NO_NAGLE=1 orch --run-id n1 create-scripts
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    grep -q -- ' -N ' "$RESULTS_BASE/n1/scripts/run_h1_n1.sh" || { echo "IPERF_NO_NAGLE=1: no -N" >&2; return 1; }
    IPERF_NO_NAGLE=0 orch --plan "$TEST_TMPDIR/plan.conf" --run-id n0 create-scripts
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    ! grep -q -- ' -N ' "$RESULTS_BASE/n0/scripts/run_h1_n0.sh" || { echo "IPERF_NO_NAGLE=0 over no_nagle=1: -N" >&2; return 1; }
    orch --plan "$TEST_TMPDIR/plan.conf" --run-id np create-scripts
    grep -q -- ' -N ' "$RESULTS_BASE/np/scripts/run_h1_np.sh" || { echo "no_nagle=1: no -N" >&2; return 1; }
    IPERF_DRY_RUN=1 orch check-servers
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "DRY-RUN" || return 1
    no_host_contacted || return 1
    IPERF_DRY_RUN=0 orch check-servers
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    [ -s "$FAKE_SSH_LOG" ] || { echo "IPERF_DRY_RUN=0 contacted no host" >&2; return 1; }
}

# help and version show what is set rather than refuse it.
test_help_and_version_run_whatever_is_set() {
    local c
    for c in help --help help-advanced version --version; do
        SSH_USER='John Smith' orch --run-id ../x --bandwidth '1g;x' $c
        assert_status 0 "$RUN_RC" "$c: $RUN_OUT" || return 1
    done
    SSH_USER='John Smith' orch help
    assert_contains "$RUN_OUT" "John Smith" "help shows the value it would refuse" || return 1
}

VALUE_TESTS=(
    test_run_id_that_leaves_the_results_dir_is_refused
    test_run_id_outside_the_set_is_refused
    test_empty_remote_dir_is_refused
    test_remote_dir_with_a_control_character_is_refused
    test_ssh_user_outside_the_set_is_refused
    test_iperf_value_outside_the_set_is_refused
    test_single_server_outside_the_set_is_refused
    test_host_outside_the_set_is_refused
    test_status_checks_the_server_list_before_asking_hosts
    test_gen_refuses_to_write_a_plan_with_a_bad_host
    test_overlay_values_are_refused_at_startup
    test_a_run_with_a_bad_overlay_value_contacts_no_host
    test_ordinary_values_are_still_accepted
    test_a_number_from_the_plan_names_the_plan_key
    test_a_number_from_a_flag_names_no_plan
    test_an_on_off_setting_other_than_0_or_1_is_refused
    test_on_off_settings_0_and_1_work_as_before
    test_help_and_version_run_whatever_is_set
)
for t in "${VALUE_TESTS[@]}"; do
    [ -n "${VALUE_ONLY:-}" ] && [ "$t" != "$VALUE_ONLY" ] && continue
    run_test "$t"
done

report_tests
