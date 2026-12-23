#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Mutation tests for tests/test_adversarial.sh (shared_tools IO-001): a
# suite that cannot fail proves nothing. Each record below reverts ONE fix
# in a copy of the orchestrator -- the text as it is now ('---') becomes
# the text as it was before the fix ('+++') -- and runs the test that
# guards that fix against the copy. The case passes only when that test
# FAILS. A test may guard several fixes, one record each.
#
# A mutation whose '---' text is no longer in the script fails loudly
# ("no longer applies") rather than testing nothing: when a fix moves,
# move its mutation with it.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

# One record per fix: '### <test>', then the text to find ('--- ') and
# what it becomes ('+++ '). Matched exactly, whitespace included; every
# occurrence is replaced.
MUTATIONS=$(cat <<'TABLE'
### test_remote_dir_quote_reaches_host_literally_in_cleanup
---     g="_iod=$(_shq "$d"); _ioshared=
+++     g="_iod='$d'; _ioshared=
### test_server_bind_quote_reaches_host_literally
--- BIND_RAW=$(_shq "$(_server_bind_pattern)")
+++ BIND_RAW='$(_server_bind_pattern)'
### test_bind_quote_reaches_host_literally_in_peer_probe
---                 BIND_RAW=$(_shq "$pattern")
+++                 BIND_RAW='$pattern'
### test_run_id_metacharacters_stay_literal_in_collect
--- local rsuf; rsuf=$(_shq "_${run}.log")
+++ local rsuf; rsuf="_${run}.log"
### test_run_id_with_a_space_does_not_delete_files_on_the_host
--- local rsuf; rsuf=$(_shq "_${run}.log")
+++ local rsuf; rsuf="_${run}.log"
### test_run_id_glob_does_not_delete_other_runs_logs
--- local rsuf; rsuf=$(_shq "_${run}.log")
+++ local rsuf; rsuf="_${run}.log"
### test_status_progress_keeps_run_id_literal
--- local rsuf; rsuf=$(_shq "_${run}.log")
+++ local rsuf; rsuf="_${run}.log"
### test_sequential_pair_target_stays_literal
---         [ -n "$target" ] && arg=" $(_shq "$target")"
+++         [ -n "$target" ] && arg=" '$target'"
### test_hostile_host_reaches_iperf_as_one_literal_argument
---             _dqin_to qt "$t"
+++             qt=$t
### test_hostile_bandwidth_reaches_iperf_as_literal_words
--- -P "\$PARALLEL" $IPERF_EXTRA_ARGS_Q \$BIND_ARG -e -y C
+++ -P "\$PARALLEL" $IPERF_EXTRA_ARGS \$BIND_ARG -e -y C
### test_bandwidth_with_spaces_still_splits_into_words
--- IPERF_EXTRA_ARGS_Q=$(_iperf_extra_args_q)
+++ IPERF_EXTRA_ARGS_Q=$(_shq "$IPERF_EXTRA_ARGS")
### test_rolling_hostile_host_stays_literal
---             _dqin_to qp "$p"
+++             qp=$p
### test_rolling_hostile_bandwidth_stays_literal
--- -P $IPERF_STREAMS $IPERF_EXTRA_ARGS_Q \$BIND_ARG -y C
+++ -P $IPERF_STREAMS $IPERF_EXTRA_ARGS \$BIND_ARG -y C
### test_rolling_hostile_host_stays_literal_on_older_bash
---                 counts[\"\$target\"]=\$((c + 1))
+++                 counts[\"\$target\"]=\$((counts[\"\$target\"] + 1))
### test_grid_host_name_stays_literal_in_hints_on_older_bash
---                 edges=$(( edges + ${GRID_TX_COUNT[$gh]:-0} ))
+++                 edges=$(( edges + GRID_TX_COUNT[$gh] ))
### test_grid_host_name_stays_literal_in_gen_on_older_bash
---                 edges=$(( edges + ${GRID_TX_COUNT[$gh2]:-0} ))
+++                 edges=$(( edges + GRID_TX_COUNT[$gh2] ))
### test_newline_in_run_id_cannot_add_a_line_to_run_script
--- # Run ID:      $(_cmt "$RUN_ID")
+++ # Run ID:      $RUN_ID
### test_no_fleet_command_runs_a_hostile_value
--- _sqin_to() { local LC_ALL=C; printf -v "$1" '%s' "${2//\'/$_SQ_ESC}"; }
+++ _sqin_to() { printf -v "$1" '%s' "$2"; }
### test_no_fleet_command_runs_a_hostile_value
---         "$IPERF_PORT" "$hq" "$(_shq "$base.pid")" "$(_shq "$base.log")"
+++         "$IPERF_PORT" "$host" "$(_shq "$base.pid")" "$(_shq "$base.log")"
### test_no_fleet_command_runs_a_hostile_value
---             st=$(_shq "iperf_run_${safe}_${run}.status")
+++             st='iperf_run_${safe}_${run}.status'
### test_no_fleet_command_runs_a_hostile_value
---     _sqin_to hs "$host_safe"; _sqin_to rid "$RUN_ID"
+++     hs=$host_safe; rid=$RUN_ID
### test_no_fleet_command_runs_a_hostile_value
---     ssh_run "$host" "rm -f $(_shq "$tarball_remote")" 2>/dev/null || true
+++     ssh_run "$host" "rm -f '$tarball_remote'" 2>/dev/null || true
### test_no_fleet_command_runs_a_hostile_value
---         q_src=$(_dqin "$src"); q_safe=$(_dqin "$src_safe"); q_rid=$(_dqin "$RUN_ID")
+++         q_src=$(_dqin "$src"); q_safe=$src_safe; q_rid=$(_dqin "$RUN_ID")
### test_no_fleet_command_runs_a_hostile_value
---         _sqin_to rd "$REMOTE_DIR"
+++         rd=$REMOTE_DIR
### test_no_fleet_command_runs_a_hostile_value
--- $(_shq "$script") $start_time$arg" >> "$hostlog" 2>&1 &
+++ '$script' $start_time$arg" >> "$hostlog" 2>&1 &
### test_ssh_destination_follows_double_dash
---     ssh $SSH_BATCH_OPTS -- "$SSH_USER@$(_ssh_host "$host")" "$@"
+++     ssh $SSH_BATCH_OPTS "$SSH_USER@$(_ssh_host "$host")" "$@"
### test_ssh_gets_bracketed_ipv6_without_brackets
---     ssh $SSH_BATCH_OPTS -- "$SSH_USER@$(_ssh_host "$host")" "$@"
+++     ssh $SSH_BATCH_OPTS -- "$SSH_USER@$host" "$@"
### test_scp_gets_bare_ipv6_in_brackets
---     scp $SSH_BATCH_OPTS -- "$src" "$SSH_USER@$sh:$dst" >/dev/null
+++     scp $SSH_BATCH_OPTS -- "$src" "$SSH_USER@$host:$dst" >/dev/null
### test_real_ssh_and_scp_reach_the_right_ipv6_host
---     scp $SSH_BATCH_OPTS -- "$src" "$SSH_USER@$sh:$dst" >/dev/null
+++     scp $SSH_BATCH_OPTS -- "$src" "$SSH_USER@$host:$dst" >/dev/null
### test_remote_path_with_shell_characters_goes_over_ssh_not_scp
---     if ! _scp_plain_path "$dst"; then
+++     if false; then
### test_collect_keeps_only_regular_run_files
---     tarout=$(tar -xzf "$tarball_local" -C "$xdir" 2>&1)
+++     tarout=$(tar -xzf "$tarball_local" -C "$RESULTS_DIR" 2>&1)
### test_collect_does_not_fetch_a_stale_tarball
--- then rm -f \"\$listfile\" '$tr_q'; exit 3; fi
+++ then rm -f \"\$listfile\"; exit 0; fi
### test_create_scripts_fails_when_it_cannot_write_a_script
---         cat > "$script" <<EOF || die "create-scripts: could not write $script"
+++         cat > "$script" <<EOF
### test_sigterm_mid_round_stops_promptly_and_leaves_no_local_ssh
---     for j in $(jobs -p); do
+++     for j in; do
### test_compromised_hosts_ip_output_stays_literal
---             _dqin_to qc "${PEER_BIND_IPS[$t]:-}"
+++             qc=${PEER_BIND_IPS[$t]:-}
### test_compromised_hosts_ip_output_stays_literal
---             _dqin_to qc "${PEER_BIND_IPS[$p]:-}"
+++             qc=${PEER_BIND_IPS[$p]:-}
### test_hostile_bind_pattern_that_matches_stays_literal
--- BIND_RAW="$(_dqin "$IPERF_BIND")"
+++ BIND_RAW="$IPERF_BIND"
### test_hostile_bind_pattern_that_matches_stays_literal
---             BIND_RAW=\"$(_dqin "$IPERF_BIND")\"
+++             BIND_RAW=\"$IPERF_BIND\"
### test_extra_args_substitution_stays_literal_in_logged_cmd
--- -P \$PARALLEL $(_dqin "$IPERF_EXTRA_ARGS") \$BIND_ARG -e -y C"
+++ -P \$PARALLEL $IPERF_EXTRA_ARGS \$BIND_ARG -e -y C"
### test_extra_args_substitution_stays_literal_in_logged_cmd
--- -P $IPERF_STREAMS $(_dqin "$IPERF_EXTRA_ARGS") \$BIND_ARG -y C\"
+++ -P $IPERF_STREAMS $IPERF_EXTRA_ARGS \$BIND_ARG -y C\"
### test_collect_over_ssh_for_a_path_with_shell_characters
---     if ! _scp_plain_path "$src"; then
+++     if false; then
### test_collect_over_ssh_for_a_path_with_shell_characters
---         local cmd; cmd="cat $(_shq "$src")"
+++         local cmd; cmd="cat '$src'"
### test_scp_from_gets_bare_ipv6_in_brackets
---     scp $SSH_BATCH_OPTS -- "$SSH_USER@$sh:$src" "$dst" >/dev/null 2>&1
+++     scp $SSH_BATCH_OPTS -- "$SSH_USER@$host:$src" "$dst" >/dev/null 2>&1
### test_create_scripts_fails_when_chmod_fails
---         chmod +x "$script" || die "create-scripts: could not make $script executable"
+++         chmod +x "$script"
### test_parallel_hosts_waits_only_for_its_own_workers
---     wait "${pids[@]}"
+++     wait
### test_trailing_newline_in_remote_dir_is_kept
--- _shq()  { local __q; _sqin_to __q "$1"; printf "'%s'" "$__q"; }
+++ _shq()  { printf "'%s'" "$(_sqin "$1")"; }
### test_quoting_holds_under_bash_4_2_rules
--- _sqin_to() { local LC_ALL=C; printf -v "$1" '%s' "${2//\'/$_SQ_ESC}"; }
+++ _sqin_to() { local LC_ALL=C; printf -v "$1" '%s' "${2//\'/\'\\\'\'}"; }
### test_backtick_in_a_gbk_locale_stays_literal
---     local LC_ALL=C __q
+++     local __q
### test_collect_keeps_only_this_hosts_cpu_status_and_daemon_files
---             "$dlog"|"iperf_run_${host_safe}_${RUN_ID}.status"|"cpu_${host_safe}_${RUN_ID}.log")
+++             iperf_daemon_*.log|iperf_run_*.status|cpu_*.log)
### test_collect_keeps_only_this_hosts_cpu_status_and_daemon_files
---             "$dlog"|"iperf_run_${host_safe}_${RUN_ID}.status"|
+++             iperf_daemon_*.log|"iperf_run_${host_safe}_${RUN_ID}.status"|
### test_relative_remote_dir_collects
---     _sqin_to tr_q "_results_${host_safe}_${RUN_ID}.tar.gz"
+++     _sqin_to tr_q "$tarball_remote"
### test_sigterm_during_collect_in_all_still_stops_daemons
---     [ "$own_trap" = 1 ] && trap - INT TERM
+++     trap - INT TERM
### test_sigterm_while_start_starts_the_daemons_stops_them
--- trap '_orchestrator_signal_cleanup' INT TERM   # before start-servers
+++ :
### test_second_sigterm_does_not_cut_the_stop_short
---     trap '_orchestrator_signal_again' INT TERM
+++     trap - INT TERM
### test_dry_run_shows_the_real_transport
---     local sh; sh=$(_scp_host "$host")
+++     local sh; sh=$host
### test_world_writable_remote_dir_with_planted_symlink_is_refused
--- if [ -n \"\$_iobad\" ]; then echo
+++ if false; then echo
### test_run_tests_refuses_a_script_in_a_writable_remote_dir
--- ; $(_remote_dir_guard "$src")$(_shq
+++ ; $(_shq
### test_start_servers_refuses_a_world_writable_remote_dir
--- $(_remote_dir_guard "$host" create)cd -- \"\$_iod\"
+++ _iod=$(_shq "$REMOTE_DIR"); mkdir -p -- \"\$_iod\"; cd -- \"\$_iod\"
### test_fresh_remote_dir_is_created_private_and_works
--- mkdir -p -m 700 -- 
+++ mkdir -p -- 
### test_remote_dir_owned_by_another_user_is_refused
--- [ \"\$_iou\" = \"\$_ioid\" ] || _iobad=
+++ true || _iobad=
### test_remote_dir_that_is_a_symlink_is_refused
--- if [ -L \"\$_iod\" ] || [ ! -d \"\$_iod\" ]; then
+++ if [ ! -d \"\$_iod\" ]; then
### test_remote_dir_that_is_a_symlink_is_refused
---     while [ "${#d}" -gt 1 ] && [ "${d%/}" != "$d" ]; do d="${d%/}"; done
+++     :
### test_shared_remote_dir_opt_out_relaxes_group_write_only
--- rm -f -- $q_dst && mv -f -- $q_tmp $q_dst"; then
+++ cat $q_tmp > $q_dst && chmod +x $q_dst"; then
### test_shared_remote_dir_opt_out_relaxes_group_write_only
--- case \"\$_iom\" in ????????w*)
+++ case \"\$_iom\" in ????????X*)
### test_shared_remote_dir_opt_out_relaxes_group_write_only
--- if [ \"\$_ioshared\" != 1 ]; then
+++ if [ \"\$_ioshared\" != 0 ]; then
### test_unsafe_remote_dir_values_are_refused_before_any_host
---     if ! why=$(_remote_dir_removal_problem "$REMOTE_DIR"); then
+++     if false; then
### test_home_directory_on_the_host_is_refused
---     s+="if [ -n \"\$_iohit\" ]; then
+++     s+="if false; then
### test_cleanup_does_not_wait_on_the_account_server
---     s+="_iohit=''; _ioh=\$(cd 2>/dev/null && pwd -P) || _ioh=''; "
+++     s+="_iohit=\$( { (cd && pwd -P); { getent passwd 2>/dev/null || cat /etc/passwd 2>/dev/null; } | awk -F: '{print \$6}'; } | while IFS= read -r _ioh; do [ -n \"\$_ioh\" ] || continue; _ior=\$(cd -- \"\$_ioh\" 2>/dev/null && pwd -P) || _ior=\$_ioh; case \"\$_ior/\" in \"\$_ioreal\"/*) printf '%s\\n' \"\$_ioh\"; break ;; esac; done); _ioh=''; "
### test_all_ends_without_waiting_on_the_account_server
---     s+="_iohit=''; _ioh=\$(cd 2>/dev/null && pwd -P) || _ioh=''; "
+++     s+="_iohit=\$( { (cd && pwd -P); { getent passwd 2>/dev/null || cat /etc/passwd 2>/dev/null; } | awk -F: '{print \$6}'; } | while IFS= read -r _ioh; do [ -n \"\$_ioh\" ] || continue; _ior=\$(cd -- \"\$_ioh\" 2>/dev/null && pwd -P) || _ior=\$_ioh; case \"\$_ior/\" in \"\$_ioreal\"/*) printf '%s\\n' \"\$_ioh\"; break ;; esac; done); _ioh=''; "
### test_dir_holding_a_file_the_tool_did_not_write_is_refused
---     s+="if [ -n \"\$_ioforeign\" ]; then
+++     s+="if false; then
### test_cleanup_failure_still_prints_the_report_then_exits_1
---     analysed=1
+++     :
### test_clean_without_yes_is_refused_off_a_terminal
---             die "clean will $what. Pass --yes to confirm (on a terminal it asks instead)."
+++             :
### test_clean_removes_the_tools_own_files_and_the_dir
---     s+="rmdir -- \"\$_iod\" 2>/dev/null ||
+++     s+="true ||
### test_distribute_leaves_a_longer_run_ids_files_alone
--- case \"\$_ios\" in ''|*[!0-9]*) continue ;; esac; 
+++ 
### test_distribute_leaves_a_longer_run_ids_files_alone
--- rm -f --$statuses$cpus );
+++ rm -f -- iperf_run_*_$(_bare "$RUN_ID").status$cpus );
### test_collect_takes_only_this_runs_logs
--- [ -f \"\$_iof\" ] && _iorunlog \"\$_iof\" && _ion=
+++ [ -f \"\$_iof\" ] && _ion=
### test_collect_drops_another_runs_log_from_a_hostile_tarball
---                 _iorunlog "$xbase" && keep=1 ;;
+++                 keep=1 ;;
### test_status_counts_only_this_runs_logs
--- [ -f \"\$_iof\" ] && _iorunlog \"\$_iof\" && logs=
+++ [ -f \"\$_iof\" ] && logs=
### test_sigterm_mid_round_stops_the_run_scripts_on_the_hosts
---         _validate_server_list && parallel_hosts _worker_stop_run || true
+++         true
### test_sigterm_mid_round_stops_the_run_scripts_on_the_hosts
---                 *INTERRUPTED*) printf
+++                 *INTERRUPTED-NOT*) printf
### test_sigterm_mid_rolling_stops_the_loops_on_the_hosts
---                 *) echo \"\$_sid\" > \"\$_sidf\" &&
+++                 *) true &&
### test_stale_sid_file_never_signals_another_session
---     s+="case \"\$_ioargs\" in *$script_mark*|*$f*) "
+++     s+="case x in *) "
### test_stop_run_stops_the_runs_own_session
--- '\$3 == s {print \$1}'
+++ '\$2 == s {print \$1}'
### test_finished_run_leaves_no_sid_file_and_clean_removes_one
--- iperf_run_*.status iperf_run_*.sid iperf_server_*.log
+++ iperf_run_*.status iperf_server_*.log
### test_finished_run_leaves_no_sid_file_and_clean_removes_one
---     *) echo "\$_sid" > "\$SID_FILE" && trap 'rm -f "\$SID_FILE"' EXIT ;;
+++     *) echo "\$_sid" > "\$SID_FILE" ;;
### test_parallel_round_opens_its_sessions_ssh_jobs_at_a_time
---         _opening_wait "$IPERF_SSH_JOBS"
+++         :
### test_rolling_opens_its_sessions_ssh_jobs_at_a_time
---         _opening_wait "$IPERF_SSH_JOBS"
+++         :
### test_round_that_opens_past_its_start_says_so
--- [ "$late" -gt 0 ] && warn
+++ [ "$late" -gt 0 ] && :
TABLE
)
export MUTATIONS

# mutant_fails N: build the mutant from record N (0-based), run its test
# against it, and succeed only if that test fails there.
mutant_fails() {
    local n="$1" m="$TEST_TMPDIR/mutant/iperf_orchestrator.sh" t
    mkdir -p "${m%/*}"
    t=$(python3 - "$ORCH" "$m" "$n" <<'PYMUT'
import os, sys
src, dst, n = sys.argv[1], sys.argv[2], int(sys.argv[3])
lines = os.environ["MUTATIONS"].split("\n")
recs = []
for i, line in enumerate(lines):
    if line.startswith("### "):
        assert lines[i + 1].startswith("--- ") and lines[i + 2].startswith("+++ "), line
        recs.append((line[4:], lines[i + 1][4:], lines[i + 2][4:]))
test, old, new = recs[n]
text = open(src).read()
if old not in text:
    sys.exit("mutation no longer applies, text not found: " + old)
open(dst, "w").write(text.replace(old, new))
print(test)
PYMUT
) || return 1
    chmod +x "$m"
    bash -n "$m" || { echo "the mutant for $t does not parse" >&2; return 1; }
    # A mutant that is merely broken would fail every test; one test that
    # the mutation does not touch must still pass against it.
    local sane=test_create_scripts_fails_when_it_cannot_write_a_script
    [ "$t" = "$sane" ] && sane=test_ssh_gets_bracketed_ipv6_without_brackets
    ORCH="$m" ADV_ONLY="$sane" bash "$DIR/test_adversarial.sh" > "$TEST_TMPDIR/sane.out" 2>&1 || {
        echo "the mutant for $t also breaks $sane, so it proves nothing:" >&2
        tail -n 20 "$TEST_TMPDIR/sane.out" >&2; return 1
    }
    if ORCH="$m" ADV_ONLY="$t" bash "$DIR/test_adversarial.sh" > "$TEST_TMPDIR/mutant.out" 2>&1; then
        echo "MUTANT SURVIVED: $t still passes with this fix reverted" >&2
        tail -n 20 "$TEST_TMPDIR/mutant.out" >&2
        return 1
    fi
    grep -q "FAIL  $t " "$TEST_TMPDIR/mutant.out" || {
        echo "$t did not run against the mutant:" >&2; cat "$TEST_TMPDIR/mutant.out" >&2; return 1
    }
}

# Every test in test_adversarial.sh has at least one mutation, and every
# mutation names a test that exists.
test_every_adversarial_test_has_a_mutation() {
    local listed recorded
    listed=$(sed -n '/^ADV_TESTS=(/,/^)/p' "$DIR/test_adversarial.sh" | grep -E '^ +test_' | tr -d ' ' | sort)
    recorded=$(printf '%s\n' "$MUTATIONS" | sed -n 's/^### //p' | sort -u)
    assert_eq "$listed" "$recorded" "tests vs mutations" || return 1
}
run_test test_every_adversarial_test_has_a_mutation

n=0
while IFS= read -r t; do
    skip=0
    case "$t" in
        test_real_ssh_and_scp_reach_the_right_ipv6_host)
            # That test skips (passes) without the OpenSSH client, so its
            # mutant would survive for the wrong reason.
            { command -v ssh && command -v scp; } >/dev/null || skip=1 ;;
        test_sigterm_mid_round_stops_promptly_and_leaves_no_local_ssh)
            # Likewise without procps (pgrep/pkill).
            { command -v pgrep && command -v pkill; } >/dev/null || skip=1 ;;
        test_sigterm_mid_round_stops_the_run_scripts_on_the_hosts|\
        test_sigterm_mid_rolling_stops_the_loops_on_the_hosts|\
        test_stale_sid_file_never_signals_another_session|\
        test_stop_run_stops_the_runs_own_session)
            # Likewise without procps or setsid (IO-007), or timeout.
            { command -v pgrep && command -v pkill && command -v setsid && command -v timeout; } >/dev/null || skip=1 ;;
        test_second_sigterm_does_not_cut_the_stop_short)
            # Likewise without procps or setsid.
            { command -v pgrep && command -v pkill && command -v setsid; } >/dev/null || skip=1 ;;
        test_cleanup_failure_still_prints_the_report_then_exits_1)
            # Likewise without numpy and matplotlib (the Python 3.6 job).
            python3 -c 'import numpy, matplotlib' 2>/dev/null || skip=1 ;;
        test_backtick_in_a_gbk_locale_stays_literal)
            # Likewise without a GBK locale to build.
            { command -v localedef && [ -e /usr/share/i18n/charmaps/GBK.gz ] \
                && [ -e /usr/share/i18n/locales/zh_CN ]; } >/dev/null || skip=1 ;;
    esac
    if [ "$skip" = 0 ]; then
        eval "mutation_${n}_${t#test_}() { mutant_fails $n; }"
        run_test "mutation_${n}_${t#test_}"
    fi
    n=$((n + 1))
done < <(printf '%s\n' "$MUTATIONS" | sed -n 's/^### //p')

report_tests
