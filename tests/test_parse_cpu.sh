#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Tests for the embedded CPU log parser invoked by `parse-cpu`. Covers
# both mpstat output (with -P ALL, ISO time format) and the proc_stat
# fallback used when mpstat is missing on the remote host.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

prep_results_dir() {
    mkdir -p "$RESULTS_BASE/$IPERF_RUN_ID"
    echo "$RESULTS_BASE/$IPERF_RUN_ID"
}

cpu_cell() {
    local csv="$1" host="$2" col="$3"
    python3 - "$csv" "$host" "$col" <<'PY'
import csv, sys
csv_path, host, col = sys.argv[1:]
with open(csv_path) as f:
    for row in csv.DictReader(f):
        if row["host"] == host:
            print(row.get(col, ""))
            break
PY
}

# Write an mpstat-style log (4 cores, two samples). ISO time format
# matches what the run script invokes via LC_ALL=C S_TIME_FORMAT=ISO.
# A `# host=...` header line is prepended so the parser uses the
# unsanitized hostname rather than parsing it out of the filename.
write_mpstat_log() {
    local path="$1"
    local host="${2:-host-a}"
    printf '# host=%s\n' "$host" > "$path"
    cat >> "$path" <<'EOF'
Linux 5.15.0-100-generic (host-a)   01/01/2026  _x86_64_    (4 CPU)

12:00:00     CPU    %usr   %nice    %sys %iowait    %irq   %soft  %steal  %guest  %gnice   %idle
12:00:01     all   10.00    0.00    5.00    0.00    0.00    2.00    0.00    0.00    0.00   83.00
12:00:01       0    8.00    0.00    4.00    0.00    0.00    1.00    0.00    0.00    0.00   87.00
12:00:01       1   12.00    0.00    6.00    0.00    0.00    3.00    0.00    0.00    0.00   79.00
12:00:01       2   11.00    0.00    5.00    0.00    0.00    2.00    0.00    0.00    0.00   82.00
12:00:01       3    9.00    0.00    5.00    0.00    0.00    2.00    0.00    0.00    0.00   84.00

12:00:01     CPU    %usr   %nice    %sys %iowait    %irq   %soft  %steal  %guest  %gnice   %idle
12:00:02     all   25.00    0.00   15.00    0.00    0.00    5.00    0.00    0.00    0.00   55.00
12:00:02       0   20.00    0.00   12.00    0.00    0.00    3.00    0.00    0.00    0.00   65.00
12:00:02       1   30.00    0.00   18.00    0.00    0.00   25.00    0.00    0.00    0.00   27.00
12:00:02       2   23.00    0.00   13.00    0.00    0.00    1.00    0.00    0.00    0.00   63.00
12:00:02       3   25.00    0.00   15.00    0.00    0.00    2.00    0.00    0.00    0.00   58.00

Average:     CPU    %usr   %nice    %sys %iowait    %irq   %soft  %steal  %guest  %gnice   %idle
Average:     all   17.50    0.00   10.00    0.00    0.00    3.50    0.00    0.00    0.00   69.00
EOF
}

write_proc_stat_log() {
    local path="$1"
    local host="${2:-host-b}"
    printf '# host=%s\n' "$host" > "$path"
    cat >> "$path" <<EOF
# fallback=proc_stat host=$host samples=14
2026-01-01 12:00:00
cpu  100 0 50 800 0 0 5 0 0 0
2026-01-01 12:00:01
cpu  120 0 70 850 0 0 10 0 0 0
2026-01-01 12:00:02
cpu  150 0 90 900 0 0 20 0 0 0
EOF
}

test_parse_cpu_no_logs_is_warning_not_failure() {
    prep_results_dir >/dev/null
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" "missing logs should be warning, not error" || return 1
    assert_contains "$RUN_OUT" "No cpu_*.log" || return 1
}

