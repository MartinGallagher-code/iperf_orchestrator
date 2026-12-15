#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Tests for the embedded Python parser invoked by `parse-csv`. We
# create iperf_test_*.log fixtures in $RESULTS_DIR and invoke the
# subcommand, then assert on the output CSV's structure and values.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

prep_results_dir() {
    mkdir -p "$RESULTS_BASE/$IPERF_RUN_ID"
    echo "$RESULTS_BASE/$IPERF_RUN_ID"
}

# Helper: emit a "good" fixture log with two CSV summary lines (one per
# direction) for pair_a -> pair_b at the given Mbps each.
write_ok_log() {
    local path="$1" pair_a="$2" pair_b="$3" a_to_b_bps="$4" b_to_a_bps="$5"
    local listening_port="${6:-5001}"
    cat > "$path" <<EOF
# pair_a=$pair_a pair_b=$pair_b duration=10 port=$listening_port parallel=1 test_start=1700000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,$listening_port,3,0.0-10.0,${a_to_b_bps}0,${a_to_b_bps}
20260101120000.000,10.0.0.2,$listening_port,10.0.0.1,54321,3,0.0-10.0,${b_to_a_bps}0,${b_to_a_bps}
EOF
}

# Read CSV output via Python so we can index rows by (source, target).
# Outputs key=value lines for the requested (src,dst). Empty stdout if
# the row is missing.
csv_cell() {
    local csv="$1" src="$2" dst="$3" col="$4"
    python3 - "$csv" "$src" "$dst" "$col" <<'PY'
import csv, sys
csv_path, src, dst, col = sys.argv[1:]
with open(csv_path) as f:
    for row in csv.DictReader(f):
        if row["source"] == src and row["target"] == dst:
            print(row.get(col, ""))
            break
PY
}

csv_row_count() {
    python3 -c "
import csv, sys
with open('$1') as f:
    print(sum(1 for _ in csv.DictReader(f)))
"
}

test_parse_csv_no_logs_produces_error() {
    prep_results_dir >/dev/null
    run_orch parse-csv
    # The wrapper now propagates the Python exit code, so we get a
    # non-zero status, the diagnostic on stderr, no CSV produced, and
    # no false CSV_BUILT=yes flag in state.
    assert_ne 0 "$RUN_RC" "should fail when no logs present" || return 1
    assert_contains "$RUN_OUT" "No log files found" || return 1
    [ ! -f "$RESULTS_BASE/$IPERF_RUN_ID/iperf_results.csv" ] || {
        echo "iperf_results.csv should not exist when there were no input logs" >&2
        return 1
    }
    if [ -f "$IPERF_DIR/state" ] && grep -q '^CSV_BUILT=yes$' "$IPERF_DIR/state"; then
        echo "CSV_BUILT should NOT be flagged when parse failed" >&2
        return 1
    fi
}

test_parse_csv_extracts_both_directions() {
    local rd; rd=$(prep_results_dir)
    # 1000 Mbps a->b, 880 Mbps b->a
    write_ok_log "$rd/iperf_test_host-a_to_host-b_${IPERF_RUN_ID}.log" host-a host-b 1000000000 880000000
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv should succeed" || return 1
    local csv="$rd/iperf_results.csv"
    assert_file_exists "$csv" || return 1
    # 1 file -> 2 rows (one per direction).
    local n; n=$(csv_row_count "$csv")
    assert_eq "2" "$n" "one log -> two rows" || return 1

    # a -> b should be 1000 Mbps with status OK
    local mbps status
    mbps=$(csv_cell "$csv" host-a host-b mbps)
    status=$(csv_cell "$csv" host-a host-b status)
    assert_eq "1000.0" "$mbps" "a->b mbps mismatch" || return 1
    assert_eq "OK" "$status" "a->b status should be OK" || return 1

    # b -> a should be 880 Mbps
    mbps=$(csv_cell "$csv" host-b host-a mbps)
    status=$(csv_cell "$csv" host-b host-a status)
    assert_eq "880.0" "$mbps" "b->a mbps mismatch" || return 1
    assert_eq "OK" "$status" "b->a status should be OK" || return 1
}

