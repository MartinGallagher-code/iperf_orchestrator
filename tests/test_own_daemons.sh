#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# The tool stops only the iperf daemons it started, and checks that the ones
# it starts are listening (shared_tools IO-006; the owner chose: no fallback
# to the pattern).
#
# Before 2.13.0 stop-servers (and stop, clean, Ctrl-C) ran
# `pkill -f '^iperf -p PORT '`, which killed an operator's own daemon on the
# port too; start-servers ran `iperf -s -D`, which detaches before it binds,
# so a taken port "started" and exited 0; check-servers said RUNNING for any
# iperf at all; and a host without `ip` was told its --server-bind pattern
# matched nothing.
#
# Most tests use the sandbox (test_helper.bash), whose iperf stand-in keeps a
# per-host registry of daemons and stays up as a real process, and whose
# `ss` lists that registry. The last two run each host's commands on this
# machine with a stand-in iperf that really listens (python3), so the `ss`
# and /proc checks are tested against real sockets.
#
# OWN_ONLY=<test name> runs just that test (the mutation file,
# test_own_daemons_mutations.sh, uses it).

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

orch() { PATH="$FAKE_BIN:$PATH" run_orch "$@"; }

sandbox_two_hosts() {
    install_sandbox_ssh
    write_server_list h1 h2 >/dev/null
}

registry() { cat "$SANDBOX_ROOT/daemons/$1" 2>/dev/null; }
pidfile() { printf '%s/iperf_daemon_%s_%s.pid' "$REMOTE_DIR" "$1" "${2:-5001}"; }
# A pid is up while its command line is still a stand-in iperf (a zombie's
# is empty).
is_up() { case "$(proc_args "$1")" in *iperf*) return 0 ;; esac; return 1; }

test_stop_leaves_an_operators_daemon_on_the_same_port() {
    sandbox_two_hosts
    local cmd
    for cmd in stop-servers stop "clean --yes"; do
        : > "$SANDBOX_ROOT/daemons/h1"; : > "$SANDBOX_ROOT/daemons/h2"
        sandbox_foreign_daemon h1 25101
        orch --port 25101 start-servers
        [ -n "$(registry h2)" ] || { echo "h2's own daemon did not start: $RUN_OUT" >&2; return 1; }
        # shellcheck disable=SC2086
        orch --port 25101 $cmd
        assert_contains "$(registry h1)" "iperf -p 25101 -s -D" "$cmd: the operator's daemon on h1 must survive" || return 1
        assert_eq "" "$(registry h2)" "$cmd: h2's daemon, the tool's own, is stopped" || return 1
    done
}

test_start_servers_fails_when_the_port_is_taken() {
    sandbox_two_hosts
    sandbox_foreign_daemon h1 5001
    orch start-servers
    assert_status 1 "$RUN_RC" "start-servers with h1's port taken: $RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "h1: iperf -s is not listening on port 5001 (its log: listener bind failed: Address already in use)" || return 1
    # A taken port still gets the advice about it (IO-021).
    assert_contains "$RUN_OUT" "If the port is taken, stop what holds it or pick another --port" || return 1
    assert_contains "$RUN_OUT" "stop it by hand (pkill -f '^iperf -p 5001 ')" || return 1
    assert_contains "$RUN_OUT" "start-servers: 1 failure(s) (h1)" || return 1
    [ ! -e "$(pidfile h1)" ] || { echo "h1 kept a pid file for a daemon that never listened" >&2; return 1; }
    [ -s "$(pidfile h2)" ] || { echo "h2 should have started and recorded its daemon" >&2; return 1; }
}

