#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

#
# Tests for `export-overlay`: a run's CSVs rendered as datacenter layout
# viewer overlay samples (`<test> <target> <value> [key=value ...]`).
#
# Two things are worth guarding. The invariant that quietly flatters every
# number if it breaks: a direction that produced no measurement must never
# arrive as 0 Mb/s -- it leaves as iperf_status=FAIL and pulls its host's
# iperf_ok_pct down. And the derived overlays, which are the reason to
# export at all: each one is checked against a hand-computed value here,
# because a wrong ratio is invisible on a floor plan.

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

RUN_DIR() { echo "$RESULTS_BASE/$IPERF_RUN_ID"; }

# Two hosts, one full-duplex pair (both directions OK), plus one direction
# that failed and one host whose per-core CPU columns are blank.
write_csvs() {
    local run_dir; run_dir="$(RUN_DIR)"
    mkdir -p "$run_dir"
    ln -sfn "$IPERF_RUN_ID" "$RESULTS_BASE/latest"
    cat > "$run_dir/iperf_results.csv" <<'CSV'
timestamp,source,target,status,protocol,duration_s,parallel_streams,bind_iface,bind_ip,bytes_transferred,bps,mbps,src_port,dst_port,pair_a,pair_b,filename,error,test_start
20260101120000,hostA,hostB,OK,TCP,10,1,eth0,10.0.0.1,1250000000,1000000000,1000.0,54321,5001,hostA,hostB,a_to_b.log,,1767268800
20260101120000,hostB,hostA,OK,TCP,10,1,eth0,10.0.0.2,1100000000,880000000,880.0,5001,54321,hostA,hostB,a_to_b.log,,1767268800
20260101120000,hostA,hostC,OK,TCP,10,1,eth0,10.0.0.1,1000000000,800000000,800.0,54322,5001,hostA,hostC,a_to_c.log,,1767268800
20260101120000,hostC,hostA,NO_SUMMARY,TCP,10,1,,,,,,5001,54322,hostA,hostC,a_to_c.log,no summary line,1767268800
CSV
    cat > "$run_dir/cpu_summary.csv" <<'CSV'
host,source,n_cpus,peak_total_pct,mean_total_pct,peak_softirq_pct,peak_softirq_cpu,peak_sys_pct,peak_user_pct,peak_idle_floor_pct
hostA,mpstat,16,45.0,31.2,12.5,3,20.1,18.4,22.0
hostC,proc_stat,,38.0,25.5,,,15.0,20.0,
CSV
}

# Sample lines only: no comments, no !test metadata.
samples_of() { grep -v '^#' | grep -v '^!test'; }

test_export_overlay_writes_the_run_directory_file() {
    write_csvs
    run_orch export-overlay
    assert_status 0 "$RUN_RC" "export-overlay should exit 0" || return 1
    local out; out="$(RUN_DIR)/iperf_overlay.tsv"
    assert_file_exists "$out" "should write iperf_overlay.tsv into the run dir" || return 1
    local body; body="$(cat "$out")"
    assert_contains "$body" "!test	iperf_mbps_out" "should declare mbps_out metadata" || return 1
    assert_contains "$body" "iperf_mbps_out	hostA	1000	peer=hostB" "outbound sample" || return 1
    assert_contains "$body" "iperf_mbps_in	hostB	1000	peer=hostA" "the same test seen inbound" || return 1
    # Every sample carries its run, which is what keeps appended runs apart.
    assert_contains "$body" "run=$IPERF_RUN_ID" "samples should carry the run id" || return 1
}

test_export_overlay_writes_stdout_without_log_noise() {
    write_csvs
    RUN_OUT="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null)"
    RUN_RC=$?
    assert_status 0 "$RUN_RC" "stdout export should exit 0" || return 1
    # Nothing but comments, !test lines and samples may reach stdout.
    local stray
    stray=$(printf '%s\n' "$RUN_OUT" | grep -c 'Exporting overlay' || true)
    assert_eq "0" "$stray" "progress logging must not pollute the samples" || return 1
    local fields
    fields=$(printf '%s\n' "$RUN_OUT" | samples_of | head -n 1 | awk -F'\t' '{print NF}')
    [ "${fields:-0}" -ge 3 ] || {
        echo "sample lines should be tab-separated with at least 3 fields" >&2
        return 1
    }
}

test_export_overlay_never_invents_zero_for_a_failed_direction() {
    write_csvs
    RUN_OUT="$(bash "$ORCH" export-overlay --overlay-out - 2>"$TEST_TMPDIR/err")"
    local samples; samples="$(printf '%s\n' "$RUN_OUT" | samples_of)"
    assert_not_contains "$samples" "iperf_mbps_out	hostC" "the failed direction has no throughput" || return 1
    assert_contains "$samples" "iperf_status	hostC	FAIL" "it becomes a FAIL verdict" || return 1
    assert_contains "$samples" "status=NO_SUMMARY" "carrying the status that explains it" || return 1
    assert_contains "$(cat "$TEST_TMPDIR/err")" "1 direction(s) had no measurement" \
        "and is counted on stderr" || return 1
    # Blank per-core cells in cpu_summary.csv are "not measured" too.
    assert_contains "$samples" "iperf_cpu_peak	hostC	38" "proc_stat host keeps what it has" || return 1
    assert_not_contains "$samples" "iperf_cpu_softirq	hostC" "blank softirq is not exported" || return 1
}

test_export_overlay_reduce_collapses_to_one_sample_per_host() {
    write_csvs
    local full reduced
    full=$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of | wc -l)
    reduced=$(bash "$ORCH" export-overlay --overlay-out - --overlay-reduce 2>/dev/null | samples_of | wc -l)
    [ "$reduced" -lt "$full" ] || {
        echo "--overlay-reduce should emit fewer samples ($reduced vs $full)" >&2
        return 1
    }
    local per_host
    per_host=$(bash "$ORCH" export-overlay --overlay-out - --overlay-reduce 2>/dev/null \
        | samples_of | grep -c '^iperf_mbps_out	hostA	' || true)
    assert_eq "1" "$per_host" "one mbps_out sample per host after --overlay-reduce" || return 1
    # hostA's two outbound directions (1000 and 800) reduce to their median.
    local value
    value=$(bash "$ORCH" export-overlay --overlay-out - --overlay-reduce 2>/dev/null \
        | samples_of | awk -F'\t' '$1=="iperf_mbps_out" && $2=="hostA" {print $3}')
    assert_eq "900" "$value" "median of the directions it measured" || return 1
}