test_parse_csv_handles_multiple_logs() {
    local rd; rd=$(prep_results_dir)
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    write_ok_log "$rd/iperf_test_a_to_c_${IPERF_RUN_ID}.log" a c 800000000  700000000
    write_ok_log "$rd/iperf_test_b_to_c_${IPERF_RUN_ID}.log" b c 600000000  500000000
    run_orch parse-csv
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/iperf_results.csv"
    local n; n=$(csv_row_count "$csv")
    assert_eq "6" "$n" "3 logs -> 6 rows" || return 1
    # Spot check
    local v
    v=$(csv_cell "$csv" a b mbps); assert_eq "1000.0" "$v" "a->b mbps" || return 1
    v=$(csv_cell "$csv" b c mbps); assert_eq "600.0"  "$v" "b->c mbps" || return 1
    v=$(csv_cell "$csv" c b mbps); assert_eq "500.0"  "$v" "c->b mbps" || return 1
}

test_parse_csv_missing_header_marks_no_header() {
    local rd; rd=$(prep_results_dir)
    # No leading "# pair_a=..." header line.
    cat > "$rd/iperf_test_x_to_y_${IPERF_RUN_ID}.log" <<'EOF'
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1000,1000
EOF
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "should still produce CSV" || return 1
    local csv="$rd/iperf_results.csv"
    grep -q "NO_HEADER" "$csv" || {
        echo "expected NO_HEADER status row" >&2
        cat "$csv" >&2
        return 1
    }
}

test_parse_csv_missing_summary_marks_no_summary() {
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_x_to_y_${IPERF_RUN_ID}.log" <<'EOF'
# pair_a=x pair_b=y duration=10 port=5001 parallel=1 test_start=1700000000
EOF
    run_orch parse-csv
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/iperf_results.csv"
    # Two NO_SUMMARY rows (one per direction).
    local n
    n=$(grep -c "NO_SUMMARY" "$csv")
    assert_eq "2" "$n" "should emit one NO_SUMMARY per direction" || return 1
}

test_parse_csv_propagates_iperf_error_text() {
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_x_to_y_${IPERF_RUN_ID}.log" <<'EOF'
# pair_a=x pair_b=y duration=10 port=5001 parallel=1 test_start=1700000000
connect failed: Connection refused
EOF
    run_orch parse-csv >/dev/null 2>&1
    local csv="$rd/iperf_results.csv"
    grep -q "Connection refused" "$csv" || {
        echo "iperf error text should appear in CSV" >&2
        cat "$csv" >&2
        return 1
    }
}

# IO-049: a failed test's row keeps what its header says: the duration,
# streams, bind and test_start, so it can be placed in time.
test_parse_csv_no_summary_row_keeps_the_header_fields() {
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_x_to_y_${IPERF_RUN_ID}.log" <<'EOF'
# pair_a=x pair_b=y conn_ip=y duration=10 port=5001 parallel=2 full_duplex=0 bind_iface=bond0 bind_ip=10.10.5.41 test_start=1700000000
connect failed: Connection refused
EOF
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv: $RUN_OUT" || return 1
    local csv="$rd/iperf_results.csv"
    assert_eq "NO_SUMMARY" "$(csv_cell "$csv" x y status)" "status" || return 1
    assert_eq "10" "$(csv_cell "$csv" x y duration_s)" "duration_s from the header" || return 1
    assert_eq "2" "$(csv_cell "$csv" x y parallel_streams)" "parallel_streams from the header" || return 1
    assert_eq "bond0" "$(csv_cell "$csv" x y bind_iface)" "bind_iface from the header" || return 1
    assert_eq "10.10.5.41" "$(csv_cell "$csv" x y bind_ip)" "bind_ip from the header" || return 1
    assert_eq "1700000000" "$(csv_cell "$csv" x y test_start)" "test_start from the header" || return 1
}