# A host with no iperf, or with iperf3 under its name, is told so; any other
# failure quotes the daemon's log and names it. None of them gets the advice
# about a taken port, or the pkill line (IO-021).
test_start_servers_says_what_is_wrong_with_iperf() {
    sandbox_two_hosts
    local err
    rm -f "$SANDBOX_BIN/iperf"
    SANDBOX_HOST_PATH=$(path_without iperf)
    export SANDBOX_HOST_PATH
    orch start-servers
    assert_status 1 "$RUN_RC" "start-servers with no iperf: $RUN_OUT" || return 1
    err=$(printf '%s\n' "$RUN_OUT" | grep 'ERROR: h1: ')
    assert_contains "$err" "h1: iperf2 is not installed (no iperf command on this host's PATH)" "$RUN_OUT" || return 1
    assert_not_contains "$err" "If the port is taken" || return 1
    assert_not_contains "$err" "pkill" || return 1
    unset SANDBOX_HOST_PATH
    # iperf3 under iperf's name.
    printf '#!/bin/sh\ncase "$*" in *-v*) echo "iperf 3.9 (cJSON 1.7.13)" ;; *) echo "iperf3: parameter error" >&2; exit 1 ;; esac\n' > "$SANDBOX_BIN/iperf"
    chmod +x "$SANDBOX_BIN/iperf"
    orch start-servers
    err=$(printf '%s\n' "$RUN_OUT" | grep 'ERROR: h1: ')
    assert_contains "$err" "h1: the iperf on this host is iperf3, not iperf2 (iperf -v: iperf 3.9 (cJSON 1.7.13))" "$RUN_OUT" || return 1
    assert_not_contains "$err" "If the port is taken" || return 1
    # An iperf2 whose daemon fails for another reason.
    printf '#!/bin/sh\ncase "$*" in *-v*) echo "iperf version 2.1.9 (sandbox) pthreads" >&2 ;; *) echo "listener: something else went wrong" >&2; exit 1 ;; esac\n' > "$SANDBOX_BIN/iperf"
    orch start-servers
    err=$(printf '%s\n' "$RUN_OUT" | grep 'ERROR: h1: ')
    assert_contains "$err" "h1: iperf -s is not listening on port 5001 (its log: listener: something else went wrong); the daemon's log on the host is $REMOTE_DIR/iperf_daemon_h1_5001.log" "$RUN_OUT" || return 1
    assert_not_contains "$err" "If the port is taken" || return 1
    assert_not_contains "$err" "pkill" || return 1
}

test_check_servers_reports_only_its_daemon_on_its_port() {
    sandbox_two_hosts
    sandbox_foreign_daemon h1 5001
    orch --port 5002 start-servers
    assert_status 0 "$RUN_RC" "start-servers on 5002: $RUN_OUT" || return 1
    orch check-servers
    assert_eq 2 "$(printf '%s\n' "$RUN_OUT" | grep -c STOPPED)" "on 5001: an operator's daemon and ours on 5002 are not it: $RUN_OUT" || return 1
    orch --port 5002 check-servers
    assert_eq 2 "$(printf '%s\n' "$RUN_OUT" | grep -cE 'RUNNING +pid [0-9]+: .*iperf -p 5002 -s$')" "on 5002: $RUN_OUT" || return 1
}

# A host ssh cannot reach was not asked: it is UNREACHABLE, never STOPPED,
# even while its daemon runs (IO-019), and so is it in the Daemons table of
# status.
test_check_servers_says_unreachable_not_stopped() {
    sandbox_two_hosts
    orch start-servers
    assert_status 0 "$RUN_RC" "start-servers: $RUN_OUT" || return 1
    echo h2 > "$FAKE_BIN/unreachable"
    orch check-servers
    assert_contains "$(printf '%s\n' "$RUN_OUT" | grep '^h1 ')" "RUNNING" "h1: $RUN_OUT" || return 1
    assert_contains "$(printf '%s\n' "$RUN_OUT" | grep '^h2 ')" "UNREACHABLE" "h2, whose daemon still runs: $RUN_OUT" || return 1
    assert_not_contains "$RUN_OUT" "STOPPED" || return 1
    orch status
    local daemons; daemons=$(printf '%s\n' "$RUN_OUT" | sed -n '/^Daemons:/,/^$/p')
    assert_contains "$(printf '%s\n' "$daemons" | grep '^  h1 ')" "RUNNING" "status: $RUN_OUT" || return 1
    assert_contains "$(printf '%s\n' "$daemons" | grep '^  h2 ')" "UNREACHABLE" "status: $RUN_OUT" || return 1
}