test_export_overlay_maps_and_prefixes_targets() {
    write_csvs
    printf '# test host -> layout element\nhostA DH1/A/R01/u01\nhostB,DH1/A/R01/u02\n' \
        > "$TEST_TMPDIR/map.txt"
    RUN_OUT="$(bash "$ORCH" export-overlay --overlay-out - \
        --overlay-map "$TEST_TMPDIR/map.txt" 2>"$TEST_TMPDIR/err")"
    assert_contains "$RUN_OUT" "iperf_mbps_out	DH1/A/R01/u01" "mapped host is renamed" || return 1
    assert_contains "$(cat "$TEST_TMPDIR/err")" "not in the map file" \
        "hosts missing from the map are reported, not dropped" || return 1
    assert_contains "$RUN_OUT" "hostC" "and are left under their own name" || return 1
    # A peer names another element of the same layout, so it is renamed too.
    assert_contains "$RUN_OUT" "peer=DH1/A/R01/u02" "peers are mapped as well" || return 1

    RUN_OUT="$(bash "$ORCH" export-overlay --overlay-out - --overlay-prefix 'DH1/A/' 2>/dev/null)"
    assert_contains "$RUN_OUT" "iperf_mbps_out	DH1/A/hostA" "prefix reaches every target" || return 1
}

test_export_overlay_writes_ndjson() {
    write_csvs
    local out="$TEST_TMPDIR/overlay.ndjson"
    run_orch export-overlay --overlay-out "$out"
    assert_status 0 "$RUN_RC" "ndjson export should exit 0" || return 1
    local body; body="$(cat "$out")"
    # The extension picks the format; no second flag needed.
    assert_contains "$body" '{"!test": "iperf_mbps_out"' "metadata as a JSON object" || return 1
    assert_contains "$body" '"test": "iperf_mbps_out"' "samples as JSON objects" || return 1
    assert_contains "$body" '"value": 1000.0' "numbers stay numbers" || return 1
    # One object per line keeps the format append-only.
    local braces; braces=$(grep -c '^{' "$out")
    local lines;  lines=$(grep -vc '^#' "$out")
    assert_eq "$lines" "$braces" "every non-comment line is its own object" || return 1
}

# every_line_is_json FILE: each line parses as JSON (a reader of NDJSON
# parses every line; a '#' header is not JSON).
every_line_is_json() {
    python3 - "$1" <<'PY'
import json, sys
with open(sys.argv[1]) as handle:
    for number, line in enumerate(handle, 1):
        try:
            json.loads(line)
        except ValueError as exc:
            sys.exit("line %d is not JSON (%s): %s" % (number, exc, line.rstrip()))
PY
}

test_export_overlay_ndjson_is_json_on_every_line() {
    write_csvs
    write_server_list hostA hostB hostC hostD >/dev/null
    local out="$TEST_TMPDIR/overlay.ndjson"
    bash "$ORCH" export-overlay --overlay-out "$out" --overlay-line-rate 10000 2>"$TEST_TMPDIR/err"
    every_line_is_json "$out" || return 1
    # Appending keeps it so.
    bash "$ORCH" export-overlay --overlay-out "$out" --overlay-append 2>/dev/null
    every_line_is_json "$out" || return 1
    bash "$ORCH" export-overlay --overlay-out - --overlay-format ndjson \
        >"$TEST_TMPDIR/stdout.ndjson" 2>"$TEST_TMPDIR/err2"
    every_line_is_json "$TEST_TMPDIR/stdout.ndjson" || return 1
    # What the header says is not lost: it goes to stderr.
    local err; err="$(cat "$TEST_TMPDIR/err")"
    assert_contains "$err" "# iperf-orchestrator " "the header's first line is on stderr" || return 1
    assert_contains "$err" "# run test-run, mode " "the run and its mode" || return 1
    assert_contains "$err" "# line rate 10000 Mb/s" "the line rate" || return 1
    assert_contains "$err" "1 host(s) in the server list produced no rows at all: hostD" \
        "the hosts that produced no rows" || return 1
    assert_contains "$(cat "$TEST_TMPDIR/err2")" "# run test-run, mode " "to stdout as well as to a file" || return 1
}

test_export_overlay_appends_instead_of_replacing() {
    write_csvs
    local out="$TEST_TMPDIR/nightly.tsv"
    bash "$ORCH" export-overlay --overlay-out "$out" >/dev/null 2>&1
    local first; first=$(samples_of < "$out" | wc -l)
    bash "$ORCH" export-overlay --overlay-out "$out" --overlay-append >/dev/null 2>&1
    local both; both=$(samples_of < "$out" | wc -l)
    assert_eq "$((first * 2))" "$both" "appending keeps the samples already there" || return 1
    # Without --overlay-append the file is replaced, not grown.
    bash "$ORCH" export-overlay --overlay-out "$out" >/dev/null 2>&1
    local again; again=$(samples_of < "$out" | wc -l)
    assert_eq "$first" "$again" "a plain export replaces the destination" || return 1
}

test_export_overlay_no_meta_omits_the_test_lines() {
    write_csvs
    RUN_OUT="$(bash "$ORCH" export-overlay --overlay-out - --overlay-no-meta 2>/dev/null)"
    assert_not_contains "$RUN_OUT" "!test" "--overlay-no-meta drops the metadata lines" || return 1
    assert_contains "$RUN_OUT" "iperf_mbps_out" "but keeps the samples" || return 1
}

test_export_overlay_rejects_an_unknown_format() {
    write_csvs
    run_orch export-overlay --overlay-format xml
    # Refused at startup with the other values since IO-037, so exit 2.
    assert_status 2 "$RUN_RC" "an unknown format should fail" || return 1
    assert_contains "$RUN_OUT" "expected 'tsv' or 'ndjson'" "and say what it wanted" || return 1
}

test_export_overlay_dies_without_a_results_csv() {
    mkdir -p "$(RUN_DIR)"
    ln -sfn "$IPERF_RUN_ID" "$RESULTS_BASE/latest"
    run_orch export-overlay
    assert_status 1 "$RUN_RC" "should die when the CSV is missing" || return 1
    assert_contains "$RUN_OUT" "No CSV" "should explain what is missing" || return 1
}

