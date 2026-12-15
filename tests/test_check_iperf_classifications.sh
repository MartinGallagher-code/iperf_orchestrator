#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

# Tests for cmd_check_iperf's classification logic. The worker asks the
# host for `command -v iperf`, then probes `iperf -v` and grep's the
# output for "iperf version 2". Possible outcomes:
#   INSTALLED      - matches "iperf version 2"
#   WRONG_VERSION  - some other iperf binary (e.g. iperf3 symlink)
#   MISSING        - no `iperf` on the host's PATH
#   UNREACHABLE    - ssh itself failed (exit 255), so nothing was asked
# Plus a separate `mpstat` probe (mpstat=? for a host not reached).

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=test_helper.bash
source "$DIR/test_helper.bash"

# Smart shim: each host gets its own response file under $FAKE_BIN.
install_classifying_ssh() {
    cat > "$FAKE_BIN/ssh" <<'SHIM'
#!/usr/bin/env bash
set -u
LOG="${FAKE_SSH_LOG:-$(dirname "$0")/calls.log}"
target=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) shift; [ $# -gt 0 ] && shift ;;
        -[a-zA-Z]) shift ;;
        *@*) target="$1"; shift; break ;;
        *) shift ;;
    esac
done
remote_cmd="$*"
host="${target#*@}"
printf 'ssh\t%s\t%s\n' "$host" "$remote_cmd" >> "$LOG"

case "$remote_cmd" in
    *"iperf -v"*)
        # The probe runs as the host's shell would run it, with an `iperf`
        # that prints this host's response file (on stderr, as iperf2's -v
        # does), or with no iperf at all when the host has no such file.
        d="$FAKE_BIN/host_$host"
        mkdir -p "$d"
        rm -f "$d/iperf"
        ln -sf "$(command -v head)" "$d/head"
        f="$FAKE_BIN/iperf_v_$host"
        if [ -f "$f" ]; then
            printf '#!/bin/sh\nexec "%s" "%s" >&2\n' "$(command -v cat)" "$f" > "$d/iperf"
            chmod +x "$d/iperf"
        fi
        PATH="$d" "$BASH" -c "$remote_cmd"
        exit
        ;;
    *"command -v mpstat"*)
        f="$FAKE_BIN/mpstat_$host"
        if [ -f "$f" ]; then
            cat "$f"
        else
            echo "yes"
        fi
        ;;
esac
exit 0
SHIM
    chmod +x "$FAKE_BIN/ssh"
    cat > "$FAKE_BIN/scp" <<'SHIM'
#!/usr/bin/env bash
exit 0
SHIM
    chmod +x "$FAKE_BIN/scp"
    export FAKE_SSH_LOG="$FAKE_BIN/calls.log"
    : > "$FAKE_SSH_LOG"
}

prep_servers() {
    write_server_list "$@" >/dev/null
}

run_with_fakes() {
    PATH="$FAKE_BIN:$PATH" run_orch "$@"
}

set_iperf_v_response() {
    echo "$2" > "$FAKE_BIN/iperf_v_$1"
}
set_mpstat_response() {
    echo "$2" > "$FAKE_BIN/mpstat_$1"
}

# ---- INSTALLED ------------------------------------------------------------

test_classifies_iperf_2_1_9_as_installed() {
    install_classifying_ssh
    prep_servers h1
    set_iperf_v_response h1 "iperf version 2.1.9 (1 March 2023) pthreads"
    run_with_fakes check-iperf
    assert_status 0 "$RUN_RC" || return 1
    echo "$RUN_OUT" | grep -q "h1.*INSTALLED" || {
        echo "expected h1 to be INSTALLED" >&2; echo "$RUN_OUT" >&2; return 1
    }
}

test_classifies_iperf_2_0_x_as_installed() {
    install_classifying_ssh
    prep_servers h1
    set_iperf_v_response h1 "iperf version 2.0.13 (21 January 2019) pthreads"
    run_with_fakes check-iperf
    echo "$RUN_OUT" | grep -q "h1.*INSTALLED" || return 1
}

test_classifies_legacy_iperf_2_0_5_as_installed() {
    install_classifying_ssh
    prep_servers h1
    set_iperf_v_response h1 "iperf  version 2.0.5 (8 Jul 2010) pthreads"
    run_with_fakes check-iperf
    echo "$RUN_OUT" | grep -q "h1.*INSTALLED" || return 1
}

# ---- WRONG_VERSION (iperf3 symlinked / other binaries) -------------------

test_classifies_iperf3_as_wrong_version() {
    install_classifying_ssh
    prep_servers h1
    set_iperf_v_response h1 "iperf 3.10.1"
    run_with_fakes check-iperf
    echo "$RUN_OUT" | grep -q "h1.*WRONG_VERSION" || {
        echo "expected WRONG_VERSION for iperf3 output" >&2; echo "$RUN_OUT" >&2; return 1
    }
}

test_classifies_unknown_iperf_brand_as_wrong_version() {
    install_classifying_ssh
    prep_servers h1
    set_iperf_v_response h1 "some other iperf-like binary"
    run_with_fakes check-iperf
    echo "$RUN_OUT" | grep -q "h1.*WRONG_VERSION" || return 1
}