test_start_servers_records_and_stop_servers_stops_its_daemon() {
    sandbox_two_hosts
    orch start-servers
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    local pid
    pid=$(cat "$(pidfile h1)" 2>/dev/null)
    assert_contains "$RUN_OUT" "h1: the iperf daemon is listening on port 5001 (pid $pid)" || return 1
    is_up "$pid" || { echo "pid $pid from the pid file is not a running iperf" >&2; return 1; }
    orch stop-servers
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    ! is_up "$pid" || { echo "pid $pid is still running after stop-servers" >&2; return 1; }
    [ ! -e "$(pidfile h1)" ] || { echo "the pid file is still there" >&2; return 1; }
    assert_eq "" "$(registry h1)$(registry h2)" "no daemon left" || return 1
}

test_a_second_start_keeps_the_running_daemon() {
    sandbox_two_hosts
    orch start-servers
    local pid; pid=$(cat "$(pidfile h1)")
    orch start-servers
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "h1: the iperf daemon on port 5001 is already running (pid $pid)" || return 1
    assert_eq 1 "$(registry h1 | grep -c .)" "one daemon on h1" || return 1
}

# A pid file whose pid is now some other process of the same user is not
# trusted: that process is left alone and the file goes.
test_a_stale_pid_file_is_not_trusted() {
    sandbox_two_hosts
    mkdir -p -m 700 "$REMOTE_DIR"
    sleep 60 & local other=$!
    echo "$other" > "$(pidfile h1)"
    orch check-servers
    local line; line=$(printf '%s\n' "$RUN_OUT" | grep '^h1 ')
    orch stop-servers
    local rc=$RUN_RC alive=0
    kill -0 "$other" 2>/dev/null && alive=1
    kill "$other" 2>/dev/null
    assert_contains "$line" "STOPPED" "check-servers on a stale pid file" || return 1
    assert_status 0 "$rc" "stop-servers with a stale pid file" || return 1
    assert_eq 1 "$alive" "the process the stale pid file names must not be killed" || return 1
    [ ! -e "$(pidfile h1)" ] || { echo "the stale pid file should be removed" >&2; return 1; }
}

test_stop_works_without_pkill_and_pgrep() {
    sandbox_two_hosts
    orch start-servers
    rm -f "$SANDBOX_BIN/pkill" "$SANDBOX_BIN/pgrep"
    SANDBOX_HOST_PATH=$(path_without pkill pgrep)
    export SANDBOX_HOST_PATH
    orch stop-servers
    assert_status 0 "$RUN_RC" "$RUN_OUT" || return 1
    assert_eq "" "$(registry h1)$(registry h2)" "stop-servers without pkill must still stop the daemons" || return 1
}

test_a_missing_ip_is_named() {
    sandbox_two_hosts
    rm -f "$SANDBOX_BIN/ip"
    SANDBOX_HOST_PATH=$(path_without ip)
    export SANDBOX_HOST_PATH
    orch --server-bind eth0 start-servers
    assert_status 1 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "h1: --server-bind needs the 'ip' command, which is not on this host" || return 1
    assert_not_contains "$RUN_OUT" "no interface matched" || return 1
    orch --bind eth0 create-scripts
    assert_ne 0 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "--bind 'eth0' needs the 'ip' command, which is not on host(s): h1 h2" || return 1
}

# ---- --server-bind any (shared_tools IO-033) ---------------------------------