test_export_overlay_reads_a_csv_without_a_status_column() {
    # Hand-made and pre-2.0 CSVs have no status column; there a row that
    # carries a number is a row that succeeded.
    local run_dir; run_dir="$(RUN_DIR)"
    mkdir -p "$run_dir"
    ln -sfn "$IPERF_RUN_ID" "$RESULTS_BASE/latest"
    printf 'source,target,mbps,error,filename\nhostA,hostB,500,,a.log\nhostB,hostA,,READ_ERROR,a.log\n' \
        > "$run_dir/iperf_results.csv"
    RUN_OUT="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null)"
    assert_contains "$RUN_OUT" "iperf_mbps_out	hostA	500" "the measured row is exported" || return 1
    assert_contains "$RUN_OUT" "iperf_status	hostB	FAIL" "the blank one is a FAIL" || return 1
}

test_process_exports_the_overlay_only_when_asked() {
    write_csvs
    # The fleet-facing steps of `process` are stubbed out: what is under
    # test is whether the overlay export is wired into it, not the pipeline.
    cmd_collect_results() { :; }
    cmd_parse_csv()       { :; }
    cmd_parse_cpu()       { :; }
    cmd_make_pivot()      { :; }
    cmd_make_heatmap()    { :; }
    local out; out="$(RUN_DIR)/iperf_overlay.tsv"

    IPERF_OVERLAY=0
    cmd_process >/dev/null 2>&1
    [ ! -f "$out" ] || {
        echo "process should not write an overlay unless asked" >&2
        return 1
    }

    IPERF_OVERLAY=1
    cmd_process >/dev/null 2>&1
    assert_file_exists "$out" "--overlay should export as part of process" || return 1
}

# The fixture, in numbers, so the expectations below are checkable by hand:
#   measured: A->B 1000, B->A 880, A->C 800     median = 880
#   failed:   C->A (NO_SUMMARY)
#   pair A/B is measured both ways: |1000-880| / 1000 = 12% asymmetry
#   pair A/C is not, so it gets none
#   A sent 2 directions, both measured (100%); C sent 1, which failed (0%)

test_export_overlay_scores_each_direction_against_the_run_median() {
    write_csvs
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    local fast slow
    fast=$(printf '%s\n' "$samples" | awk -F'\t' '$1=="iperf_rel_median" && $4=="peer=hostB" {print $3}')
    slow=$(printf '%s\n' "$samples" | awk -F'\t' '$1=="iperf_rel_median" && $4=="peer=hostC" {print $3}')
    # 1000/880 and 800/880 of the run's median.
    # Four significant digits, fixed notation -- the same rule
    # matrix_orchestrator's export uses, so numbers written into a shared
    # results file by either tool read alike and neither turns into 1.2e+06.
    assert_eq "113.6" "$fast" "the fast direction reads above the median" || return 1
    assert_eq "90.91" "$slow" "the slow one reads below it" || return 1
}

# h3 receives at half speed and sends at full speed: every direction into it
# is 500, every other one 1000, so the run's median is 1000.
test_export_overlay_scores_what_a_host_receives_against_the_run_median() {
    local run_dir; run_dir="$(RUN_DIR)"
    mkdir -p "$run_dir"
    ln -sfn "$IPERF_RUN_ID" "$RESULTS_BASE/latest"
    cat > "$run_dir/iperf_results.csv" <<'CSV'
timestamp,source,target,status,protocol,duration_s,parallel_streams,bind_iface,bind_ip,bytes_transferred,bps,mbps,src_port,dst_port,pair_a,pair_b,filename,error,test_start
20260101120000,h1,h2,OK,TCP,10,1,,,,,1000.0,54321,5001,h1,h2,h1_to_h2.log,,1767268800
20260101120000,h2,h1,OK,TCP,10,1,,,,,1000.0,54321,5001,h2,h1,h2_to_h1.log,,1767268800
20260101120000,h1,h3,OK,TCP,10,1,,,,,500.0,54321,5001,h1,h3,h1_to_h3.log,,1767268800
20260101120000,h3,h1,OK,TCP,10,1,,,,,1000.0,54321,5001,h3,h1,h3_to_h1.log,,1767268800
20260101120000,h2,h3,OK,TCP,10,1,,,,,500.0,54321,5001,h2,h3,h2_to_h3.log,,1767268800
20260101120000,h3,h2,OK,TCP,10,1,,,,,1000.0,54321,5001,h3,h2,h3_to_h2.log,,1767268800
CSV
    local out samples
    out="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null)"
    samples="$(printf '%s\n' "$out" | samples_of)"
    # Credited to the receiver, h3's slowness shows on h3, once per peer...
    assert_contains "$samples" "iperf_rel_median_in	h3	50	peer=h1" "received from h1 at half the median" || return 1
    assert_contains "$samples" "iperf_rel_median_in	h3	50	peer=h2" "and from h2" || return 1
    # ...where the sender-only overlay reads h3 as healthy: it sends at speed.
    local sent
    sent=$(printf '%s\n' "$samples" | awk -F'\t' '$1=="iperf_rel_median" && $2=="h3" {print $3}' | sort -u)
    assert_eq "100" "$sent" "iperf_rel_median, sender only, reads h3 at 100" || return 1
    # Declared like iperf_rel_median, and each label says which end it is.
    local meta_in meta_out
    meta_in=$(printf '%s\n' "$out" | awk -F'\t' '$1=="!test" && $2=="iperf_rel_median_in"')
    meta_out=$(printf '%s\n' "$out" | awk -F'\t' '$1=="!test" && $2=="iperf_rel_median"')
    assert_contains "$meta_in" "palette=rdbu	min=0	max=200	agg=median" "the same scale and preset" || return 1
    assert_contains "$meta_in" 'label="Received throughput vs run median"' "credited to the receiver" || return 1
    assert_contains "$meta_out" 'label="Sent throughput vs run median"' "credited to the sender" || return 1
}

test_export_overlay_measures_pair_asymmetry_both_ways() {
    write_csvs
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    assert_contains "$samples" "iperf_asymmetry	hostA	12	peer=hostB" "credited to one end" || return 1
    assert_contains "$samples" "iperf_asymmetry	hostB	12	peer=hostA" "and to the other" || return 1
    # A pair measured in only one direction has no asymmetry to report;
    # inventing one from a single number would be a guess.
    local half
    half=$(printf '%s\n' "$samples" | grep -c '^iperf_asymmetry.*hostC' || true)
    assert_eq "0" "$half" "a pair measured one way only has no asymmetry to report" || return 1
}