# IO-065: a test the per-test cap killed has no summary because it was
# killed, and the error column says so. This log is as 2.13.2 wrote it:
# only "# exit_status: 124" under a "# cmd: timeout Ns ..." line.
test_parse_csv_says_a_test_was_killed_by_the_test_timeout() {
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_x_to_y_${IPERF_RUN_ID}.log" <<'EOF'
# pair_a=x pair_b=y conn_ip=y duration=2 port=5001 parallel=1 full_duplex=0 bind_iface= bind_ip= test_start=1700000000
# cmd: timeout 4s iperf -c y -p 5001 -t 2 -P 1   -e -y C
# exit_status: 124
EOF
    # And as the run scripts write it now, with the reason on a line of its own.
    cat > "$rd/iperf_test_y_to_x_${IPERF_RUN_ID}.log" <<'EOF'
# pair_a=y pair_b=x conn_ip=x duration=2 port=5001 parallel=1 full_duplex=0 bind_iface= bind_ip= test_start=1700000000
# cmd: timeout 4s iperf -c x -p 5001 -t 2 -P 1   -e -y C
# exit_status: 124
# killed by test timeout after 4s
EOF
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv: $RUN_OUT" || return 1
    local csv="$rd/iperf_results.csv"
    assert_eq "NO_SUMMARY" "$(csv_cell "$csv" x y status)" "the status is unchanged" || return 1
    assert_eq "killed by test timeout after 4s" "$(csv_cell "$csv" x y error)" "a 2.13.2 log" || return 1
    assert_eq "killed by test timeout after 4s" "$(csv_cell "$csv" y x error)" "a log written now" || return 1
}

# IO-049: a DIRECTION_MISSING row carries test_start too.
test_parse_csv_direction_missing_row_keeps_test_start() {
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" <<'EOF'
# pair_a=a pair_b=b duration=10 port=5001 parallel=1 test_start=1700000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000
EOF
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv: $RUN_OUT" || return 1
    local csv="$rd/iperf_results.csv"
    assert_eq "DIRECTION_MISSING" "$(csv_cell "$csv" b a status)" "the reverse direction is missing" || return 1
    assert_eq "1700000000" "$(csv_cell "$csv" b a test_start)" "test_start from the header" || return 1
}

test_parse_csv_non_default_port_still_detects_directions() {
    local rd; rd=$(prep_results_dir)
    # Listening on 7777 instead of 5001.
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 100000000 200000000 7777
    run_orch parse-csv
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/iperf_results.csv"
    local v
    v=$(csv_cell "$csv" a b mbps); assert_eq "100.0" "$v" || return 1
    v=$(csv_cell "$csv" b a mbps); assert_eq "200.0" "$v" || return 1
}

test_parse_csv_skips_per_stream_lines_with_parallel_streams() {
    # With -P 4 iperf2 emits per-stream + SUM lines. The parser must
    # only keep full-duration lines. We simulate: 4 stream lines for a
    # short interval (wrong duration) plus one full-duration aggregate
    # per direction.
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" <<'EOF'
# pair_a=a pair_b=b duration=10 port=5001 parallel=1 test_start=1700000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,1,0.0-1.0,12500000,100000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,2,0.0-1.0,12500000,100000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000
20260101120000.000,10.0.0.2,5001,10.0.0.1,54321,3,0.0-10.0,1100000000,880000000
EOF
    run_orch parse-csv
    assert_status 0 "$RUN_RC" || return 1
    local csv="$rd/iperf_results.csv"
    local v
    v=$(csv_cell "$csv" a b mbps)
    assert_eq "1000.0" "$v" "should pick the 0.0-10.0 aggregate, not 0.0-1.0" || return 1
}

test_parse_csv_writes_results_csv_in_run_dir() {
    local rd; rd=$(prep_results_dir)
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    run_orch parse-csv >/dev/null 2>&1
    [ -f "$rd/iperf_results.csv" ] || {
        echo "iperf_results.csv missing in run dir" >&2
        return 1
    }
}

test_parse_csv_includes_required_columns() {
    local rd; rd=$(prep_results_dir)
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    run_orch parse-csv >/dev/null 2>&1
    local csv="$rd/iperf_results.csv"
    local header
    header=$(head -n1 "$csv")
    for col in timestamp source target status protocol mbps bps pair_a pair_b filename; do
        assert_contains "$header" "$col" "header missing column: $col" || return 1
    done
}