# sandbox_addr HOST IFACE: the address the sandbox's `ip` gives IFACE on HOST.
sandbox_addr() {
    SANDBOX_HOST="$1" "$SANDBOX_BIN/ip" -o -4 addr show \
        | awk -v i="$2" '$2 == i { split($4, a, "/"); print a[1] }'
}
# daemon_line HOST: HOST's line of the last check-servers.
daemon_line() { printf '%s\n' "$RUN_OUT" | grep "^$1 "; }

# Each host's daemon is up without -B, listening on every address.
daemons_have_no_b() {
    orch check-servers
    local h
    for h in h1 h2; do
        printf '%s\n' "$(daemon_line "$h")" | grep -qE "RUNNING +pid [0-9]+: .*iperf -p 5001 -s\$" || {
            echo "$1: $h's daemon should run as 'iperf -p 5001 -s': $RUN_OUT" >&2; return 1; }
    done
}

# With --bind set, --server-bind any starts the daemons with no -B; without
# it they still follow --bind. 2.13.2 had no way to keep them on every
# address: an empty --server-bind was filled in with --bind's pattern, and
# 'any' was matched as a pattern, which found no interface.
test_server_bind_any_starts_the_daemons_without_b() {
    sandbox_two_hosts
    orch --bind eth0 --server-bind any start-servers
    assert_status 0 "$RUN_RC" "--server-bind any: $RUN_OUT" || return 1
    daemons_have_no_b "--bind eth0 --server-bind any" || return 1
    # The clients still bind, and dial the peer's --bind address.
    orch --bind eth0 --server-bind any --start-delay 0 --duration 1 run-tests parallel
    assert_status 0 "$RUN_RC" "run-tests: $RUN_OUT" || return 1
    local argv1; argv1=$(awk -F'\t' '$1 == "h1" {print $2}' "$SANDBOX_ROOT/iperf_clients.log")
    assert_contains "$argv1" "-c $(sandbox_addr h2 eth0) " "h1 dials h2's eth0 address" || return 1
    assert_contains "$argv1" "-B $(sandbox_addr h1 eth0) " "h1 binds its own eth0 address" || return 1
    orch stop-servers
    # Without it, --server-bind follows --bind, as before.
    orch --bind eth0 start-servers
    assert_status 0 "$RUN_RC" "--bind eth0: $RUN_OUT" || return 1
    orch check-servers
    local h
    for h in h1 h2; do
        printf '%s\n' "$(daemon_line "$h")" | grep -qE "RUNNING +pid [0-9]+: .*iperf -p 5001 -B $(sandbox_addr "$h" eth0) -s\$" || {
            echo "--bind eth0: $h's daemon should be bound to its eth0 address: $RUN_OUT" >&2; return 1; }
    done
    orch stop-servers
}

# The same word as a plan key and as a variable.
test_server_bind_any_as_a_plan_key_and_a_variable() {
    sandbox_two_hosts
    printf '# bind=eth0 server_bind=any\n' > "$TEST_TMPDIR/any.conf"
    orch --plan "$TEST_TMPDIR/any.conf" start-servers
    assert_status 0 "$RUN_RC" "server_bind=any in the plan: $RUN_OUT" || return 1
    daemons_have_no_b "server_bind=any in the plan" || return 1
    orch stop-servers
    IPERF_SERVER_BIND=any orch --bind eth0 start-servers
    assert_status 0 "$RUN_RC" "IPERF_SERVER_BIND=any: $RUN_OUT" || return 1
    daemons_have_no_b "IPERF_SERVER_BIND=any" || return 1
    orch stop-servers
}

# ---- --server-bind with a pattern of its own (shared_tools IO-039) ------------

# client_argv HOST: what HOST's iperf clients ran, one line each.
client_argv() { awk -F'\t' -v h="$1" '$1 == h {print $2}' "$SANDBOX_ROOT/iperf_clients.log"; }