test_export_overlay_reports_how_much_of_each_host_measured() {
    write_csvs
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    # Send and receive are tallied separately and the worse one is reported.
    # hostA sent both its directions fine but only half of what was aimed at
    # it arrived, because hostC could not send.
    assert_contains "$samples" "iperf_ok_pct	hostA	50	sent=2/2	recv=1/2" "the worse of a host's two sides" || return 1
    # hostC receives fine and sends nothing: averaging those halves would
    # report a dead sender as half-well, so the worse side wins.
    assert_contains "$samples" "iperf_ok_pct	hostC	0	sent=0/1	recv=1/1" "a host that cannot send reads zero" || return 1
    assert_contains "$samples" "iperf_ok_pct	hostB	100	sent=1/1	recv=1/1" "a host with nothing wrong reads 100" || return 1
    assert_contains "$samples" "iperf_peers	hostA	2" "and how wide its mesh reached" || return 1
}

test_export_overlay_colours_failures_by_kind() {
    write_csvs
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    # A second overlay carrying only the failures, valued by why: a rack full
    # of DIRECTION_MISSING is a different problem from one full of READ_ERROR.
    assert_contains "$samples" "iperf_fail_kind	hostC	NO_SUMMARY" "failures carry their kind" || return 1
    local ok_rows
    ok_rows=$(printf '%s\n' "$samples" | grep -c '^iperf_fail_kind.*hostB' || true)
    assert_eq "0" "$ok_rows" "a host with no failures gets no fail_kind sample" || return 1
    # And the verdict sample says what happened and which log to open.
    assert_contains "$samples" "err=no_summary_line" "the error text rides along" || return 1
    assert_contains "$samples" "log=a_to_c.log" "so does the log to open" || return 1
}

test_export_overlay_records_the_bound_interface() {
    write_csvs
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    # With --bind, half a floor testing over a different NIC than the other
    # half explains an asymmetry you would otherwise chase in the fabric.
    assert_contains "$samples" "iperf_bind_iface	hostA	eth0	peer=hostB	ip=10.0.0.1" \
        "the interface the traffic actually rode" || return 1
}

test_export_overlay_totals_the_duplex_load_per_host() {
    write_csvs
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    # All four flows share a test window, so they were on the wire together
    # and their rates add: hostA sent 1000 + 800 and received 880.
    assert_contains "$samples" "iperf_mbps_duplex	hostA	2680	flows=3" "concurrent flows add" || return 1
    # hostC only ever received, and that still counts as carried traffic.
    assert_contains "$samples" "iperf_mbps_duplex	hostC	800	flows=1" "receive-only host" || return 1
}

# Rolling mode probes the same pair over and over. Those samples are not
# concurrent, and summing them reports more than the NIC can carry -- the
# mistake that once produced above-line-rate cells in the pivot.
write_rolling_csv() {
    local run_dir; run_dir="$(RUN_DIR)"
    mkdir -p "$run_dir"
    ln -sfn "$IPERF_RUN_ID" "$RESULTS_BASE/latest"
    {
        echo "timestamp,source,target,status,protocol,duration_s,parallel_streams,bind_iface,bind_ip,bytes_transferred,bps,mbps,src_port,dst_port,pair_a,pair_b,filename,error,test_start"
        # Three back-to-back probes of one pair: 10s windows at t, t+20, t+40.
        echo "20260101120000,hostA,hostB,OK,TCP,10,1,,,,,900.0,54321,5001,hostA,hostB,r1.log,,1767268800"
        echo "20260101120020,hostA,hostB,OK,TCP,10,1,,,,,1000.0,54321,5001,hostA,hostB,r2.log,,1767268820"
        echo "20260101120040,hostA,hostB,OK,TCP,10,1,,,,,1100.0,54321,5001,hostA,hostB,r3.log,,1767268840"
    } > "$run_dir/iperf_results.csv"
}

test_export_overlay_never_sums_repeated_probes() {
    write_rolling_csv
    local samples value
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    value=$(printf '%s\n' "$samples" | awk -F'\t' '$1=="iperf_mbps_duplex" && $2=="hostA" {print $3}')
    # Each probe ran alone, so the host carried ~1000 Mb/s at a time -- the
    # average across the three windows, never their 3000 Mb/s sum.
    assert_eq "1000" "$value" "repeated probes average, they do not add" || return 1
    # And the pair's two directions are compared as medians, so ordinary
    # probe-to-probe variance is not read as a duplex fault.
    local asym
    asym=$(printf '%s\n' "$samples" | grep -c '^iperf_asymmetry' || true)
    assert_eq "0" "$asym" "one-way pair still reports no asymmetry" || return 1
}

test_export_overlay_omits_duplex_it_cannot_know() {
    # A CSV with no test_start cannot say what was in flight at once, so the
    # overlay is left out rather than guessed at.
    local run_dir; run_dir="$(RUN_DIR)"
    mkdir -p "$run_dir"
    ln -sfn "$IPERF_RUN_ID" "$RESULTS_BASE/latest"
    printf 'source,target,status,mbps,filename\nhostA,hostB,OK,900,a.log\nhostB,hostA,OK,1000,a.log\n' \
        > "$run_dir/iperf_results.csv"
    RUN_OUT="$(bash "$ORCH" export-overlay --overlay-out - 2>"$TEST_TMPDIR/err")"
    assert_not_contains "$RUN_OUT" "iperf_mbps_duplex" "no duplex without test windows" || return 1
    assert_contains "$(cat "$TEST_TMPDIR/err")" "no test_start/duration" "and it says why" || return 1
    assert_contains "$RUN_OUT" "iperf_mbps_out	hostA	900" "the throughput samples still land" || return 1
}

test_export_overlay_keeps_the_cpu_detail_the_csv_carries() {
    write_csvs
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    assert_contains "$samples" "iperf_cpu_mean	hostA	31.2" "mean CPU, not only the peak" || return 1
    assert_contains "$samples" "iperf_cpu_sys	hostA	20.1" "system time" || return 1
    assert_contains "$samples" "iperf_cpu_user	hostA	18.4" "user time" || return 1
    # Which core saturated, and which parser produced the row, are what turn
    # a high softirq number into an actionable one.
    assert_contains "$samples" "iperf_cpu_softirq	hostA	12.5	src=mpstat	cores=16	core=3" \
        "softirq names its core" || return 1
    assert_contains "$samples" "src=proc_stat" "a fallback-parsed host says so" || return 1
}