run_test test_parse_csv_no_logs_produces_error
run_test test_parse_csv_extracts_both_directions
run_test test_parse_csv_handles_multiple_logs
run_test test_parse_csv_missing_header_marks_no_header
run_test test_parse_csv_missing_summary_marks_no_summary
run_test test_parse_csv_propagates_iperf_error_text
run_test test_parse_csv_no_summary_row_keeps_the_header_fields
run_test test_parse_csv_direction_missing_row_keeps_test_start
run_test test_parse_csv_says_a_test_was_killed_by_the_test_timeout
run_test test_parse_csv_non_default_port_still_detects_directions
run_test test_parse_csv_skips_per_stream_lines_with_parallel_streams
test_parse_csv_filters_by_active_server_list() {
    local rd; rd=$(prep_results_dir)
    # Two pairs in the logs: a<->b and a<->c. servers.txt comments out c.
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    write_ok_log "$rd/iperf_test_a_to_c_${IPERF_RUN_ID}.log" a c 800000000 700000000
    cat > "$IPERF_SERVERS" <<'EOF'
a
b
# c     <- commented out: should not appear in CSV
EOF
    run_orch parse-csv >/dev/null 2>&1
    local n_c
    n_c=$(awk -F, 'NR>1 && ($2=="c" || $3=="c")' "$rd/iperf_results.csv" | wc -l)
    assert_eq "0" "$n_c" "rows referencing the commented-out host should be dropped" || return 1
    local n_b
    n_b=$(awk -F, 'NR>1 && ($2=="b" || $3=="b")' "$rd/iperf_results.csv" | wc -l)
    [ "$n_b" -gt 0 ] || { echo "expected rows for active host b" >&2; return 1; }
    # IO-048: it says which hosts it left out, and from which list, and
    # the Wrote line counts every log it read.
    assert_contains "$RUN_OUT" "Left out 2 row(s) for host(s) not in the server list ($IPERF_SERVERS): c" \
        "the message names the host and the list" || return 1
    assert_contains "$RUN_OUT" "Wrote 2 rows (2 OK, 2 left out) from 2 log files" "the Wrote line" || return 1
}

# IO-048: a log emptied by a full disk (NO_HEADER) names no host, so the
# server list cannot rule it out. 2.13.2 dropped its row and blamed the list
# ("Filtered 1 row(s) for hosts not in current servers.txt"), and counted
# only the logs that still had a row.
test_parse_csv_keeps_a_no_header_row_under_a_server_list() {
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" <<'EOF'
# pair_a=a pair_b=b conn_ip=b duration=10 port=5001 parallel=1 full_duplex=0 test_start=1700000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000
EOF
    : > "$rd/iperf_test_b_to_a_${IPERF_RUN_ID}.log"
    write_server_list a b >/dev/null
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv: $RUN_OUT" || return 1
    local csv="$rd/iperf_results.csv"
    assert_eq "2" "$(csv_row_count "$csv")" "the OK row and the NO_HEADER row" || return 1
    grep -q ",NO_HEADER," "$csv" || { echo "no NO_HEADER row:" >&2; cat "$csv" >&2; return 1; }
    assert_not_contains "$RUN_OUT" "not in current servers.txt" "nothing was left out" || return 1
    assert_not_contains "$RUN_OUT" "Left out" "nothing was left out" || return 1
    assert_contains "$RUN_OUT" "Wrote 2 rows (1 OK) from 2 log files" "every log is counted" || return 1
}

# IO-048: a list that names none of the run's hosts leaves no rows, and
# parse-csv says that, not "No log files found".
test_parse_csv_says_when_the_list_leaves_no_rows() {
    local rd; rd=$(prep_results_dir)
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    write_server_list x y >/dev/null
    run_orch parse-csv
    assert_ne 0 "$RUN_RC" "nothing to write is still a failure" || return 1
    assert_contains "$RUN_OUT" "The server list ($IPERF_SERVERS) left no rows" "says the list left nothing" || return 1
    assert_contains "$RUN_OUT" "not in the server list ($IPERF_SERVERS): a, b" "and which hosts" || return 1
    assert_not_contains "$RUN_OUT" "No log files found" "the logs are there" || return 1
}