# Each client binds its source to its own --bind address and dials the
# peer's --server-bind address, where the peer's daemon listens. 2.13.2
# dialled the peer's --bind address, where no daemon listened, so every
# test of the run was refused.
test_clients_dial_the_server_bind_address() {
    sandbox_two_hosts
    orch --bind mlx5 --server-bind eth0 start-servers
    assert_status 0 "$RUN_RC" "start-servers: $RUN_OUT" || return 1
    orch check-servers
    assert_contains "$(daemon_line h2)" "iperf -p 5001 -B $(sandbox_addr h2 eth0) -s" "h2's daemon listens on its eth0 address" || return 1
    orch --bind mlx5 --server-bind eth0 --start-delay 0 run-tests parallel
    assert_status 0 "$RUN_RC" "run-tests: $RUN_OUT" || return 1
    local a b
    for a in h1 h2; do
        b=h2; [ "$a" = h2 ] && b=h1
        grep -F "\"$(sandbox_addr "$b" eth0)\"" "$RESULTS_BASE/$IPERF_RUN_ID/scripts/run_${a}_$IPERF_RUN_ID.sh" | grep -q '^TARGET_CONN_IPS=' || {
            echo "$a's run script should dial $b's eth0 address:" >&2
            grep '^TARGET_CONN_IPS=' "$RESULTS_BASE/$IPERF_RUN_ID/scripts/run_${a}_$IPERF_RUN_ID.sh" >&2; return 1; }
        assert_contains "$(client_argv "$a")" "-c $(sandbox_addr "$b" eth0) " "$a dials $b's eth0 address" || return 1
        assert_contains "$(client_argv "$a")" "-B $(sandbox_addr "$a" mlx5_0) " "$a binds its own mlx5_0 address" || return 1
    done
    # The test log's header records the addresses used.
    local hdr; hdr=$(head -n 1 "$REMOTE_DIR/iperf_test_h1_to_h2_$IPERF_RUN_ID.log")
    assert_contains "$hdr" "conn_ip=$(sandbox_addr h2 eth0) " "conn_ip= is the address dialled" || return 1
    assert_contains "$hdr" "bind_iface=mlx5_0 bind_ip=$(sandbox_addr h1 mlx5_0) " "the source binding" || return 1
    # ... and so does the pivot's "Source bindings".
    orch collect-results; orch parse-csv; orch make-pivot
    assert_contains "$(cat "$RESULTS_BASE/$IPERF_RUN_ID/iperf_pivot.txt")" "iface=mlx5_0 ip=$(sandbox_addr h1 mlx5_0)" "Source bindings" || return 1
    # Rolling dials the same addresses.
    : > "$SANDBOX_ROOT/iperf_clients.log"
    orch --bind mlx5 --server-bind eth0 --duration 1 --total-time 2 run-tests rolling
    assert_status 0 "$RUN_RC" "rolling: $RUN_OUT" || return 1
    assert_contains "$(client_argv h1)" "-c $(sandbox_addr h2 eth0) " "rolling: h1 dials h2's eth0 address" || return 1
    assert_contains "$(client_argv h1)" "-B $(sandbox_addr h1 mlx5_0) " "rolling: h1 binds its own mlx5_0 address" || return 1
    orch stop-servers
}

# Both patterns are checked on every host before any test: one that
# matches nothing on a host stops the run there, naming the host.
# A pattern is text, not a regular expression (IO-080): up to 3.6.3 the dot
# in m.x5 matched any character, and 10.97.0 an address such as 10.197.0.
test_a_bind_pattern_is_matched_as_it_stands() {
    sandbox_two_hosts
    local cmd
    for cmd in "run-tests parallel" "run-tests rolling"; do
        # shellcheck disable=SC2086
        orch --bind m.x5 --server-bind any --start-delay 0 --duration 1 --total-time 2 $cmd
        assert_ne 0 "$RUN_RC" "$cmd: m.x5 must not match mlx5_0: $RUN_OUT" || return 1
        assert_eq "" "$(cat "$SANDBOX_ROOT/iperf_clients.log" 2>/dev/null)" "$cmd: no test should have run" || return 1
    done
    orch --server-bind m.x5 start-servers
    assert_ne 0 "$RUN_RC" "start-servers: m.x5 must not match mlx5_0: $RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "no interface matched 'm.x5'" || return 1
    orch --server-bind 10.97.0. start-servers
    assert_status 0 "$RUN_RC" "an address still matches: $RUN_OUT" || return 1
}