test_export_overlay_metadata_pins_percentages_to_a_real_scale() {
    write_csvs
    local meta
    meta="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | grep '^!test')"
    # Auto-scaling a percentage makes the highest value look alarming
    # whatever it is; every % overlay states its own 0-100.
    assert_contains "$meta" "iperf_cpu_peak	unit=%	higher=bad	min=0	max=100" "CPU is 0-100" || return 1
    assert_contains "$meta" "iperf_ok_pct	unit=%	higher=good	min=0	max=100" "so is coverage" || return 1
    # On a mesh every host's *worst* direction is the one to the sick host,
    # so aggregating relative throughput with min paints the whole floor red
    # and hides the host that is actually slow. The median separates them.
    assert_contains "$meta" "iperf_rel_median" "relative throughput is declared" || return 1
    local rel_agg
    rel_agg=$(printf '%s\n' "$meta" | awk -F'\t' '$2=="iperf_rel_median"' | grep -o 'agg=[a-z]*')
    assert_eq "agg=median" "$rel_agg" "relative throughput aggregates by median" || return 1
    # The same trap with max: every host shares a pair with a lopsided host,
    # so max paints them all with that pair's gap. The median finds the host.
    local asym_agg
    asym_agg=$(printf '%s\n' "$meta" | awk -F'\t' '$2=="iperf_asymmetry"' | grep -o 'agg=[a-z]*')
    assert_eq "agg=median" "$asym_agg" "pair asymmetry aggregates by median" || return 1
    # The relative overlay diverges around 100%: faster and slower read
    # differently, not just "more is bluer".
    assert_contains "$meta" "palette=rdbu	min=0	max=200" "relative throughput diverges at 100" || return 1
    # Every overlay that got a sample must declare itself, or it renders
    # with a guessed range and no unit.
    local test_names name
    test_names=$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of | cut -f1 | sort -u)
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        assert_contains "$meta" "!test	$name	" "$name should have a !test line" || return 1
    done <<< "$test_names"
}

test_export_overlay_header_records_the_run_shape() {
    write_csvs
    local header
    header="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | grep '^#')"
    assert_contains "$header" "3 direction(s) measured, 1 with no measurement" "counts in the header" || return 1
    assert_contains "$header" "duration=10s" "the run shape rides in the header, not on every line" || return 1
    # Which means the per-sample metadata stays short.
    local sample
    sample="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of | head -n 1)"
    assert_not_contains "$sample" "dur=10" "an unremarkable duration is not repeated per sample" || return 1
}

test_export_overlay_shows_hosts_that_never_reported() {
    write_csvs
    # hostD is in the server list and appears nowhere in the results: SSH
    # failed, iperf was missing, the host was down. With nothing exported
    # for it the viewer draws it exactly like a host that was never part of
    # the test, which is the one reading that is certainly wrong.
    write_server_list hostA hostB hostC hostD >/dev/null
    local samples err
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>"$TEST_TMPDIR/err" | samples_of)"
    err="$(cat "$TEST_TMPDIR/err")"
    # The roll call is its own overlay, per host, so it never reduces
    # together with the per-direction verdicts.
    assert_contains "$samples" "iperf_state	hostD	NO-DATA" "the silent host says so" || return 1
    # It reached none of the peers it was planned to reach: 0%, not an
    # absent sample, for the same reason the state is exported at all.
    assert_contains "$samples" "iperf_coverage	hostD	0	of=3" "and covers none of its planned peers" || return 1
    assert_contains "$samples" "iperf_state	hostA	TESTED" "a host that ran says so too" || return 1
    assert_not_contains "$samples" "iperf_status	hostD" "and stays out of the per-direction overlay" || return 1
    assert_contains "$samples" "iperf_ok_pct	hostD	0	sent=0/0	recv=0/0" \
        "and reads zero coverage, like every other broken host" || return 1
    assert_contains "$err" "produced no rows at all" "counted on stderr" || return 1
    # It is not invented as a measurement anywhere else.
    local ghost
    ghost=$(printf '%s\n' "$samples" | grep -c '^iperf_mbps.*hostD' || true)
    assert_eq "0" "$ghost" "a silent host gets no throughput samples" || return 1
}

# A host that was down in a mesh is not absent from the CSV: every peer's
# failed test to it names it. h3 here sent nothing and nothing reached it.
write_down_host_csv() {
    local run_dir; run_dir="$(RUN_DIR)"
    mkdir -p "$run_dir"
    ln -sfn "$IPERF_RUN_ID" "$RESULTS_BASE/latest"
    cat > "$run_dir/iperf_results.csv" <<'CSV'
timestamp,source,target,status,protocol,duration_s,parallel_streams,bind_iface,bind_ip,bytes_transferred,bps,mbps,src_port,dst_port,pair_a,pair_b,filename,error,test_start
20260101120000,h1,h2,OK,TCP,10,1,,,1250000000,1000000000,1000.0,54321,5001,h1,h2,h1_to_h2.log,,1767268800
20260101120000,h2,h1,OK,TCP,10,1,,,1250000000,1000000000,1000.0,54321,5001,h2,h1,h2_to_h1.log,,1767268800
20260101120000,h1,h3,NO_SUMMARY,TCP,10,1,,,,,,,,h1,h3,h1_to_h3.log,connect failed: No route to host,1767268800
20260101120000,h2,h3,NO_SUMMARY,TCP,10,1,,,,,,,,h2,h3,h2_to_h3.log,connect failed: No route to host,1767268800
CSV
}

test_export_overlay_marks_a_host_that_never_answered_no_data() {
    write_down_host_csv
    write_server_list h1 h2 h3 >/dev/null
    local samples err
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>"$TEST_TMPDIR/err" | samples_of)"
    err="$(cat "$TEST_TMPDIR/err")"
    # h3 is the target of two failed tests and the source of none: it never
    # answered, whatever the rows that name it say.
    assert_contains "$samples" "iperf_state	h3	NO-DATA" "a host that never answered is NO-DATA" || return 1
    assert_not_contains "$samples" "iperf_state	h3	TESTED" "not TESTED" || return 1
    assert_contains "$samples" "iperf_ok_pct	h3	0	sent=0/0	recv=0/2" "its success rate stays 0" || return 1
    assert_contains "$samples" "iperf_coverage	h3	0	of=2" "and so does its coverage" || return 1
    assert_contains "$samples" "iperf_state	h1	TESTED" "a host that ran is still TESTED" || return 1
    assert_contains "$err" "exported as iperf_state=NO-DATA: h3" "stderr names it" || return 1
}

test_export_overlay_keeps_a_host_whose_own_tests_all_failed_tested() {
    write_down_host_csv
    # h4 ran its tests, and every one of them failed: it answered, so it is
    # TESTED, and its 0% success rate says the rest.
    printf '%s\n' "20260101120000,h4,h1,NO_SUMMARY,TCP,10,1,,,,,,,,h4,h1,h4_to_h1.log,no summary line,1767268800" \
        >> "$(RUN_DIR)/iperf_results.csv"
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    assert_contains "$samples" "iperf_state	h4	TESTED" "a host whose own tests all failed stays TESTED" || return 1
    assert_contains "$samples" "iperf_ok_pct	h4	0	sent=0/1	recv=0/0" "with 0% success" || return 1
}