# ---- MISSING -------------------------------------------------------------

# No response file: the host has no `iperf` command. (Before IO-018 this
# shim answered nothing at all for such a host, which no real shell does:
# a real one says "iperf: command not found", and that came back as
# WRONG_VERSION.)
test_classifies_host_without_iperf_as_missing() {
    install_classifying_ssh
    prep_servers h1
    run_with_fakes check-iperf
    echo "$RUN_OUT" | grep -q "h1.*MISSING" || {
        echo "expected MISSING for a host with no iperf command" >&2
        echo "$RUN_OUT" >&2
        return 1
    }
}

# An `iperf` that answers -v with nothing is not one we can call iperf2.
test_classifies_silent_iperf_as_wrong_version() {
    install_classifying_ssh
    prep_servers h1
    set_iperf_v_response h1 ""
    run_with_fakes check-iperf
    echo "$RUN_OUT" | grep -q "h1.*WRONG_VERSION" || {
        echo "expected WRONG_VERSION for an iperf that prints no version" >&2
        echo "$RUN_OUT" >&2
        return 1
    }
}

# ---- On the sandbox: what a real shell answers (IO-018) -------------------

# A host whose PATH has no iperf is MISSING, not WRONG_VERSION: before
# IO-018 the shell's "command not found" came back as the answer.
test_sandbox_host_without_iperf_is_missing() {
    install_sandbox_ssh
    prep_servers h1 h2
    rm -f "$SANDBOX_BIN/iperf"
    SANDBOX_HOST_PATH=$(path_without iperf)
    export SANDBOX_HOST_PATH
    run_with_fakes check-iperf
    local line; line=$(printf '%s\n' "$RUN_OUT" | grep '^h1 ')
    assert_contains "$line" " MISSING " "h1 has no iperf: $RUN_OUT" || return 1
    assert_contains "$line" "mpstat=yes" "h1 still answers the mpstat probe" || return 1
    assert_not_contains "$RUN_OUT" "WRONG_VERSION" || return 1
}

# A host ssh cannot reach is UNREACHABLE with mpstat=?, and is asked
# nothing more; before IO-018 it was MISSING.
test_sandbox_unreachable_host_is_unreachable() {
    install_sandbox_ssh
    prep_servers h1 h2
    echo h2 > "$FAKE_BIN/unreachable"
    run_with_fakes check-iperf
    local h1 h2
    h1=$(printf '%s\n' "$RUN_OUT" | grep '^h1 ')
    h2=$(printf '%s\n' "$RUN_OUT" | grep '^h2 ')
    assert_contains "$h1" " INSTALLED " "h1: $RUN_OUT" || return 1
    assert_contains "$h2" " UNREACHABLE " "h2: $RUN_OUT" || return 1
    assert_contains "$h2" "mpstat=?" "h2" || return 1
    assert_not_contains "$RUN_OUT" "MISSING" || return 1
    assert_eq 1 "$(grep -c "^ssh"$'\t'"h2"$'\t' "$FAKE_SSH_LOG")" "one ssh attempt for h2" || return 1
}

# ---- mpstat probe --------------------------------------------------------

test_mpstat_probe_yes_present() {
    install_classifying_ssh
    prep_servers h1
    set_iperf_v_response h1 "iperf version 2.1.9 pthreads"
    set_mpstat_response  h1 "yes"
    run_with_fakes check-iperf
    echo "$RUN_OUT" | grep -q "mpstat=yes" || return 1
}

test_mpstat_probe_no_absent() {
    install_classifying_ssh
    prep_servers h1
    set_iperf_v_response h1 "iperf version 2.1.9 pthreads"
    set_mpstat_response  h1 "no"
    run_with_fakes check-iperf
    echo "$RUN_OUT" | grep -q "mpstat=no" || return 1
}

# ---- Mixed mesh ---------------------------------------------------------

test_check_iperf_mixed_mesh_classifies_each_host() {
    install_classifying_ssh
    prep_servers good wrong missing
    set_iperf_v_response good    "iperf version 2.1.9 pthreads"
    set_iperf_v_response wrong   "iperf 3.10.1"
    run_with_fakes check-iperf
    echo "$RUN_OUT" | grep -q "good.*INSTALLED"        || return 1
    echo "$RUN_OUT" | grep -q "wrong.*WRONG_VERSION"   || return 1
    echo "$RUN_OUT" | grep -q "missing.*MISSING"       || return 1
}

run_test test_classifies_iperf_2_1_9_as_installed
run_test test_classifies_iperf_2_0_x_as_installed
run_test test_classifies_legacy_iperf_2_0_5_as_installed
run_test test_classifies_iperf3_as_wrong_version
run_test test_classifies_unknown_iperf_brand_as_wrong_version
run_test test_classifies_host_without_iperf_as_missing
run_test test_classifies_silent_iperf_as_wrong_version
run_test test_mpstat_probe_yes_present
run_test test_mpstat_probe_no_absent
run_test test_check_iperf_mixed_mesh_classifies_each_host
run_test test_sandbox_host_without_iperf_is_missing
run_test test_sandbox_unreachable_host_is_unreachable

report_tests