# What the README says to do for an interface whose name holds the word any:
# more of the name, or part of its address. 'an[y]', which it used to give,
# is text too and matches nothing (IO-081).
test_an_interface_named_any_is_matched_as_the_readme_says() {
    sandbox_two_hosts
    mv "$SANDBOX_BIN/ip" "$SANDBOX_BIN/ip.all"
    cat > "$SANDBOX_BIN/ip" <<'SHIM'
#!/usr/bin/env bash
"$SANDBOX_BIN/ip.all" "$@" | sed 's/eth0/anycast0/g'
SHIM
    chmod +x "$SANDBOX_BIN/ip"
    orch --server-bind 'an[y]' start-servers
    assert_ne 0 "$RUN_RC" "'an[y]' matches nothing: $RUN_OUT" || return 1
    orch --server-bind anycast start-servers
    assert_status 0 "$RUN_RC" "more of the name: $RUN_OUT" || return 1
    orch check-servers
    assert_contains "$(daemon_line h1)" "-B $(sandbox_addr h1 anycast0) " "bound to anycast0" || return 1
    orch stop-servers
}

test_an_unmatched_server_bind_stops_the_run_before_any_test() {
    sandbox_two_hosts
    # h2 has no eth0.
    mv "$SANDBOX_BIN/ip" "$SANDBOX_BIN/ip.all"
    cat > "$SANDBOX_BIN/ip" <<'SHIM'
#!/usr/bin/env bash
if [ "${SANDBOX_HOST:-}" = h2 ]; then "$SANDBOX_BIN/ip.all" "$@" | grep -v ' eth0 '; else exec "$SANDBOX_BIN/ip.all" "$@"; fi
SHIM
    chmod +x "$SANDBOX_BIN/ip"
    local cmd
    # run --keep-going goes on past h2's failed start-servers to the run.
    for cmd in "run-tests parallel" "run-tests rolling" "run --keep-going"; do
        # shellcheck disable=SC2086
        orch --bind mlx5 --server-bind eth0 --start-delay 0 --duration 1 --total-time 2 $cmd
        assert_ne 0 "$RUN_RC" "$cmd: $RUN_OUT" || return 1
        assert_contains "$RUN_OUT" "--server-bind 'eth0': no interface matched on host(s): h2." "$cmd" || return 1
        assert_eq "" "$(cat "$SANDBOX_ROOT/iperf_clients.log")" "$cmd: no test should have run: $RUN_OUT" || return 1
    done
    # run stops sooner, at h2's start-servers. Its doctor comes first and
    # wants numpy and matplotlib: where they are missing (the Python 3.6
    # job), empty stand-ins on PYTHONPATH let it pass, and nothing else
    # imports them before start-servers stops the run.
    local pp="${PYTHONPATH:-}"
    if ! "${PYTHON_BIN:-python3}" -c 'import numpy, matplotlib' 2>/dev/null; then
        mkdir -p "$TEST_TMPDIR/pystubs/numpy" "$TEST_TMPDIR/pystubs/matplotlib"
        : > "$TEST_TMPDIR/pystubs/numpy/__init__.py"
        : > "$TEST_TMPDIR/pystubs/matplotlib/__init__.py"
        pp="$TEST_TMPDIR/pystubs${pp:+:$pp}"
    fi
    PYTHONPATH="$pp" orch --bind mlx5 --server-bind eth0 --start-delay 0 --duration 1 run
    assert_ne 0 "$RUN_RC" "run: $RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "ERROR: h2: --server-bind: no interface matched 'eth0'" "run" || return 1
    assert_eq "" "$(cat "$SANDBOX_ROOT/iperf_clients.log")" "run: no test should have run: $RUN_OUT" || return 1
    # The clients' own --bind pattern is checked as well.
    orch --bind eth0 --server-bind mlx5 --start-delay 0 run-tests parallel
    assert_ne 0 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "--bind 'eth0': no interface matched on host(s): h2." || return 1
    assert_eq "" "$(cat "$SANDBOX_ROOT/iperf_clients.log")" "no test should have run: $RUN_OUT" || return 1
    orch stop-servers
}