test_export_overlay_scales_absolutely_against_a_line_rate() {
    write_csvs
    local samples meta
    samples="$(bash "$ORCH" export-overlay --overlay-out - --overlay-line-rate 10000 2>/dev/null)"
    meta="$(printf '%s\n' "$samples" | grep '^!test')"
    # Without a line rate the viewer fits its colour ramp to whatever the run
    # produced, so a floor running uniformly at half speed still paints
    # green. A known line rate makes the throughput overlays absolute...
    assert_contains "$meta" "iperf_mbps_out" "throughput overlay is declared" || return 1
    local out_meta
    out_meta=$(printf '%s\n' "$meta" | awk -F'\t' '$2=="iperf_mbps_out"')
    assert_contains "$out_meta" "min=0	max=10000" "throughput is scaled to line rate" || return 1
    out_meta=$(printf '%s\n' "$meta" | awk -F'\t' '$2=="iperf_mbps_duplex"')
    assert_contains "$out_meta" "max=20000" "duplex is scaled to both directions" || return 1
    # ...and adds the utilisation overlay: 1000 of 10000 Mb/s is 10%.
    assert_contains "$(printf '%s\n' "$samples" | samples_of)" "iperf_line_util	hostA	10	peer=hostB" \
        "utilisation against the line rate" || return 1
    # Absent by default: an unknown line rate must not be guessed at.
    assert_not_contains "$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null)" \
        "iperf_line_util" "no utilisation overlay without a line rate" || return 1
}

test_export_overlay_totals_the_data_carried() {
    write_csvs
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    # Bytes add over time in a way rates do not, so this total is exact in
    # every mode. hostA carried 1.25 + 1.1 + 1.0 GB across its three flows.
    assert_contains "$samples" "iperf_gbytes	hostA	3.35	flows=3" "total data carried" || return 1
}

# Ideas taken from matrix_orchestrator's `mx export`, which writes into the
# same results file: the two tools should answer the same questions the same
# way where their data allows it.

test_export_overlay_measures_coverage_against_the_planned_peers() {
    write_csvs
    write_server_list hostA hostB hostC >/dev/null
    local samples
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    # A raw peer count says 2; the readable form is what fraction of the
    # peers this host was meant to reach it actually did. Full mesh of three
    # hosts, so each was meant to reach two.
    assert_contains "$samples" "iperf_coverage	hostA	100	of=2" "a host that reached everyone" || return 1
    assert_contains "$samples" "iperf_coverage	hostB	50	of=2" "and one that reached half" || return 1
    assert_contains "$samples" "iperf_tests	hostA	4" "sample count is confidence" || return 1
}

test_export_overlay_measures_a_pair_grid_against_its_own_plan() {
    write_csvs
    # A partial mesh: hostC only ever exchanges with hostA. Coverage must be
    # judged against that plan, or every grid run reads as incomplete.
    local grid="$TEST_TMPDIR/grid.csv"
    {
        echo 'src\dst,hostA,hostB,hostC'
        echo 'hostA,,x,x'
        echo 'hostB,x,,'
        echo 'hostC,x,,'
    } > "$grid"
    IPERF_SERVERS="$grid" bash "$ORCH" export-overlay --overlay-out - >"$TEST_TMPDIR/out" 2>/dev/null
    local samples; samples="$(samples_of < "$TEST_TMPDIR/out")"
    assert_contains "$samples" "iperf_coverage	hostC	100	of=1" "a grid host reaching its only peer is complete" || return 1
    assert_contains "$samples" "iperf_coverage	hostA	100	of=2" "and a two-peer host with both" || return 1
}

test_export_overlay_scores_against_the_requested_rate() {
    write_csvs
    local samples
    # iperf2 was told to aim at 2g (2000 Mb/s) per stream; 1000 Mb/s of that
    # is half.
    samples="$(IPERF_BANDWIDTH=2g bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    assert_contains "$samples" "iperf_achieved	hostA	50	peer=hostB" "half of what was asked for" || return 1
    # Absent when nothing was asked for: there is no target to score against.
    assert_not_contains "$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null)" \
        "iperf_achieved" "no target, no overlay" || return 1
}

# The fixture's A->B direction measured 1000 Mb/s. iperf2 reads the -b
# suffix by case -- k/m/g are 10^3/10^6/10^9, K/M/G are 2^10/2^20/2^30 -- so
# `-b 1000M` aimed at 1048.576 Mb/s, and 1000 Mb/s arriving is 95.37% of it.
# Reading 1000M as 1000 Mb/s scored every direction ~105% of what iperf2 was
# really doing (measured with iperf 2.1.9: -b 1000M sends 1044.5 Mb/s,
# -b 1000m 998.6).
achieved_a_to_b() {
    IPERF_BANDWIDTH="$1" bash "$ORCH" export-overlay --overlay-out - 2>/dev/null \
        | samples_of \
        | awk -F'\t' '$1=="iperf_achieved" && $2=="hostA" && $4=="peer=hostB" {print $3}'
}

test_export_overlay_reads_the_rate_suffix_the_way_iperf2_does() {
    write_csvs
    assert_eq "100"   "$(achieved_a_to_b 1000m)"    "1000m is 10^9 bit/s" || return 1
    assert_eq "95.37" "$(achieved_a_to_b 1000M)"    "1000M is 1000 x 2^20 = 1048.576 Mb/s" || return 1
    assert_eq "100"   "$(achieved_a_to_b 1g)"       "1g is 10^9 bit/s" || return 1
    assert_eq "93.13" "$(achieved_a_to_b 1G)"       "1G is 2^30 = 1073.74 Mb/s" || return 1
    assert_eq "100"   "$(achieved_a_to_b 1000000k)" "1000000k is 10^9 bit/s" || return 1
    assert_eq "97.66" "$(achieved_a_to_b 1000000K)" "1000000K is 1000000 x 2^10 = 1024 Mb/s" || return 1
    assert_eq "100"   "$(achieved_a_to_b 1000000000)" "a bare number is bit/s" || return 1
    # Not a plain rate: no target to score against, so no overlay rather
    # than a wrong one.
    assert_eq "" "$(achieved_a_to_b 10000pps)" "a pps rate is not scored" || return 1
}