test_parse_cpu_mpstat_summary_values() {
    local rd; rd=$(prep_results_dir)
    write_mpstat_log "$rd/cpu_host-a_${IPERF_RUN_ID}.log"
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/cpu_summary.csv"
    assert_file_exists "$csv" || return 1
    local v
    v=$(cpu_cell "$csv" host-a source);            assert_eq "mpstat" "$v" "source should be mpstat" || return 1
    v=$(cpu_cell "$csv" host-a n_cpus);            assert_eq "4" "$v" "n_cpus should be 4" || return 1
    # peak_total = 100 - min(all %idle) = 100 - 55 = 45.0
    v=$(cpu_cell "$csv" host-a peak_total_pct);    assert_eq "45.0" "$v" "peak_total wrong" || return 1
    # mean_total = ((100-83)+(100-55))/2 = (17+45)/2 = 31.0
    v=$(cpu_cell "$csv" host-a mean_total_pct);    assert_eq "31.0" "$v" "mean_total wrong" || return 1
    # peak_softirq = max %soft over per-core samples = 25.0 (cpu 1, sample 2)
    v=$(cpu_cell "$csv" host-a peak_softirq_pct);  assert_eq "25.0" "$v" "peak_softirq wrong" || return 1
    v=$(cpu_cell "$csv" host-a peak_softirq_cpu);  assert_eq "1" "$v" "peak_softirq_cpu wrong" || return 1
    # peak_sys / peak_user are tracked from the 'all' row.
    v=$(cpu_cell "$csv" host-a peak_sys_pct);      assert_eq "15.0" "$v" "peak_sys wrong" || return 1
    v=$(cpu_cell "$csv" host-a peak_user_pct);     assert_eq "25.0" "$v" "peak_user wrong" || return 1
    # peak_idle_floor_pct = lowest %idle on any core = 27.0 (cpu 1, sample 2)
    v=$(cpu_cell "$csv" host-a peak_idle_floor_pct); assert_eq "27.0" "$v" "peak_idle_floor wrong" || return 1
}

test_parse_cpu_proc_stat_fallback() {
    local rd; rd=$(prep_results_dir)
    write_proc_stat_log "$rd/cpu_host-b_${IPERF_RUN_ID}.log"
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/cpu_summary.csv"
    local v
    v=$(cpu_cell "$csv" host-b source);          assert_eq "proc_stat" "$v" "source should be proc_stat fallback" || return 1
    # Per-core fields should be blank in fallback mode.
    v=$(cpu_cell "$csv" host-b peak_softirq_pct); assert_eq "" "$v" "fallback shouldn't have softirq" || return 1
    v=$(cpu_cell "$csv" host-b peak_idle_floor_pct); assert_eq "" "$v" "fallback shouldn't have per-core idle" || return 1
    # peak_total should be present and >0.
    v=$(cpu_cell "$csv" host-b peak_total_pct)
    case "$v" in
        ''|0|0.0) echo "expected peak_total > 0, got <$v>" >&2; return 1 ;;
    esac
}

# A sequential-pair host samples its CPU once per round and keeps every
# round in one log (IO-054): two mpstat runs one after the other, each
# with its own banner and Average block. The second run's peak counts.
test_parse_cpu_reads_every_mpstat_run_in_a_log() {
    local rd; rd=$(prep_results_dir)
    local log="$rd/cpu_host-a_${IPERF_RUN_ID}.log"
    write_mpstat_log "$log"
    cat >> "$log" <<'EOF2'
# host=host-a
Linux 5.15.0-100-generic (host-a)   01/01/2026  _x86_64_    (4 CPU)

12:01:00     CPU    %usr   %nice    %sys %iowait    %irq   %soft  %steal  %guest  %gnice   %idle
12:01:01     all   20.00    0.00   10.00    0.00    0.00   20.00    0.00    0.00    0.00   50.00
12:01:01       0   10.00    0.00    5.00    0.00    0.00    5.00    0.00    0.00    0.00   80.00
12:01:01       1   10.00    0.00    5.00    0.00    0.00    5.00    0.00    0.00    0.00   80.00
12:01:01       2   50.00    0.00   25.00    0.00    0.00   60.00    0.00    0.00    0.00    5.00
12:01:01       3   10.00    0.00    5.00    0.00    0.00   10.00    0.00    0.00    0.00   75.00

Average:     CPU    %usr   %nice    %sys %iowait    %irq   %soft  %steal  %guest  %gnice   %idle
Average:     all   20.00    0.00   10.00    0.00    0.00   20.00    0.00    0.00    0.00   50.00
EOF2
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/cpu_summary.csv" v
    v=$(cpu_cell "$csv" host-a peak_softirq_pct);  assert_eq "60.0" "$v" "the second run's %soft peak" || return 1
    v=$(cpu_cell "$csv" host-a peak_softirq_cpu);  assert_eq "2" "$v" "the second run's peak core" || return 1
    # peak_total = 100 - 50 (second run); mean over all three samples:
    # (17 + 45 + 50) / 3 = 37.33.
    v=$(cpu_cell "$csv" host-a peak_total_pct);    assert_eq "50.0" "$v" "peak_total over both runs" || return 1
    v=$(cpu_cell "$csv" host-a mean_total_pct);    assert_eq "37.33" "$v" "mean_total over both runs" || return 1
    v=$(cpu_cell "$csv" host-a peak_idle_floor_pct); assert_eq "5.0" "$v" "idle floor over both runs" || return 1
}