# cleanup would leave a running daemon with no pid file, which stop-servers
# could then never stop.
test_cleanup_keeps_a_running_daemons_pid_file() {
    sandbox_two_hosts
    orch start-servers
    orch cleanup --yes
    assert_status 1 "$RUN_RC" "$RUN_OUT" || return 1
    assert_contains "$RUN_OUT" "is still running; run stop-servers first (nothing removed)" || return 1
    [ -s "$(pidfile h1)" ] || { echo "cleanup removed a running daemon's pid file" >&2; return 1; }
    orch stop-servers
    orch cleanup --yes
    assert_status 0 "$RUN_RC" "cleanup after stop-servers: $RUN_OUT" || return 1
    [ ! -e "$REMOTE_DIR" ] || { echo "REMOTE_DIR should be gone" >&2; return 1; }
}

# ---- Real sockets ------------------------------------------------------------

# install_local_host [PATH]: ssh runs each command on this machine, under
# /bin/sh, with a stand-in iperf that really listens first on its PATH (then
# PATH, or the one given). The stand-in binds 127.0.0.1:PORT, or logs what
# iperf 2.1.9 logs when the port is taken and lingers, as it does.
install_local_host() {
    mkdir -p "$TEST_TMPDIR/hostbin"
    cat > "$TEST_TMPDIR/hostbin/iperf" <<'PY'
#!/usr/bin/env python3
import signal, socket, sys, time
a = sys.argv[1:]
port = int(a[a.index("-p") + 1])
s = socket.socket()
try:
    s.bind(("127.0.0.1", port))
    s.listen(5)
except OSError:
    print("listener bind failed: Address already in use", flush=True)
    time.sleep(2)
    sys.exit(0)
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
end = time.time() + 120
while time.time() < end:
    time.sleep(0.2)
PY
    chmod +x "$TEST_TMPDIR/hostbin/iperf"
    cat > "$FAKE_BIN/ssh" <<EOF
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do case "\$1" in --) shift; shift; break ;; -o) shift 2 ;; *) shift ;; esac; done
printf 'ssh\t%s\n' "\$*" >> "$FAKE_BIN/calls.log"
PATH="$TEST_TMPDIR/hostbin:${1:-\$PATH}" exec /bin/sh -c "\$*"
EOF
    chmod +x "$FAKE_BIN/ssh"
    write_server_list localhost >/dev/null
}

# free_port: a port free right now, whose hex form has a letter in it, so
# that the /proc check is shown reading /proc/net/tcp's upper-case hex.
free_port() {
    python3 -c '
import socket
while True:
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close()
    if any(c in "ABCDEF" for c in "%04X" % p):
        print(p); break'
}

# listener PORT: a program that is not iperf holding PORT; prints its pid.
listener() {
    python3 -c 'import socket, sys, time; s = socket.socket(); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(1); time.sleep(60)' "$1" \
        >/dev/null 2>&1 &
    echo $!
}