test_export_overlay_reads_the_plan_bandwidth_the_way_iperf2_does() {
    write_csvs
    # The path the bug was found on: a generated plan carrying 1000M.
    local plan="$TEST_TMPDIR/plan.conf"
    printf '# bandwidth=1000M\nhostA\nhostB\nhostC\n' > "$plan"
    local out samples
    out="$(env -u IPERF_SERVERS bash "$ORCH" --plan "$plan" export-overlay --overlay-out - 2>/dev/null)"
    samples="$(printf '%s\n' "$out" | samples_of)"
    assert_contains "$samples" "iperf_achieved	hostA	95.37	peer=hostB" \
        "a plan's 1000M is scored against 1048.576 Mb/s" || return 1
    # The header names the rate it scored against, in decimal Mb/s.
    assert_contains "$out" "# -b target 1000M = 1048.58 Mb/s per stream" \
        "the header says what 1000M meant" || return 1
}

# The rate is the run's: the -b each test asked for, as parse-csv read it
# from the test log into the CSV's bandwidth column. An export made later,
# with no --bandwidth of its own, still has iperf_achieved.
test_export_overlay_scores_a_real_run_against_its_own_rate() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
    PATH="$FAKE_BIN:$PATH" run_orch --start-delay 0 --duration 10 --bandwidth 2g run-tests
    assert_status 0 "$RUN_RC" "run-tests --bandwidth 2g should succeed" || { echo "$RUN_OUT" >&2; return 1; }
    PATH="$FAKE_BIN:$PATH" run_orch collect-results
    assert_status 0 "$RUN_RC" "collect-results should succeed" || { echo "$RUN_OUT" >&2; return 1; }
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv should succeed" || { echo "$RUN_OUT" >&2; return 1; }
    local out samples
    out="$(env -u IPERF_BANDWIDTH bash "$ORCH" export-overlay --overlay-out - 2>/dev/null)"
    samples="$(printf '%s\n' "$out" | samples_of)"
    # The sandbox iperf reports 1000 Mb/s: half of the 2g each test asked for.
    assert_contains "$samples" "iperf_achieved	h1	50	peer=h2" "scored against the run's 2g" || return 1
    assert_contains "$samples" "iperf_achieved	h2	50	peer=h1" "both directions" || return 1
    assert_contains "$out" "# -b target 2g = 2000 Mb/s per stream" "the header names the run's rate" || return 1
}

test_export_overlay_keeps_the_runs_rate_over_its_own_bandwidth() {
    write_csvs
    # The same rows, each recording the 2g rate its test asked for.
    local csv; csv="$(RUN_DIR)/iperf_results.csv"
    sed -i -e '1s/$/,bandwidth/' -e '2,$s/$/,2g/' "$csv"
    local out err
    out="$(IPERF_BANDWIDTH=1g bash "$ORCH" export-overlay --overlay-out - 2>"$TEST_TMPDIR/err")"
    err="$(cat "$TEST_TMPDIR/err")"
    # 1000 Mb/s of 2g is 50%; of the export's own 1g it would be 100%.
    assert_contains "$(printf '%s\n' "$out" | samples_of)" "iperf_achieved	hostA	50	peer=hostB" \
        "scored against the run's 2g, not the export's 1g" || return 1
    assert_contains "$out" "# -b target 2g = 2000 Mb/s per stream" "the header names the run's rate" || return 1
    assert_contains "$err" "--bandwidth 1g is not the -b this run asked iperf2 for (2g)" \
        "and stderr says the two differ" || return 1
    # A run that asked for no rate has no iperf_achieved, whatever the
    # export's --bandwidth says -- and stderr says why.
    sed -i -e '2,$s/,2g$/,/' "$csv"
    out="$(IPERF_BANDWIDTH=1g bash "$ORCH" export-overlay --overlay-out - 2>"$TEST_TMPDIR/err")"
    assert_not_contains "$out" "iperf_achieved" "no -b in the run, no iperf_achieved" || return 1
    assert_not_contains "$out" "# -b target" "and no target in the header" || return 1
    assert_contains "$(cat "$TEST_TMPDIR/err")" "the run recorded no -b rate" "stderr says so" || return 1
}

test_export_overlay_scores_the_rate_against_every_stream() {
    local run_dir; run_dir="$(RUN_DIR)"
    mkdir -p "$run_dir"
    ln -sfn "$IPERF_RUN_ID" "$RESULTS_BASE/latest"
    # One -P 4 test: the row is iperf2's SUM over four streams, and -b caps
    # each stream, so `-b 250m` asked for 1000 Mb/s in all.
    cat > "$run_dir/iperf_results.csv" <<'CSV'
timestamp,source,target,status,protocol,duration_s,parallel_streams,bind_iface,bind_ip,bytes_transferred,bps,mbps,src_port,dst_port,pair_a,pair_b,filename,error,test_start
20260101120000,hostA,hostB,OK,TCP,10,4,,,1250000000,1000000000,1000.0,-1,5001,hostA,hostB,a_to_b.log,,1767268800
CSV
    local samples
    samples="$(IPERF_BANDWIDTH=250m bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    assert_contains "$samples" "iperf_achieved	hostA	100	peer=hostB" \
        "four streams at 250m each is 1000 Mb/s asked for, not 250" || return 1
}

test_export_overlay_namespaces_two_runs_for_comparison() {
    write_csvs
    local before after
    before="$(bash "$ORCH" export-overlay --overlay-out - --overlay-test-prefix before_ \
        --overlay-run baseline 2>/dev/null)"
    after="$(bash "$ORCH" export-overlay --overlay-out - --overlay-test-prefix after_ 2>/dev/null)"
    # Two runs in one file as different overlays, so the viewer can show them
    # side by side instead of averaging them into each other.
    assert_contains "$before" "!test	before_mbps_out" "the first run's overlays are its own" || return 1
    assert_contains "$after" "!test	after_mbps_out" "and so are the second's" || return 1
    assert_contains "$before" "run=baseline" "--overlay-run labels the samples" || return 1
    # A label that would break a results line is refused, not written.
    run_orch export-overlay --overlay-run 'two words'
    assert_status 2 "$RUN_RC" "a label with whitespace is refused (at startup, IO-037)" || return 1
}

# Checked at startup now (IO-037); ordinary values still export as before.
test_export_overlay_still_takes_a_window_and_a_line_rate() {
    write_csvs
    run_orch export-overlay --overlay-out "$TEST_TMPDIR/w.tsv" --overlay-window 600
    assert_status 0 "$RUN_RC" "--overlay-window 600: $RUN_OUT" || return 1
    assert_contains "$(cat "$TEST_TMPDIR/w.tsv")" "iperf_mbps_out	hostA	1000	peer=hostB" || return 1
    run_orch export-overlay --overlay-out "$TEST_TMPDIR/l.tsv" --overlay-line-rate 25000
    assert_status 0 "$RUN_RC" "--overlay-line-rate 25000: $RUN_OUT" || return 1
    assert_contains "$(cat "$TEST_TMPDIR/l.tsv")" "iperf_line_util	hostA	4	peer=hostB" || return 1
}