# IO-048: when the plan carries the host list, the message names the plan,
# not servers.txt.
test_parse_csv_names_the_plan_when_it_carries_the_hosts() {
    local rd; rd=$(prep_results_dir)
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    write_ok_log "$rd/iperf_test_a_to_c_${IPERF_RUN_ID}.log" a c 800000000 700000000
    printf '# iperf-orchestrator plan\na\nb\n' > iperf_plan.conf
    unset IPERF_SERVERS
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv: $RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "Left out 2 row(s) for host(s) not in the plan (./iperf_plan.conf): c" \
        "the message names the plan" || return 1
}

run_test test_parse_csv_writes_results_csv_in_run_dir
run_test test_parse_csv_filters_by_active_server_list
run_test test_parse_csv_keeps_a_no_header_row_under_a_server_list
run_test test_parse_csv_says_when_the_list_leaves_no_rows
run_test test_parse_csv_names_the_plan_when_it_carries_the_hosts
run_test test_parse_csv_includes_required_columns

test_parse_csv_includes_bind_columns() {
    local rd; rd=$(prep_results_dir)
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    run_orch parse-csv >/dev/null 2>&1
    local csv="$rd/iperf_results.csv"
    local header; header=$(head -n1 "$csv")
    for col in bind_iface bind_ip; do
        assert_contains "$header" "$col" "header missing column: $col" || return 1
    done
}

test_parse_csv_populates_bind_columns_from_header() {
    # Per-test log header now carries bind_iface=... bind_ip=...; the
    # parser must propagate those into every row from that file (both
    # directions, including DIRECTION_MISSING placeholders).
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" <<'EOF'
# pair_a=a pair_b=b duration=10 port=5001 parallel=1 bind_iface=bond0 bind_ip=10.10.5.41 test_start=1700000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000
20260101120000.000,10.0.0.2,5001,10.0.0.1,54321,3,0.0-10.0,1100000000,880000000
EOF
    run_orch parse-csv >/dev/null 2>&1
    local csv="$rd/iperf_results.csv"
    local v
    v=$(csv_cell "$csv" a b bind_iface)
    assert_eq "bond0" "$v" "a->b bind_iface should be bond0" || return 1
    v=$(csv_cell "$csv" a b bind_ip)
    assert_eq "10.10.5.41" "$v" "a->b bind_ip should be 10.10.5.41" || return 1
    # Reverse direction in the same file shares the bind metadata.
    v=$(csv_cell "$csv" b a bind_iface)
    assert_eq "bond0" "$v" "b->a bind_iface should also be bond0" || return 1
}

test_parse_csv_bind_columns_empty_when_absent() {
    local rd; rd=$(prep_results_dir)
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    run_orch parse-csv >/dev/null 2>&1
    local csv="$rd/iperf_results.csv"
    local v
    v=$(csv_cell "$csv" a b bind_iface)
    assert_eq "" "$v" "bind_iface should be empty when header omits it" || return 1
    v=$(csv_cell "$csv" a b bind_ip)
    assert_eq "" "$v" "bind_ip should be empty when header omits it" || return 1
}

test_parse_csv_single_direction_log_emits_one_row() {
    # New default format: full_duplex=0 in the header, one CSV summary
    # row representing pair_a -> pair_b only. Reverse direction comes
    # from a separate log produced by the peer.
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_host-a_to_host-b_${IPERF_RUN_ID}.log" <<EOF
# pair_a=host-a pair_b=host-b duration=10 port=5001 parallel=1 full_duplex=0 test_start=1700000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000
EOF
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv should succeed" || return 1
    local csv="$rd/iperf_results.csv"
    local n; n=$(csv_row_count "$csv")
    assert_eq "1" "$n" "single-direction log -> one CSV row" || return 1
    local mbps status
    mbps=$(csv_cell "$csv" host-a host-b mbps)
    status=$(csv_cell "$csv" host-a host-b status)
    assert_eq "1000.0" "$mbps" "a->b mbps mismatch" || return 1
    assert_eq "OK" "$status" "a->b status should be OK" || return 1
    # No reverse-direction row (not even DIRECTION_MISSING) for single-direction logs.
    local rev; rev=$(csv_cell "$csv" host-b host-a status)
    assert_eq "" "$rev" "single-direction log must not emit a reverse-direction row" || return 1
}