# The same checks with whatever the host has to look with.
real_socket_checks() {
    local p q pid other
    p=$(free_port); q=$(free_port)
    orch --port "$p" start-servers
    assert_status 0 "$RUN_RC" "start-servers on a free port: $RUN_OUT" || return 1
    pid=$(cat "$REMOTE_DIR/iperf_daemon_localhost_$p.pid")
    assert_contains "$RUN_OUT" "listening on port $p (pid $pid)" || return 1
    orch --port "$p" stop-servers
    ! is_up "$pid" || { echo "the daemon is still up after stop-servers" >&2; return 1; }
    other=$(listener "$q")
    sleep 0.5
    orch --port "$q" start-servers
    local rc=$RUN_RC out=$RUN_OUT
    kill "$other" 2>/dev/null
    assert_status 1 "$rc" "start-servers on a port another program holds: $out" || return 1
    assert_contains "$out" "not listening on port $q (its log: listener bind failed: Address already in use)" || return 1
}

test_listening_is_checked_with_ss_on_real_sockets() {
    command -v ss >/dev/null 2>&1 || { echo "(no ss: skipped)"; return 0; }
    install_local_host
    real_socket_checks
}

test_listening_is_checked_through_proc_without_ss() {
    [ -r /proc/net/tcp ] || { echo "(no /proc: skipped)"; return 0; }
    # No ss on the host's PATH, so the /proc check is the one that runs.
    install_local_host "$(path_without ss)"
    real_socket_checks
}

# A plan made with --allow-shared-remote-dir carries the permission as
# allow_shared_remote_dir=1 (shared_tools IO-029), so start-servers and
# stop-servers need no flag on a group-writable REMOTE_DIR. On 2.13.2 gen
# wrote no key, every later command refused the directory, and a
# stop-servers without the flag left the daemon running.
test_a_plan_carries_allow_shared_remote_dir() {
    sandbox_two_hosts
    mkdir -p "$REMOTE_DIR" && chmod 0775 "$REMOTE_DIR"
    local plan="$TEST_TMPDIR/shared.conf"
    orch --plan "$plan" --allow-shared-remote-dir gen
    assert_status 0 "$RUN_RC" "gen: $RUN_OUT" || return 1
    assert_contains "$(cat "$plan")" "allow_shared_remote_dir=1" || return 1
    orch --plan "$plan" start-servers
    assert_status 0 "$RUN_RC" "start-servers with no flag: $RUN_OUT" || return 1
    [ -n "$(registry h1)" ] && [ -n "$(registry h2)" ] || { echo "the daemons did not start: $RUN_OUT" >&2; return 1; }
    orch --plan "$plan" stop-servers
    assert_status 0 "$RUN_RC" "stop-servers with no flag: $RUN_OUT" || return 1
    assert_eq "" "$(registry h1)$(registry h2)" "the daemons are stopped" || return 1
}

OWN_TESTS=(
    test_stop_leaves_an_operators_daemon_on_the_same_port
    test_start_servers_fails_when_the_port_is_taken
    test_start_servers_says_what_is_wrong_with_iperf
    test_check_servers_reports_only_its_daemon_on_its_port
    test_check_servers_says_unreachable_not_stopped
    test_start_servers_records_and_stop_servers_stops_its_daemon
    test_a_second_start_keeps_the_running_daemon
    test_a_stale_pid_file_is_not_trusted
    test_stop_works_without_pkill_and_pgrep
    test_a_missing_ip_is_named
    test_server_bind_any_starts_the_daemons_without_b
    test_server_bind_any_as_a_plan_key_and_a_variable
    test_clients_dial_the_server_bind_address
    test_a_bind_pattern_is_matched_as_it_stands
    test_an_interface_named_any_is_matched_as_the_readme_says
    test_an_unmatched_server_bind_stops_the_run_before_any_test
    test_cleanup_keeps_a_running_daemons_pid_file
    test_listening_is_checked_with_ss_on_real_sockets
    test_listening_is_checked_through_proc_without_ss
    test_a_plan_carries_allow_shared_remote_dir
)
for t in "${OWN_TESTS[@]}"; do
    [ -n "${OWN_ONLY:-}" ] && [ "$t" != "$OWN_ONLY" ] && continue
    run_test "$t"
done

report_tests