test_export_overlay_window_keeps_only_recent_tests() {
    write_rolling_csv
    local all recent
    all=$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of | grep -c '^iperf_mbps_out' || true)
    # The three probes are 20s apart; a 25s window keeps the last two.
    recent=$(bash "$ORCH" export-overlay --overlay-out - --overlay-window 25 2>/dev/null \
        | samples_of | grep -c '^iperf_mbps_out' || true)
    assert_eq "3" "$all" "the whole run by default" || return 1
    assert_eq "2" "$recent" "--overlay-window keeps the last 25 seconds" || return 1
    assert_contains "$(bash "$ORCH" export-overlay --overlay-out - --overlay-window 25 2>/dev/null)" \
        "window: the last 25s" "and the header says so" || return 1
}

# IO-049: a failed test's row now carries its log's test_start, so the
# window leaves out an old failure as it does an old measurement. Before,
# the row had no start, the window kept it, and every refused probe of a
# long run counted against a host's last N seconds.
test_export_overlay_window_leaves_out_old_failures() {
    local run_dir; run_dir="$(RUN_DIR)"
    mkdir -p "$run_dir"
    cat > "$run_dir/iperf_test_hostA_to_hostB_1_${IPERF_RUN_ID}.log" <<EOF
# pair_a=hostA pair_b=hostB conn_ip=hostB run_id=${IPERF_RUN_ID} duration=10 port=5001 parallel=1 full_duplex=0 bind_iface= bind_ip= test_start=1767272400
20260101130000.000,10.0.0.1,54321,10.0.0.2,5001,3,0.0-10.0,1250000000,1000000000
EOF
    cat > "$run_dir/iperf_test_hostB_to_hostA_2_${IPERF_RUN_ID}.log" <<EOF
# pair_a=hostB pair_b=hostA conn_ip=hostA run_id=${IPERF_RUN_ID} duration=10 port=5001 parallel=1 full_duplex=0 bind_iface= bind_ip= test_start=1767268800
# cmd: iperf -c hostA -p 5001 -t 10 -P 1 -y C
connect failed: Connection refused
# exit_status: 1
EOF
    run_orch parse-csv
    assert_status 0 "$RUN_RC" "parse-csv: $RUN_OUT" || return 1
    local whole windowed
    whole=$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)
    assert_contains "$whole" "iperf_status	hostB	FAIL" "the whole run has the refusal" || return 1
    windowed=$(bash "$ORCH" export-overlay --overlay-out - --overlay-window 60 2>/dev/null | samples_of)
    assert_contains "$windowed" "iperf_status	hostA	OK" "the window keeps the recent test" || return 1
    assert_not_contains "$windowed" "iperf_status	hostB	FAIL" \
        "a refusal an hour before the window is left out" || return 1
}

test_export_overlay_writes_numbers_a_person_can_grep() {
    write_csvs
    local samples exponents
    samples="$(bash "$ORCH" export-overlay --overlay-out - 2>/dev/null | samples_of)"
    # %g would render a large aggregate as 1.163e+06: correct, and unreadable
    # in a file people grep. matrix_orchestrator's export settled this rule.
    exponents=$(printf '%s\n' "$samples" | awk -F'\t' '{print $3}' | grep -c 'e+' || true)
    assert_eq "0" "$exponents" "no scientific notation in the values" || return 1
}

run_test test_export_overlay_writes_the_run_directory_file
run_test test_export_overlay_writes_stdout_without_log_noise
run_test test_export_overlay_never_invents_zero_for_a_failed_direction
run_test test_export_overlay_scores_each_direction_against_the_run_median
run_test test_export_overlay_scores_what_a_host_receives_against_the_run_median
run_test test_export_overlay_measures_pair_asymmetry_both_ways
run_test test_export_overlay_reports_how_much_of_each_host_measured
run_test test_export_overlay_totals_the_duplex_load_per_host
run_test test_export_overlay_never_sums_repeated_probes
run_test test_export_overlay_omits_duplex_it_cannot_know
run_test test_export_overlay_colours_failures_by_kind
run_test test_export_overlay_records_the_bound_interface
run_test test_export_overlay_shows_hosts_that_never_reported
run_test test_export_overlay_marks_a_host_that_never_answered_no_data
run_test test_export_overlay_keeps_a_host_whose_own_tests_all_failed_tested
run_test test_export_overlay_scales_absolutely_against_a_line_rate
run_test test_export_overlay_still_takes_a_window_and_a_line_rate
run_test test_export_overlay_totals_the_data_carried
run_test test_export_overlay_measures_coverage_against_the_planned_peers
run_test test_export_overlay_measures_a_pair_grid_against_its_own_plan
run_test test_export_overlay_scores_against_the_requested_rate
run_test test_export_overlay_reads_the_rate_suffix_the_way_iperf2_does
run_test test_export_overlay_reads_the_plan_bandwidth_the_way_iperf2_does
run_test test_export_overlay_scores_the_rate_against_every_stream
run_test test_export_overlay_scores_a_real_run_against_its_own_rate
run_test test_export_overlay_keeps_the_runs_rate_over_its_own_bandwidth
run_test test_export_overlay_namespaces_two_runs_for_comparison
run_test test_export_overlay_window_keeps_only_recent_tests
run_test test_export_overlay_window_leaves_out_old_failures
run_test test_export_overlay_writes_numbers_a_person_can_grep
run_test test_export_overlay_keeps_the_cpu_detail_the_csv_carries
run_test test_export_overlay_metadata_pins_percentages_to_a_real_scale
run_test test_export_overlay_header_records_the_run_shape
run_test test_export_overlay_reduce_collapses_to_one_sample_per_host
run_test test_export_overlay_maps_and_prefixes_targets
run_test test_export_overlay_writes_ndjson
run_test test_export_overlay_ndjson_is_json_on_every_line
run_test test_export_overlay_appends_instead_of_replacing
run_test test_export_overlay_no_meta_omits_the_test_lines
run_test test_export_overlay_rejects_an_unknown_format
run_test test_export_overlay_dies_without_a_results_csv
run_test test_export_overlay_reads_a_csv_without_a_status_column
run_test test_process_exports_the_overlay_only_when_asked

report_tests
