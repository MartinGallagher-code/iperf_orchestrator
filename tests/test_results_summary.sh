#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Tests for the `results-summary` subcommand: percentile/min/max/mean
# stats and "slowest 5" listing read from results/iperf_results.csv.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

# Build a synthetic results CSV with controllable mbps values.
write_results_csv() {
    local csv="$RESULTS_BASE/$IPERF_RUN_ID/iperf_results.csv"
    mkdir -p "$RESULTS_BASE/$IPERF_RUN_ID"
    {
        echo "source,target,mbps,error,filename"
        # 10 measured rows: 100, 200, ... 1000 Mbps
        local v
        for v in 100 200 300 400 500 600 700 800 900 1000; do
            printf 's%s,t%s,%s,,iperf_test_s%s_to_t%s.log\n' \
                "$v" "$v" "$v" "$v" "$v"
        done
        # One blank-mbps row should be ignored
        printf 'sX,tX,,READ_ERROR,iperf_test_sX_to_tX_${IPERF_RUN_ID}.log\n'
    } > "$csv"
}

test_results_summary_reports_basic_stats() {
    write_results_csv
    run_orch results-summary
    assert_status 0 "$RUN_RC" "results-summary should exit 0" || return 1
    assert_contains "$RUN_OUT" "min:" "should print min" || return 1
    assert_contains "$RUN_OUT" "P50:" "should print P50" || return 1
    assert_contains "$RUN_OUT" "P95:" "should print P95" || return 1
    assert_contains "$RUN_OUT" "max:" "should print max" || return 1
    assert_contains "$RUN_OUT" "Slowest 5" "should list slowest 5" || return 1
    # min should be 100 Mbps from our synthetic data.
    assert_contains "$RUN_OUT" "100.00" "should report 100 Mbps as min" || return 1
    assert_contains "$RUN_OUT" "1000.00" "should report 1000 Mbps as max" || return 1
}

test_results_summary_dies_without_csv() {
    # Run dir exists but no CSV inside.
    mkdir -p "$RESULTS_BASE/$IPERF_RUN_ID"
    ln -sfn "$IPERF_RUN_ID" "$RESULTS_BASE/latest"
    run_orch results-summary
    assert_status 1 "$RUN_RC" "should die when CSV missing" || return 1
    assert_contains "$RUN_OUT" "No CSV" "should explain missing CSV" || return 1
}

test_results_summary_counts_paths_not_rows() {
    # IO-051: two flows at once on each path (--host-flows 2: same
    # test_start, 10 s each) are one direction whose value is their sum,
    # as in the pivot; a path whose two rows have no number counts once.
    local csv="$RESULTS_BASE/$IPERF_RUN_ID/iperf_results.csv"
    mkdir -p "$RESULTS_BASE/$IPERF_RUN_ID"
    cat > "$csv" <<'EOF'
source,target,status,duration_s,mbps,test_start,error
a,b,OK,10,100,1000,
a,b,OK,10,100,1000,
b,a,OK,10,150,1000,
b,a,OK,10,150,1000,
a,c,NO_SUMMARY,10,,1000,no summary
a,c,NO_SUMMARY,10,,1000,no summary
EOF
    run_orch results-summary
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "across 2 measured directions (1 errored/missing)" || return 1
    assert_contains "$RUN_OUT" "min:        200.00 Mbps" "min is a -> b's two flows added" || return 1
    assert_contains "$RUN_OUT" "max:        300.00 Mbps" || return 1
    assert_contains "$RUN_OUT" "1 direction(s) produced no measurement" || return 1
    # Slowest 5 lists each path once.
    local slowest
    slowest=$(printf '%s\n' "$RUN_OUT" | sed -n '/^Slowest 5/,/^$/p' | grep -cE '^ +[0-9.]+ +[^ ]+ -> ')
    assert_eq 2 "$slowest" "Slowest 5 should list two paths" || return 1
}

test_results_summary_averages_probes_at_different_times() {
    # IO-051: a rolling run probes a -> b three times, an hour apart: one
    # direction, valued at the probes' mean.
    local csv="$RESULTS_BASE/$IPERF_RUN_ID/iperf_results.csv"
    mkdir -p "$RESULTS_BASE/$IPERF_RUN_ID"
    cat > "$csv" <<'EOF'
source,target,status,duration_s,mbps,test_start,error
a,b,OK,10,100,1000,
a,b,OK,10,200,4600,
a,b,OK,10,600,8200,
EOF
    run_orch results-summary
    assert_status 0 "$RUN_RC" || return 1
    assert_contains "$RUN_OUT" "across 1 measured directions (0 errored/missing)" || return 1
    assert_contains "$RUN_OUT" "P50:        300.00 Mbps" "the three probes' mean" || return 1
}

test_results_summary_still_counts_rows_that_name_no_host() {
    # A row with no source or target (a log with no header) is no path,
    # but it is still a test that produced no measurement.
    local csv="$RESULTS_BASE/$IPERF_RUN_ID/iperf_results.csv"
    mkdir -p "$RESULTS_BASE/$IPERF_RUN_ID"
    cat > "$csv" <<'EOF'
source,target,status,duration_s,mbps,test_start,error
a,b,OK,10,100,1000,
b,a,OK,10,100,1000,
,,NO_HEADER,,,,no header
EOF
    run_orch results-summary
    assert_contains "$RUN_OUT" "across 2 measured directions (1 errored/missing)" || return 1
    # The hint is wrapped; read it as one line.
    assert_contains "$(printf '%s' "$RUN_OUT" | tr -s ' \n' '  ')" "names no host" || return 1
}

test_results_summary_shares_make_pivots_cell_rule() {
    # make-pivot, make-heatmap and results-summary each carry the rule that
    # turns a path's rows into one value. Their code (comments aside) must
    # stay the same, or the summary's numbers drift from the pivot's cells.
    local fn n
    for fn in _ts _row_start _cell_value; do
        n=$(awk -v f="$fn" '
                $0 ~ "^def " f "\\(" { p = 1; body = "" }
                p && /^$/ { p = 0; print body | "md5sum"; close("md5sum") }
                p && !/^[[:space:]]*#/ { body = body $0 "\n" }
            ' "$ORCH" | sort -u | wc -l)
        assert_eq 1 "$n" "every copy of $fn should be the same code" || return 1
        n=$(grep -c "^def $fn(" "$ORCH")
        [ "$n" -ge 3 ] || { echo "expected 3 copies of $fn, found $n" >&2; return 1; }
    done
}

run_test test_results_summary_reports_basic_stats
run_test test_results_summary_counts_paths_not_rows
run_test test_results_summary_averages_probes_at_different_times
run_test test_results_summary_still_counts_rows_that_name_no_host
run_test test_results_summary_shares_make_pivots_cell_rule
run_test test_results_summary_dies_without_csv

report_tests