# The /proc/stat fallback in the same case: deltas are taken within each
# sampling run, never across the gap between two rounds, which here would
# read as 100% busy (IO-054).
test_parse_cpu_proc_stat_fallback_skips_the_gap_between_runs() {
    local rd; rd=$(prep_results_dir)
    cat > "$rd/cpu_host-b_${IPERF_RUN_ID}.log" <<'EOF2'
# host=host-b
# fallback=proc_stat host=host-b samples=2
2026-01-01 12:00:00
cpu  100 0 0 100 0 0 0 0 0 0
2026-01-01 12:00:01
cpu  110 0 0 190 0 0 0 0 0 0
# host=host-b
# fallback=proc_stat host=host-b samples=2
2026-01-01 12:01:00
cpu  900 0 0 190 0 0 0 0 0 0
2026-01-01 12:01:01
cpu  920 0 0 270 0 0 0 0 0 0
EOF2
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/cpu_summary.csv" v
    # Run 1: 10 busy of 100 = 10%; run 2: 20 of 100 = 20%. The gap
    # (800 busy, 0 idle) would be 100%.
    v=$(cpu_cell "$csv" host-b peak_total_pct);  assert_eq "20.0" "$v" "peak_total without the gap" || return 1
    v=$(cpu_cell "$csv" host-b mean_total_pct);  assert_eq "15.0" "$v" "mean_total without the gap" || return 1
}

test_parse_cpu_handles_both_kinds_in_one_run() {
    local rd; rd=$(prep_results_dir)
    write_mpstat_log    "$rd/cpu_host-a_${IPERF_RUN_ID}.log"
    write_proc_stat_log "$rd/cpu_host-b_${IPERF_RUN_ID}.log"
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/cpu_summary.csv"
    # Both hosts present, with the right source classification each.
    local va vb
    va=$(cpu_cell "$csv" host-a source)
    vb=$(cpu_cell "$csv" host-b source)
    assert_eq "mpstat" "$va" "host-a should be mpstat" || return 1
    assert_eq "proc_stat" "$vb" "host-b should be proc_stat" || return 1
}