test_parse_csv_rolling_log_without_full_duplex_key_emits_one_row() {
    # Rolling probes wrote their header without full_duplex=0 until 2.6.0,
    # and a header missing the key was parsed as a legacy --full-duplex log:
    # every probe gained a phantom DIRECTION_MISSING row for the reverse
    # direction. conn_ip= only ever appears in one-way headers (it arrived
    # after --full-duplex was dropped), so such a log must parse as one row
    # -- which also repairs rolling runs collected before the fix.
    local rd; rd=$(prep_results_dir)
    cat > "$rd/iperf_test_host-a_to_host-b_1_${IPERF_RUN_ID}.log" <<EOF
# pair_a=host-a pair_b=host-b conn_ip=host-b run_id=${IPERF_RUN_ID} duration=10 port=5001 parallel=1 bind_iface= bind_ip= test_start=1700000000
20260101120000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000
EOF
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv should succeed" || return 1
    local csv="$rd/iperf_results.csv"
    assert_eq "1" "$(csv_row_count "$csv")" "rolling probe log -> one CSV row" || return 1
    assert_eq "OK" "$(csv_cell "$csv" host-a host-b status)" "a->b status should be OK" || return 1
    assert_eq "" "$(csv_cell "$csv" host-b host-a status)" \
        "rolling probe log must not emit a reverse-direction row" || return 1
}

# IO-059: csv's default line ending is CRLF, which left a '\r' on every
# row's last field (test_start) for a shell script to trip over.
test_parse_csv_writes_lf_line_endings() {
    local rd; rd=$(prep_results_dir)
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv should succeed" || return 1
    local n_cr
    n_cr=$(grep -c $'\r' "$rd/iperf_results.csv")
    assert_eq "0" "$n_cr" "iperf_results.csv should have no carriage returns" || return 1
}

# A CSV written by 2.13.2 or earlier ends its lines in CRLF; every reader
# still takes it.
test_parse_csv_crlf_csv_from_older_versions_still_reads() {
    local rd; rd=$(prep_results_dir)
    write_ok_log "$rd/iperf_test_a_to_b_${IPERF_RUN_ID}.log" a b 1000000000 900000000
    run_orch parse-csv >/dev/null 2>&1
    sed -i 's/$/\r/' "$rd/iperf_results.csv"
    assert_eq "3" "$(grep -c $'\r' "$rd/iperf_results.csv")" "the CSV should now be CRLF" || return 1
    run_orch make-pivot
    assert_status 0 "$RUN_RC" "make-pivot reads a CRLF CSV" || return 1
    assert_contains "$(cat "$rd/iperf_pivot.txt")" "1000.00" "the pivot has a -> b" || return 1
    run_orch results-summary
    assert_status 0 "$RUN_RC" "results-summary reads a CRLF CSV" || return 1
    assert_contains "$RUN_OUT" "900.00" "results-summary has b -> a" || return 1
    run_orch export-overlay --overlay-out -
    assert_status 0 "$RUN_RC" "export-overlay reads a CRLF CSV" || return 1
    assert_contains "$RUN_OUT" "iperf_mbps_out	a	1000" "the overlay has a -> b" || return 1
    if python3 -c 'import matplotlib, numpy' >/dev/null 2>&1; then
        run_orch make-heatmap
        assert_status 0 "$RUN_RC" "make-heatmap reads a CRLF CSV" || return 1
    fi
}

run_test test_parse_csv_writes_lf_line_endings
run_test test_parse_csv_crlf_csv_from_older_versions_still_reads
run_test test_parse_csv_includes_bind_columns
run_test test_parse_csv_populates_bind_columns_from_header
run_test test_parse_csv_bind_columns_empty_when_absent
run_test test_parse_csv_single_direction_log_emits_one_row
run_test test_parse_csv_rolling_log_without_full_duplex_key_emits_one_row

report_tests