test_parse_cpu_garbage_input_marks_parse_error() {
    local rd; rd=$(prep_results_dir)
    echo "this is neither mpstat nor proc_stat output" > "$rd/cpu_host-c_${IPERF_RUN_ID}.log"
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    local v
    v=$(python3 -c "
import csv
for r in csv.DictReader(open('$rd/cpu_summary.csv')):
    if 'host-c' in r['host']:
        print(r['source']); break
")
    assert_eq "PARSE_ERROR" "$v" "unparseable log should yield PARSE_ERROR row" || return 1
}

test_parse_cpu_writes_summary_csv() {
    local rd; rd=$(prep_results_dir)
    write_mpstat_log "$rd/cpu_host-a_${IPERF_RUN_ID}.log"
    run_orch parse-cpu >/dev/null 2>&1
    [ -f "$rd/cpu_summary.csv" ] || {
        echo "cpu_summary.csv missing in run dir" >&2
        return 1
    }
}

test_parse_cpu_prints_ranked_table() {
    local rd; rd=$(prep_results_dir)
    write_mpstat_log "$rd/cpu_host-a_${IPERF_RUN_ID}.log"
    run_orch parse-cpu
    assert_contains "$RUN_OUT" "host" "ranked table header" || return 1
    assert_contains "$RUN_OUT" "peak%" "ranked table column" || return 1
    assert_contains "$RUN_OUT" "host-a" "host-a should appear in ranking" || return 1
}

run_test test_parse_cpu_no_logs_is_warning_not_failure
run_test test_parse_cpu_mpstat_summary_values
run_test test_parse_cpu_proc_stat_fallback
run_test test_parse_cpu_reads_every_mpstat_run_in_a_log
run_test test_parse_cpu_proc_stat_fallback_skips_the_gap_between_runs
run_test test_parse_cpu_handles_both_kinds_in_one_run
run_test test_parse_cpu_garbage_input_marks_parse_error
run_test test_parse_cpu_writes_summary_csv
test_parse_cpu_prefers_host_header_over_filename() {
    # Phase 3: the remote script writes a "# host=<original>" line at the
    # top of cpu_*.log so the parser can recover an unsanitized hostname
    # (e.g. for bracketed IPv6 like [fe80::1]) even though the on-disk
    # filename was rewritten to cpu__fe80__1__${IPERF_RUN_ID}.log.
    local rd; rd=$(prep_results_dir)
    local sanitized_path="$rd/cpu__fe80__1__${IPERF_RUN_ID}.log"
    local body="$TEST_TMPDIR/mpstat-body.log"
    write_mpstat_log "$body"
    {
        echo "# host=[fe80::1]"
        cat "$body"
    } > "$sanitized_path"
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/cpu_summary.csv"
    # Recovered host should be the unsanitized original.
    if ! grep -F -- '[fe80::1]' "$csv" >/dev/null; then
        echo "expected '[fe80::1]' as host in $csv:" >&2
        cat "$csv" >&2
        return 1
    fi
}

test_parse_cpu_falls_back_to_filename_without_header() {
    # Older logs without "# host=" still parse via filename derivation.
    # Filename: cpu_<host>_<run-id>.log; the parser strips the
    # _<run-id> suffix to recover the host.
    local rd; rd=$(prep_results_dir)
    local path="$rd/cpu_legacy-host_${IPERF_RUN_ID}.log"
    # Bypass the helper's "# host=" injection: write raw mpstat output.
    cat > "$path" <<'EOF'
Linux 5.15.0-100-generic (legacy-host)   01/01/2026  _x86_64_    (4 CPU)

12:00:00     CPU    %usr   %nice    %sys %iowait    %irq   %soft  %steal  %guest  %gnice   %idle
12:00:01     all   10.00    0.00    5.00    0.00    0.00    2.00    0.00    0.00    0.00   83.00
12:00:01       0    8.00    0.00    4.00    0.00    0.00    1.00    0.00    0.00    0.00   87.00

12:00:01     CPU    %usr   %nice    %sys %iowait    %irq   %soft  %steal  %guest  %gnice   %idle
12:00:02     all   25.00    0.00   15.00    0.00    0.00    5.00    0.00    0.00    0.00   55.00
12:00:02       0   20.00    0.00   12.00    0.00    0.00    3.00    0.00    0.00    0.00   65.00
EOF
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    # The host is the file name without cpu_, the _<run-id> and .log,
    # exactly (IO-064: 2.13.2 kept the run id, "legacy-host_<run-id>").
    local v
    v=$(cpu_cell "$rd/cpu_summary.csv" legacy-host source)
    assert_eq "mpstat" "$v" "filename-derived host should be legacy-host exactly" || return 1
}

# IO-064: a CPU log emptied (by a full disk, say) has no "# host=" line. Its
# PARSE_ERROR row is credited to the host in its file name, without the run
# id, so the server list keeps it; 2.13.2 named it h1_<run-id> and the list
# dropped it.
test_parse_cpu_keeps_an_empty_logs_row_under_its_host() {
    local rd; rd=$(prep_results_dir)
    : > "$rd/cpu_h1_${IPERF_RUN_ID}.log"
    write_mpstat_log "$rd/cpu_h2_${IPERF_RUN_ID}.log" h2
    write_server_list h1 h2 >/dev/null
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    assert_eq "PARSE_ERROR" "$(cpu_cell "$rd/cpu_summary.csv" h1 source)" "h1's row is kept, as h1" || return 1
    assert_not_contains "$RUN_OUT" "Filtered" "nothing is filtered" || return 1
    assert_not_contains "$RUN_OUT" "Left out" "nothing is left out" || return 1
}

# IO-059: csv's default line ending is CRLF, which left a '\r' on every
# row's last field (filename).
test_parse_cpu_writes_lf_line_endings() {
    local rd; rd=$(prep_results_dir)
    write_mpstat_log "$rd/cpu_host-a_${IPERF_RUN_ID}.log"
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    local n_cr
    n_cr=$(grep -c $'\r' "$rd/cpu_summary.csv")
    assert_eq "0" "$n_cr" "cpu_summary.csv should have no carriage returns" || return 1
}

# IO-048: the host list's message names the hosts it left out and the list,
# as parse-csv's does, not "Filtered N host(s) not in current servers.txt".
test_parse_cpu_names_the_hosts_the_list_left_out() {
    local rd; rd=$(prep_results_dir)
    write_mpstat_log "$rd/cpu_host-a_${IPERF_RUN_ID}.log" host-a
    write_proc_stat_log "$rd/cpu_host-b_${IPERF_RUN_ID}.log" host-b
    write_server_list host-a >/dev/null
    run_orch parse-cpu
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "Left out 1 host(s) not in the server list ($IPERF_SERVERS): host-b" || return 1
    assert_eq "" "$(cpu_cell "$rd/cpu_summary.csv" host-b source)" "host-b is left out" || return 1
}

run_test test_parse_cpu_writes_lf_line_endings
run_test test_parse_cpu_names_the_hosts_the_list_left_out
run_test test_parse_cpu_prints_ranked_table
run_test test_parse_cpu_prefers_host_header_over_filename
run_test test_parse_cpu_falls_back_to_filename_without_header
run_test test_parse_cpu_keeps_an_empty_logs_row_under_its_host

report_tests
