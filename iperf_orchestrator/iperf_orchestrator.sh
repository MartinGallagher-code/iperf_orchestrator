#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Martin J. Gallagher

#==============================================================================
# iperf-orchestrator.sh
#==============================================================================
#
# Orchestrate a full-mesh iperf2 throughput test across a list of servers.
# Every host runs iperf -c against every other host (one unidirectional
# iperf2 invocation per directed edge). Both directions of each pair are
# measured by running both endpoints' client invocations simultaneously;
# each log file carries exactly one direction's bytes, which keeps the
# CSV parsing unambiguous regardless of iperf2 build or -P value.
#
# Why iperf2 and not iperf3:
#   iperf3's server is single-threaded and accepts one client at a time, so
#   a full mesh of N hosts would need N iperf3 servers per host on different
#   ports. iperf2's server is multi-threaded and handles concurrent clients
#   on a single port, so we run one daemon per host on port 5001 and we're
#   done. We deliberately don't use iperf2's --full-duplex: its -y C output
#   labels per-direction vs SUM rows inconsistently across versions and -P
#   values, which made cell values unreliable. Running unidirectional pairs
#   gives us unambiguous per-direction byte counts in every log file.
# Results are gathered, parsed into CSV, pivoted, and rendered as a
# heatmap + bar chart on a single image.
#
# Quick start (key-based SSH to every host must already be configured):
#   ./iperf-orchestrator.sh --servers servers.txt all
#
# The script is stateless: nothing is persisted between invocations except
# the contents of the results directory. `status` derives state by probing
# hosts live, not from a state file.
#==============================================================================

set -u
# Note: -e is intentionally NOT set; we handle per-host failures explicitly
# so one bad host doesn't abort the whole run.

#------------------------------------------------------------------------------
# Path resolution: results live under <script-dir>/results/<run-id>/ by
# default. --output overrides the base, --run-id selects an existing run.
#------------------------------------------------------------------------------
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"

# Program name shown in help/usage text. The pip console-script wrapper sets
# IPERF_ORCH_PROG=iperf-orchestrator so help reads cleanly; direct invocation
# falls back to $0 (the path the script was run as), unchanged.
PROG="${IPERF_ORCH_PROG:-$0}"

# Reported by --version / the version subcommand. Keep in sync with the
# version in pyproject.toml and iperf_orchestrator/__init__.py.
ORCH_VERSION="3.6.4"
# Copyright holder and license, mirroring the file header, LICENSE, and
# pyproject.toml. --version prints these in the conventional GNU layout:
# program + version on line 1 (so scripts can still parse it), then the
# copyright and warranty notice.
ORCH_COPYRIGHT="Copyright (C) 2026 Martin J. Gallagher"
ORCH_LICENSE="GPL-3.0-or-later"

#------------------------------------------------------------------------------
# Plan file
#
# `gen` writes a single plan file (default ./iperf_plan.conf) holding the
# host list plus every knob for a run, so no flag needs repeating on later
# invocations and a run is reproducible from one artifact -- the same
# shape as matrix_orchestrator's matrix.csv. The file doubles as a server
# list: hosts are plain lines, settings ride in '# key=value' comment
# tokens, and read_servers() ignores comment lines.
#
# Precedence: CLI flag > environment variable > plan file > built-in
# default. That falls out of the load order: the plan is applied here,
# BEFORE the env-default expansion below (a plan value is only applied
# when the env var is unset) and before the CLI pre-pass (which
# overwrites either).
#
# The plan path itself: --plan FILE > $IPERF_PLAN > ./iperf_plan.conf
# (when it exists). --plan is peeked out of argv here, ahead of the main
# pre-pass, because the plan must be loaded first for its values to lose
# to the other flags.
#------------------------------------------------------------------------------
PLAN_FILE_DEFAULT="iperf_plan.conf"
PLAN_FILE=""
_PLAN_EXPLICIT=0
_PLAN_MISSING=""
_plan_peek=""
_plan_args=("$@")
for ((_pi=0; _pi<${#_plan_args[@]}; _pi++)); do
    case "${_plan_args[$_pi]}" in
        --plan)   _plan_peek="${_plan_args[$((_pi+1))]:-}" ;;
        --plan=*) _plan_peek="${_plan_args[$_pi]#*=}" ;;
        --)       break ;;
    esac
done
unset _plan_args _pi
if [ -n "$_plan_peek" ]; then
    PLAN_FILE="$_plan_peek"; _PLAN_EXPLICIT=1
elif [ -n "${IPERF_PLAN:-}" ]; then
    PLAN_FILE="$IPERF_PLAN"; _PLAN_EXPLICIT=1
elif [ -f "$PLAN_FILE_DEFAULT" ]; then
    PLAN_FILE="$PLAN_FILE_DEFAULT"
fi
unset _plan_peek

# Apply one plan setting to a config env var, but only when the user has
# not set that var: an exported env var is an explicit user choice and wins
# over the plan. An empty one counts as unset (shared_tools IO-027): for
# these settings empty means "the default", which is the plan's value when
# there is one, so IPERF_DURATION= or SSH_USER= no longer drops the plan's
# value for the built-in default. The iperf values and the binds are the
# exception: they have no default but nothing, and an empty variable is
# the way to clear the plan's value for one command.
_plan_default() {
    local var="$1" val="$2" set
    case "$var" in
        IPERF_BANDWIDTH|IPERF_LENGTH|IPERF_WINDOW|IPERF_MSS|IPERF_BIND|IPERF_SERVER_BIND)
            set="${!var+x}" ;;
        *)  set="${!var:-}" ;;
    esac
    if [ -z "$set" ]; then
        printf -v "$var" '%s' "$val"
        # Remember what the plan gave, so a destructive command can say
        # which of its settings came from the plan (shared_tools IO-005).
        printf -v "_PLAN_GAVE_$var" '%s' "$val"
    fi
}

# _plan_key_var KEY: the variable a plan key sets, in _PKV; false, with
# _PKV empty, for a key the plan does not know.
_plan_key_var() {
    case "$1" in
        mode)        _PKV=IPERF_MODE ;;
        port)        _PKV=IPERF_PORT ;;
        duration)    _PKV=IPERF_DURATION ;;
        streams)     _PKV=IPERF_STREAMS ;;
        host_flows)  _PKV=IPERF_HOST_FLOWS ;;
        total_time)  _PKV=IPERF_TOTAL_TIME ;;
        bandwidth)   _PKV=IPERF_BANDWIDTH ;;
        length)      _PKV=IPERF_LENGTH ;;
        window)      _PKV=IPERF_WINDOW ;;
        mss)         _PKV=IPERF_MSS ;;
        no_nagle)    _PKV=IPERF_NO_NAGLE ;;
        bind)        _PKV=IPERF_BIND ;;
        server_bind) _PKV=IPERF_SERVER_BIND ;;
        ssh_user)    _PKV=SSH_USER ;;
        remote_dir)  _PKV=REMOTE_DIR ;;
        ssh_jobs)    _PKV=IPERF_SSH_JOBS ;;
        start_delay) _PKV=START_DELAY ;;
        output)      _PKV=RESULTS_BASE ;;
        allow_shared_remote_dir) _PKV=IPERF_ALLOW_SHARED_REMOTE_DIR ;;
        *)           _PKV=""; return 1 ;;
    esac
}

# _plan_settings_words WORD...: true when the words of a '#' line make it
# a settings line: at least one word, and every word key=value, where the
# key is letters, digits and '_' and the value may be empty ('bandwidth='
# is how gen writes an unset value). Any other '#' line is a comment.
_plan_settings_words() {
    local LC_ALL=C w
    [ $# -gt 0 ] || return 1
    for w in "$@"; do
        case "$w" in *=*) ;; *) return 1 ;; esac
        case "${w%%=*}" in ''|[!A-Za-z_]*|*[!A-Za-z0-9_]*) return 1 ;; esac
    done
    return 0
}

# _plan_warn LINE TEXT: a warning about line LINE of the plan, said as the
# plan is read: before warn() is defined and --quiet is read (a warning
# shows under --quiet anyway).
_plan_warn() { echo "iperf-orchestrator: WARN: the plan $(_plan_name), line $1: $2" >&2; }

# Settings are read from settings lines only (_plan_settings_words), so a
# note such as '# node02 moved to port=5003 last week' sets nothing; a
# known key=value word in such a line is reported instead. An unknown key
# is reported and passed over, and a key given twice is reported and its
# later value used: a line added at the end of a plan is meant to change
# it (shared_tools IO-025). A key with an empty value sets nothing.
_load_plan_settings() {
    local f="$1" line w key n=0
    local -a words=() order=()
    local -A pval=() pline=()
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        case "$line" in '#'*) ;; *) continue ;; esac
        # read -a splits the line into words without globbing, so a value
        # like 'bind=10.*' is not matched against the cwd. Values are
        # whitespace-free by construction (gen refuses to write anything
        # else).
        read -r -a words <<< "${line#\#}"
        if ! _plan_settings_words ${words[@]+"${words[@]}"}; then
            for w in ${words[@]+"${words[@]}"}; do
                case "$w" in *=*) ;; *) continue ;; esac
                if _plan_key_var "${w%%=*}"; then
                    _plan_warn "$n" "${w%%=*}= is not read, because the line holds other words too (a settings line holds only key=value words): $(_cmt "$line")"
                    break
                fi
            done
            continue
        fi
        for w in "${words[@]}"; do
            key="${w%%=*}"
            if ! _plan_key_var "$key"; then
                _plan_warn "$n" "unknown key $key= (ignored)"
                continue
            fi
            if [ -n "${pline[$key]+x}" ]; then
                _plan_warn "$n" "$key= was already given on line ${pline[$key]}; the value on line $n ('${w#*=}') is used"
            else
                order+=("$key")
            fi
            pval[$key]="${w#*=}"
            pline[$key]="$n"
        done
    done < "$f"
    for key in ${order[@]+"${order[@]}"}; do
        [ -n "${pval[$key]}" ] || continue
        _plan_key_var "$key"
        _plan_default "$_PKV" "${pval[$key]}"
    done
    # The plan doubles as the server list when it carries host lines and
    # nothing else picked one (--servers / IPERF_SERVERS still win).
    if grep -qE '^[^#[:space:]]' "$f"; then
        _plan_default IPERF_SERVERS "$f"
    fi
}

# _cmt VALUE: for a '#' comment line, newlines become spaces (see the
# quoting helpers further down). Defined here because the plan's messages
# use it before those are read.
_cmt()  { local s="${1//$'\n'/ }"; printf '%s' "${s//$'\r'/ }"; }

# _plan_name: the plan as the user would type it (./iperf_plan.conf for the
# one picked up from the current directory).
_plan_name() {
    case "$PLAN_FILE" in
        */*) _cmt "$PLAN_FILE" ;;
        *)   printf './%s' "$(_cmt "$PLAN_FILE")" ;;
    esac
}

# _plan_gave VAR: true when VAR still holds the value the plan gave it (a
# flag given after the plan was read replaces it, and then it is not the
# plan's). A flag that records itself with _flag_set (--remote-dir,
# --ssh-user, --servers, ...) is not the plan's even when it gives the
# plan's own value (shared_tools IO-044).
_plan_gave() {
    local g="_PLAN_GAVE_$1"
    [ -n "${!g+x}" ] && [ "${!1-}" = "${!g}" ] && ! _flag_gave "$1"
}

# _plan_src VAR KEY: " / KEY= in the plan ./iperf_plan.conf" when VAR
# still holds the plan's value, else nothing: for a message that refuses
# VAR's value, so it names the plan when that is where the value came from
# (shared_tools IO-022).
_plan_src() {
    _plan_gave "$1" || return 0
    printf ' / %s= in the plan %s' "$2" "$(_plan_name)"
}

# _plan_origin: for a destructive command's message, which of REMOTE_DIR,
# the SSH user, the permission for a group-writable REMOTE_DIR (IO-029) and
# the host list came from the plan, and which plan:
# " (remote_dir=, ssh_user= and the host list from the plan ./iperf_plan.conf)".
# Nothing when none did (shared_tools IO-005).
_plan_origin() {
    local parts=() what i
    _plan_gave REMOTE_DIR && parts+=("remote_dir=")
    _plan_gave SSH_USER && parts+=("ssh_user=")
    _plan_gave IPERF_ALLOW_SHARED_REMOTE_DIR && parts+=("allow_shared_remote_dir=")
    if [ -n "${_PLAN_GAVE_IPERF_SERVERS+x}" ] && [ "$SERVER_LIST_FILE" = "$_PLAN_GAVE_IPERF_SERVERS" ] \
       && ! _flag_gave IPERF_SERVERS; then
        parts+=("the host list")
    fi
    case ${#parts[@]} in
        0) return 0 ;;
        1) what="${parts[0]}" ;;
        *) what="${parts[0]}"
           for ((i = 1; i < ${#parts[@]} - 1; i++)); do what+=", ${parts[$i]}"; done
           what+=" and ${parts[${#parts[@]} - 1]}" ;;
    esac
    printf ' (%s from the plan %s)' "$what" "$(_plan_name)"
}

if [ -n "$PLAN_FILE" ]; then
    if [ -f "$PLAN_FILE" ]; then
        _load_plan_settings "$PLAN_FILE"
    elif [ "$_PLAN_EXPLICIT" = "1" ]; then
        # Only `gen` may name a plan that doesn't exist yet; every other
        # command dies on it. Checked at dispatch, once the subcommand
        # is known.
        _PLAN_MISSING="$PLAN_FILE"
    fi
fi

#------------------------------------------------------------------------------
# Configuration (override via env vars; CLI flags below win over env vars)
#------------------------------------------------------------------------------
# gen writes ssh_jobs=, start_delay= and output= only when someone set them
# (shared_tools IO-026), not for their built-in defaults: _GIVEN lists those
# the environment or the plan set, before the defaults below fill in the
# rest, and a flag adds its own with _flag_set, which also lists it in
# _FLAG_SET: a setting a flag gave is never the plan's (_plan_gave).
_GIVEN=" "
_FLAG_SET=" "
for _v in IPERF_SSH_JOBS START_DELAY RESULTS_BASE IPERF_ALLOW_SHARED_REMOTE_DIR; do
    [ -n "${!_v:-}" ] && _GIVEN+="$_v "
done
unset _v
_flag_set() { _GIVEN+="$1 "; _FLAG_SET+="$1 "; }
# _flag_gave VAR: true when a flag set VAR.
_flag_gave() { case "${_FLAG_SET:-}" in *" $1 "*) return 0 ;; esac; return 1; }
# _given VAR: true when the environment, the plan or a flag set VAR.
_given() { case "$_GIVEN" in *" $1 "*) return 0 ;; esac; return 1; }
# The installed command (cli.py) runs this script from site-packages and
# passes ./results and ./servers.txt as IPERF_ORCH_DEFAULT_RESULTS_BASE and
# IPERF_ORCH_DEFAULT_SERVERS: defaults in place of the script's directory,
# so a flag, the user's own variable and the plan all still beat them
# (shared_tools IO-017).
RESULTS_BASE="${RESULTS_BASE:-${IPERF_ORCH_DEFAULT_RESULTS_BASE:-$SCRIPT_DIR/results}}"
SERVER_LIST_FILE="${IPERF_SERVERS:-}"   # set by --servers, env var, or default lookup
RUN_ID="${IPERF_RUN_ID:-}"              # set by --run-id / IPERF_RUN_ID; auto-generated for create-scripts
_RUN_ID_EXPLICIT=0                      # 1 when the user asked for a specific run-id; otherwise follow 'latest'
[ -n "$RUN_ID" ] && _RUN_ID_EXPLICIT=1
REMOTE_DIR="${REMOTE_DIR:-/tmp/iperf_orchestrator}"
IPERF_ALLOW_SHARED_REMOTE_DIR="${IPERF_ALLOW_SHARED_REMOTE_DIR:-0}" # 1 = REMOTE_DIR may be group-writable

IPERF_PORT="${IPERF_PORT:-5001}"
IPERF_DURATION="${IPERF_DURATION:-10}"     # seconds per pair
IPERF_TEST_TIMEOUT="${IPERF_TEST_TIMEOUT:-}" # hard cap per iperf -c, in seconds.
                                # iperf2's -t bounds the send window, but a
                                # client that can't connect or wedges on a dead
                                # peer sits past it and stalls the whole round.
                                # Empty = duration + 30; 0 = no cap.
IPERF_TOTAL_TIME="${IPERF_TOTAL_TIME:-300}"  # 'rolling' mode wall-time
IPERF_HOST_FLOWS="${IPERF_HOST_FLOWS:-1}"              # 'rolling' mode per-host concurrency
IPERF_MODE="${IPERF_MODE:-}"    # default run-tests mode; usually set by the
                                # plan file's 'mode=' key. Empty = parallel.
IPERF_SINGLE_SERVER="${IPERF_SINGLE_SERVER:-}" # sequential-host only: skip the
                                # host-at-a-time sweep and run one all->one
                                # round with this host as the sole target.

# iperf2 performance knobs forwarded to every iperf -c invocation.
# Empty = use iperf2's default; otherwise passed through verbatim.
IPERF_BANDWIDTH="${IPERF_BANDWIDTH:-}"   # -b: target rate per stream (e.g. 100m, 1g;
                                         # iperf2: k/m/g decimal, K/M/G binary)
IPERF_LENGTH="${IPERF_LENGTH:-}"         # -l: TCP read/write buffer (e.g. 128K)
IPERF_WINDOW="${IPERF_WINDOW:-}"         # -w: TCP window / socket buffer (e.g. 4M)
IPERF_MSS="${IPERF_MSS:-}"               # -M: TCP maximum segment size
IPERF_NO_NAGLE="${IPERF_NO_NAGLE:-0}"    # -N: disable Nagle's algorithm (1=on)
IPERF_BIND="${IPERF_BIND:-}"             # -B value. Treated as a substring search
                                         # against `ip -o -4 addr show` on each
                                         # remote host. The first matching iface's
                                         # IPv4 address is (a) passed to iperf -c -B
                                         # to bind the source side, and (b) used as
                                         # the iperf -c destination so traffic
                                         # actually rides the bound NIC even when
                                         # the SSH/login IP lives on a different
                                         # interface. Examples: "eth0", "bond",
                                         # "10.0.0", "mlx5".
IPERF_SERVER_BIND="${IPERF_SERVER_BIND:-}" # Same pattern as IPERF_BIND, but for the
                                         # daemon side: passes -B <ip> to iperf -s
                                         # so the server only accepts on that iface.
                                         # Defaults to IPERF_BIND when unset; 'any'
                                         # starts the daemons without -B.
IPERF_STREAMS="${IPERF_STREAMS:-1}"      # parallel streams per test
# --ssh-jobs default: derived from $(nproc) so a 64-core orchestrator host
# can fan out further than a 4-core laptop. Capped at 32 to avoid
# overwhelming SSH on huge fleets without an explicit opt-in. Override
# via env var or --ssh-jobs.
_default_jobs() {
    local n
    n=$(getconf _NPROCESSORS_ONLN 2>/dev/null \
        || nproc 2>/dev/null \
        || sysctl -n hw.ncpu 2>/dev/null \
        || echo 4)
    case "$n" in ''|*[!0-9]*) n=4 ;; esac
    local d=$((n * 4))
    [ "$d" -lt 4 ]  && d=4
    [ "$d" -gt 32 ] && d=32
    echo "$d"
}
IPERF_SSH_JOBS="${IPERF_SSH_JOBS:-$(_default_jobs)}"  # max concurrent SSH/SCP fan-out

SSH_USER="${SSH_USER:-${USER:-$(id -un)}}"
SSH_OPTS="${SSH_OPTS:--o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o ServerAliveInterval=30}"
# Used when we want commands that require an existing key (no password prompts):
SSH_BATCH_OPTS="$SSH_OPTS -o BatchMode=yes"

# Verbosity: 0 = quiet (errors and warnings only),
#            1 = normal (default),
#            2 = verbose (also prints every ssh/scp invocation).
# --dry-run prints SSH/SCP commands without running them.
IPERF_VERBOSITY="${IPERF_VERBOSITY:-1}"
IPERF_DRY_RUN="${IPERF_DRY_RUN:-0}"

START_DELAY="${START_DELAY:-30}"           # seconds in future for synchronized start

PYTHON_BIN="${PYTHON_BIN:-python3}"

# The analysis steps run Python read from a heredoc (`"$PYTHON_BIN" - ...`)
# and doctor runs `"$PYTHON_BIN" -c ...`. For both, Python puts the current
# directory first on sys.path, so a glob.py or csv.py in the directory the
# tool is run from would be imported in place of the standard library's and
# run on this machine (shared_tools IO-010). Every heredoc therefore starts
# with the line below, which drops that entry before anything else is
# imported, and the -c probes start with it too. -I would do it, but it also
# drops user site-packages, where matplotlib often lives, and -P needs 3.11.
# A PYTHONPATH the user sets is left alone: Python makes its entries
# absolute, so they are the user's own choice of directory.
PY_NO_CWD='import sys; sys.path[:] = [p for p in sys.path if p not in ("", ".")]'

# Overlay export (`export-overlay`): the datacenter layout viewer's results
# format -- one `test  target  value` sample per line, painted over a .dc
# floor plan. Nothing is exported unless asked for: `export-overlay` writes
# it on demand, and --overlay (or naming a destination with --overlay-out)
# also writes it as part of `process` / `summarize` / `run` / `all`.
IPERF_OVERLAY="${IPERF_OVERLAY:-0}"               # 1 = also export during process
IPERF_OVERLAY_OUT="${IPERF_OVERLAY_OUT:-}"        # destination; '-' is stdout
                                                  # (default <run-dir>/iperf_overlay.tsv)
IPERF_OVERLAY_FORMAT="${IPERF_OVERLAY_FORMAT:-}"  # tsv | ndjson (default: from the
                                                  # filename extension, else tsv)
IPERF_OVERLAY_MAP="${IPERF_OVERLAY_MAP:-}"        # '<host> <element>' lines: rename each
                                                  # test host to its layout element
IPERF_OVERLAY_PREFIX="${IPERF_OVERLAY_PREFIX:-}"  # prepended to every target
IPERF_OVERLAY_APPEND="${IPERF_OVERLAY_APPEND:-0}" # 1 = append (the results file is
                                                  # append-only by design)
IPERF_OVERLAY_REDUCE="${IPERF_OVERLAY_REDUCE:-0}" # 1 = one sample per host per test
IPERF_OVERLAY_META="${IPERF_OVERLAY_META:-1}"     # 0 = omit the !test metadata lines
IPERF_OVERLAY_TEST_PREFIX="${IPERF_OVERLAY_TEST_PREFIX:-iperf_}"  # prefix on every
                                                  # overlay name; change it to load two
                                                  # runs side by side for comparison
IPERF_OVERLAY_RUN="${IPERF_OVERLAY_RUN:-}"        # run= label (default: the run id)
IPERF_OVERLAY_WINDOW="${IPERF_OVERLAY_WINDOW:-0}" # only tests started in the last N
                                                  # seconds of the run; 0 = all of it
IPERF_OVERLAY_LINE_RATE="${IPERF_OVERLAY_LINE_RATE:-}"  # NIC line rate in Mb/s: turns the
                                                  # throughput overlays into absolute
                                                  # scales and adds iperf_line_util

#------------------------------------------------------------------------------
# CLI flag pre-pass
#
# Recognizes GLOBAL flags anywhere on the command line and accumulates the
# remaining positionals (subcommand + its args + any subcommand-specific
# flags) into _PARSED, preserving order. So all of these are equivalent:
#
#     orch --streams 4 run-tests rolling
#     orch run-tests --streams 4 rolling
#     orch run-tests rolling --streams 4
#
# Anything after a literal `--` is forwarded verbatim, even if flag-shaped.
# Both `--key value` and `--key=value` forms are accepted.
#------------------------------------------------------------------------------
_flag_die() { echo "iperf-orchestrator: $*" >&2; exit 2; }
_flag_need() { [ -n "${2:-}" ] || _flag_die "flag $1 requires a value"; }

_PARSED=()
_saw_subcommand=0
# -h/--help, --help-advanced and --version: before the command each is the
# command, as always. After it, the request is kept here and the dispatcher
# runs it instead of the command (IO-031), so `stop --help` prints the help
# and stops nothing. The first one given wins.
_HELP_REQ=""
_help_asked() {
    if [ "$_saw_subcommand" = "1" ]; then
        [ -n "$_HELP_REQ" ] || _HELP_REQ="$1"
    else
        _PARSED+=("$1")
    fi
}
while [ $# -gt 0 ]; do
    case "$1" in
        --port)          _flag_need "$1" "${2:-}"; IPERF_PORT="$2"; shift 2 ;;
        --port=*)        IPERF_PORT="${1#*=}"; shift ;;
        --duration|-d)   _flag_need "$1" "${2:-}"; IPERF_DURATION="$2"; shift 2 ;;
        --duration=*)    IPERF_DURATION="${1#*=}"; shift ;;
        --test-timeout)   _flag_need "$1" "${2:-}"; IPERF_TEST_TIMEOUT="$2"; shift 2 ;;
        --test-timeout=*) IPERF_TEST_TIMEOUT="${1#*=}"; shift ;;
        --single-server)   _flag_need "$1" "${2:-}"; IPERF_SINGLE_SERVER="$2"; shift 2 ;;
        --single-server=*) IPERF_SINGLE_SERVER="${1#*=}"; shift ;;
        --streams|-P)    _flag_need "$1" "${2:-}"; IPERF_STREAMS="$2"; shift 2 ;;
        --streams=*)     IPERF_STREAMS="${1#*=}"; shift ;;
        --ssh-jobs|-j)   _flag_need "$1" "${2:-}"; IPERF_SSH_JOBS="$2"; _flag_set IPERF_SSH_JOBS; shift 2 ;;
        --ssh-jobs=*)    IPERF_SSH_JOBS="${1#*=}"; _flag_set IPERF_SSH_JOBS; shift ;;
        --start-delay)   _flag_need "$1" "${2:-}"; START_DELAY="$2"; _flag_set START_DELAY; shift 2 ;;
        --start-delay=*) START_DELAY="${1#*=}"; _flag_set START_DELAY; shift ;;
        --total-time)    _flag_need "$1" "${2:-}"; IPERF_TOTAL_TIME="$2"; shift 2 ;;
        --total-time=*)  IPERF_TOTAL_TIME="${1#*=}"; shift ;;
        --host-flows)    _flag_need "$1" "${2:-}"; IPERF_HOST_FLOWS="$2"; shift 2 ;;
        --host-flows=*)  IPERF_HOST_FLOWS="${1#*=}"; shift ;;
        --bandwidth|-b)  _flag_need "$1" "${2:-}"; IPERF_BANDWIDTH="$2"; shift 2 ;;
        --bandwidth=*)   IPERF_BANDWIDTH="${1#*=}"; shift ;;
        --length|-l)     _flag_need "$1" "${2:-}"; IPERF_LENGTH="$2"; shift 2 ;;
        --length=*)      IPERF_LENGTH="${1#*=}"; shift ;;
        --window|-w)     _flag_need "$1" "${2:-}"; IPERF_WINDOW="$2"; shift 2 ;;
        --window=*)      IPERF_WINDOW="${1#*=}"; shift ;;
        --mss|-M)        _flag_need "$1" "${2:-}"; IPERF_MSS="$2"; shift 2 ;;
        --mss=*)         IPERF_MSS="${1#*=}"; shift ;;
        --no-nagle|-N)   IPERF_NO_NAGLE=1; shift ;;
        --bind|-B)       _flag_need "$1" "${2:-}"; IPERF_BIND="$2"; shift 2 ;;
        --bind=*)        IPERF_BIND="${1#*=}"; shift ;;
        --server-bind)   _flag_need "$1" "${2:-}"; IPERF_SERVER_BIND="$2"; shift 2 ;;
        --server-bind=*) IPERF_SERVER_BIND="${1#*=}"; shift ;;
        --ssh-user|-u)   _flag_need "$1" "${2:-}"; SSH_USER="$2"; _flag_set SSH_USER; shift 2 ;;
        --ssh-user=*)    SSH_USER="${1#*=}"; _flag_set SSH_USER; shift ;;
        --output|-o)     _flag_need "$1" "${2:-}"; RESULTS_BASE="$2"; _flag_set RESULTS_BASE; shift 2 ;;
        --output=*)      RESULTS_BASE="${1#*=}"; _flag_set RESULTS_BASE; shift ;;
        -o=*)            RESULTS_BASE="${1#*=}"; _flag_set RESULTS_BASE; shift ;;
        --run-id)        _flag_need "$1" "${2:-}"; RUN_ID="$2"; _RUN_ID_EXPLICIT=1; shift 2 ;;
        --run-id=*)      RUN_ID="${1#*=}"; _RUN_ID_EXPLICIT=1; shift ;;
        # --plan was already consumed by the peek above (the plan must load
        # before the other flags so its values lose to them); just skip it.
        --plan)          _flag_need "$1" "${2:-}"; shift 2 ;;
        --plan=*)        shift ;;
        --servers|-s)    _flag_need "$1" "${2:-}"; SERVER_LIST_FILE="$2"; _flag_set IPERF_SERVERS; shift 2 ;;
        --servers=*)     SERVER_LIST_FILE="${1#*=}"; _flag_set IPERF_SERVERS; shift ;;
        -s=*)            SERVER_LIST_FILE="${1#*=}"; _flag_set IPERF_SERVERS; shift ;;
        --remote-dir)    _flag_need "$1" "${2:-}"; REMOTE_DIR="$2"; _flag_set REMOTE_DIR; shift 2 ;;
        --remote-dir=*)  REMOTE_DIR="${1#*=}"; _flag_set REMOTE_DIR; shift ;;
        --allow-shared-remote-dir) IPERF_ALLOW_SHARED_REMOTE_DIR=1; _flag_set IPERF_ALLOW_SHARED_REMOTE_DIR; shift ;;
        --python)        _flag_need "$1" "${2:-}"; PYTHON_BIN="$2"; shift 2 ;;
        --python=*)      PYTHON_BIN="${1#*=}"; shift ;;
        --overlay)         IPERF_OVERLAY=1; shift ;;
        # Naming a destination, a format, a map or a prefix is itself a
        # request for the overlay, so `process --overlay-out x.tsv` needs
        # no second flag to turn the export on.
        --overlay-out)     _flag_need "$1" "${2:-}"; IPERF_OVERLAY_OUT="$2"; IPERF_OVERLAY=1; shift 2 ;;
        --overlay-out=*)   IPERF_OVERLAY_OUT="${1#*=}"; IPERF_OVERLAY=1; shift ;;
        --overlay-format)  _flag_need "$1" "${2:-}"; IPERF_OVERLAY_FORMAT="$2"; IPERF_OVERLAY=1; shift 2 ;;
        --overlay-format=*) IPERF_OVERLAY_FORMAT="${1#*=}"; IPERF_OVERLAY=1; shift ;;
        --overlay-map)     _flag_need "$1" "${2:-}"; IPERF_OVERLAY_MAP="$2"; IPERF_OVERLAY=1; shift 2 ;;
        --overlay-map=*)   IPERF_OVERLAY_MAP="${1#*=}"; IPERF_OVERLAY=1; shift ;;
        --overlay-prefix)  _flag_need "$1" "${2:-}"; IPERF_OVERLAY_PREFIX="$2"; IPERF_OVERLAY=1; shift 2 ;;
        --overlay-prefix=*) IPERF_OVERLAY_PREFIX="${1#*=}"; IPERF_OVERLAY=1; shift ;;
        --overlay-test-prefix)   _flag_need "$1" "${2:-}"; IPERF_OVERLAY_TEST_PREFIX="$2"; IPERF_OVERLAY=1; shift 2 ;;
        --overlay-test-prefix=*) IPERF_OVERLAY_TEST_PREFIX="${1#*=}"; IPERF_OVERLAY=1; shift ;;
        --overlay-run)         _flag_need "$1" "${2:-}"; IPERF_OVERLAY_RUN="$2"; IPERF_OVERLAY=1; shift 2 ;;
        --overlay-run=*)       IPERF_OVERLAY_RUN="${1#*=}"; IPERF_OVERLAY=1; shift ;;
        --overlay-window)      _flag_need "$1" "${2:-}"; IPERF_OVERLAY_WINDOW="$2"; IPERF_OVERLAY=1; shift 2 ;;
        --overlay-window=*)    IPERF_OVERLAY_WINDOW="${1#*=}"; IPERF_OVERLAY=1; shift ;;
        --overlay-line-rate)   _flag_need "$1" "${2:-}"; IPERF_OVERLAY_LINE_RATE="$2"; IPERF_OVERLAY=1; shift 2 ;;
        --overlay-line-rate=*) IPERF_OVERLAY_LINE_RATE="${1#*=}"; IPERF_OVERLAY=1; shift ;;
        --overlay-append)  IPERF_OVERLAY_APPEND=1; shift ;;
        --overlay-reduce)  IPERF_OVERLAY_REDUCE=1; shift ;;
        --overlay-no-meta) IPERF_OVERLAY_META=0; shift ;;
        --dry-run|-n)      IPERF_DRY_RUN=1; shift ;;
        --verbose|-v)      IPERF_VERBOSITY=2; shift ;;
        --quiet|-q)        IPERF_VERBOSITY=0; shift ;;
        --)              shift; _PARSED+=("$@"); break ;;
        -h|--help)       _help_asked help; shift ;;
        --help-advanced) _help_asked help-advanced; shift ;;
        --version)       _help_asked version; shift ;;
        # Unknown flags before any subcommand are treated as typos and
        # rejected at the top level. Once a subcommand has been seen,
        # unknown flags get forwarded so subcommand-specific flags
        # (`cleanup --yes`, etc.) survive.
        --*|-?*)
            if [ "$_saw_subcommand" = "1" ]; then
                _PARSED+=("$1"); shift
            else
                _flag_die "unknown flag: $1"
            fi
            ;;
        *)               _PARSED+=("$1"); _saw_subcommand=1; shift ;;
    esac
done
set -- "${_PARSED[@]}"
unset _PARSED _saw_subcommand

# Re-validate the integer flags now that env+CLI have been merged.
# Garbage values get caught here instead of silently propagating into
# generated scripts and only failing on the remote side at iperf time.
_validate_uint() {
    # _validate_uint <name> <value> <min>
    local name="$1" val="$2" min="$3"
    case "$val" in
        ''|*[!0-9]*) _flag_die "$name must be a non-negative integer (got '$val')" ;;
    esac
    [ "$val" -ge "$min" ] || _flag_die "$name must be >= $min (got $val)"
}
# The number checks run from the dispatcher once the command is known
# (IO-034): help, help-advanced, version and the bare banner run whatever is
# set, as the other value checks below already let them. A number from the
# plan is refused naming the plan's key and file too.
_validate_numbers() {
    _validate_uint "IPERF_SSH_JOBS / --ssh-jobs$(_plan_src IPERF_SSH_JOBS ssh_jobs)"           "$IPERF_SSH_JOBS"     1
    _validate_uint "IPERF_PORT / --port$(_plan_src IPERF_PORT port)"           "$IPERF_PORT"     1
    _validate_uint "IPERF_DURATION / --duration$(_plan_src IPERF_DURATION duration)"   "$IPERF_DURATION" 1
    _validate_uint "IPERF_STREAMS / --streams$(_plan_src IPERF_STREAMS streams)"   "$IPERF_STREAMS" 1
    _validate_uint "START_DELAY / --start-delay$(_plan_src START_DELAY start_delay)"   "$START_DELAY"    0
    _validate_uint "IPERF_TOTAL_TIME / --total-time$(_plan_src IPERF_TOTAL_TIME total_time)" "$IPERF_TOTAL_TIME" 1
    # Empty stays empty (auto: duration + 30); 0 explicitly disables the cap.
    [ -z "$IPERF_TEST_TIMEOUT" ] || _validate_uint "IPERF_TEST_TIMEOUT / --test-timeout" "$IPERF_TEST_TIMEOUT" 0
    _validate_uint "IPERF_HOST_FLOWS / --host-flows$(_plan_src IPERF_HOST_FLOWS host_flows)"           "$IPERF_HOST_FLOWS"      1
    _validate_uint "IPERF_VERBOSITY"               "$IPERF_VERBOSITY" 0
    [ "$IPERF_VERBOSITY" -le 2 ] || _flag_die "IPERF_VERBOSITY must be 0, 1, or 2 (got $IPERF_VERBOSITY)"
    # Sanity-warn (don't die) on suspicious --ssh-jobs values. Past ~256 you're
    # likely about to OOM the orchestrator host or saturate its FD table.
    if [ "$IPERF_SSH_JOBS" -gt 256 ]; then
        echo "iperf-orchestrator: WARN: --ssh-jobs=$IPERF_SSH_JOBS is unusually high; ssh fan-out may exhaust file descriptors" >&2
    fi
    [ "$IPERF_PORT" -le 65535 ] || _flag_die "IPERF_PORT / --port$(_plan_src IPERF_PORT port) must be <= 65535 (got $IPERF_PORT)"
}

# _check_test_timeout [DURATION_NAMES]: iperf2 prints a test's summary only
# when its -t window ends, so a per-test limit that is not longer than the
# duration kills every client before it reports: every direction comes back
# NO_SUMMARY and the run still exits 0 (IO-066). 0 (no limit) and an unset
# limit (duration + 30) are fine. After _validate_numbers; run calls it
# itself, once --for has set the duration the run will use.
_check_test_timeout() {
    [ -n "$IPERF_TEST_TIMEOUT" ] && [ "$IPERF_TEST_TIMEOUT" -ne 0 ] || return 0
    [ "$IPERF_TEST_TIMEOUT" -gt "$IPERF_DURATION" ] && return 0
    _flag_die "IPERF_TEST_TIMEOUT / --test-timeout ($IPERF_TEST_TIMEOUT) must be longer than ${1:-IPERF_DURATION / --duration} ($IPERF_DURATION), or 0 for no limit: iperf2 prints a test's summary only when its -t ends, so this limit would kill every test before it reports. Nothing was run and no host was contacted."
}

#------------------------------------------------------------------------------
# Values that can never be valid (shared_tools IO-002)
#
# The quoting further down (_shq and friends) carries any value to a host
# as one literal, so nothing in a value can run there. That stops
# injection but refuses nothing, and some values are plain mistakes that
# do harm or fail late: a run id of '../../x' put its run two levels above
# --output and pointed 'latest' at it, an empty --remote-dir was taken,
# and a host name with a quote or a space failed only when ssh tried it.
# These are refused before any command runs and before any host is
# contacted, naming the value and every place it can be set:
#
#   --run-id               letters, digits, '.', '_', '-'; not '.' or '..'
#   --remote-dir           not empty, no control characters
#   --ssh-user             letters, digits, '.', '_', '@', '-'; no leading '-'
#   -b / -l / -w / -M      letters, digits, '.', ',', ':', '+', '-', in
#                          words separated by spaces (split as always)
#   hosts, --single-server letters, digits, '.', '_', ':', '%', '-'; an
#                          IPv6 address may be in one pair of [ ]
#   on/off settings        0 or 1 (_check_switch): -N, --dry-run,
#                          --allow-shared-remote-dir and the --overlay
#                          switches (anything else used to read as off)
#
# The host check is in _validate_server_list, which every command that
# contacts hosts runs first. --bind / --server-bind are patterns matched
# against `ip addr` output, not values, and are not checked.
#
# _IPERF_NO_VALUE_CHECKS=1 turns these checks off. It is for the test
# suite: the IO-001 tests send exactly such values, to show the quoting
# underneath still holds. With it every value is still quoted.
#------------------------------------------------------------------------------
_HOST_RULE="a host is letters, digits, '.', '_', ':', '%' and '-', and an IPv6 address may be in one pair of [ ]"

# _shown VALUE: a value for an error message: '...', or bash's $'...'
# when it holds a control character, so a newline shows as \n.
_shown() {
    local LC_ALL=C
    case "$1" in
        *[[:cntrl:]]*) printf '%q' "$1" ;;
        *) printf "'%s'" "$1" ;;
    esac
}

# _host_ok HOST: a host name or an IPv4 or IPv6 address (with a zone after
# '%'), bare or in one pair of brackets.
_host_ok() {
    local LC_ALL=C h="$1"
    case "$h" in \[*\]) h="${h#\[}"; h="${h%\]}" ;; esac
    case "$h" in ''|*[!A-Za-z0-9._:%-]*) return 1 ;; esac
    return 0
}

# _value_refused NAMES VALUE RULE: exit 2, as the integer checks above do.
_value_refused() {
    _flag_die "$1: $(_shown "$2") is refused: $3. Nothing was run and no host was contacted."
}

_check_iperf_value() {
    local LC_ALL=C
    case "$2" in
        *[!A-Za-z0-9.,:+\ -]*)
            _value_refused "$1" "$2" "an iperf value is letters, digits, '.', ',', ':', '+' and '-' (several words separated by spaces)" ;;
    esac
}

# _check_switch NAMES VALUE: an on/off setting is 0 or 1 (shared_tools
# IO-028). Every use of one tests for exactly 1, so anything else -- 'yes',
# 'true', 'on' -- was silently off: IPERF_DRY_RUN=true ran for real.
# Refused instead, as the other values are. For any new on/off setting.
_check_switch() {
    case "$2" in
        0|1) ;;
        *) _value_refused "$1" "$2" "an on/off setting is 0 or 1 (not yes, true or on)" ;;
    esac
}

_validate_values() {
    [ "${_IPERF_NO_VALUE_CHECKS:-0}" = 1 ] && return 0
    local LC_ALL=C
    if [ "$_RUN_ID_EXPLICIT" = 1 ]; then
        case "$RUN_ID" in
            ''|.|..|*[!A-Za-z0-9._-]*)
                _value_refused "--run-id / IPERF_RUN_ID" "$RUN_ID" \
                    "a run id is letters, digits, '.', '_' and '-', and not '.' or '..'" ;;
        esac
    fi
    case "$REMOTE_DIR" in
        ''|*[[:cntrl:]]*)
            _value_refused "--remote-dir / REMOTE_DIR / remote_dir= in the plan" "$REMOTE_DIR" \
                "the remote work dir must not be empty or hold a control character (a newline, a tab, ...)" ;;
    esac
    case "$SSH_USER" in
        ''|-*|*[!A-Za-z0-9._@-]*)
            _value_refused "--ssh-user / SSH_USER / ssh_user= in the plan" "$SSH_USER" \
                "a user name is letters, digits, '.', '_', '@' and '-', and does not start with '-'" ;;
    esac
    _check_iperf_value "--bandwidth / IPERF_BANDWIDTH / bandwidth= in the plan" "$IPERF_BANDWIDTH"
    _check_iperf_value "--length / IPERF_LENGTH / length= in the plan" "$IPERF_LENGTH"
    _check_iperf_value "--window / IPERF_WINDOW / window= in the plan" "$IPERF_WINDOW"
    _check_iperf_value "--mss / IPERF_MSS / mss= in the plan" "$IPERF_MSS"
    if [ -n "$IPERF_SINGLE_SERVER" ] && ! _host_ok "$IPERF_SINGLE_SERVER"; then
        _value_refused "--single-server / IPERF_SINGLE_SERVER" "$IPERF_SINGLE_SERVER" "$_HOST_RULE"
    fi
    _check_switch "--no-nagle / IPERF_NO_NAGLE / no_nagle= in the plan" "$IPERF_NO_NAGLE"
    _check_switch "--dry-run / IPERF_DRY_RUN" "$IPERF_DRY_RUN"
    _check_switch "--allow-shared-remote-dir / IPERF_ALLOW_SHARED_REMOTE_DIR / allow_shared_remote_dir= in the plan" "$IPERF_ALLOW_SHARED_REMOTE_DIR"
    _check_switch "--overlay / IPERF_OVERLAY" "$IPERF_OVERLAY"
    _check_switch "--overlay-append / IPERF_OVERLAY_APPEND" "$IPERF_OVERLAY_APPEND"
    _check_switch "--overlay-reduce / IPERF_OVERLAY_REDUCE" "$IPERF_OVERLAY_REDUCE"
    _check_switch "--overlay-no-meta / IPERF_OVERLAY_META" "$IPERF_OVERLAY_META"
    return 0
}

# _validate_overlay CMD: the --overlay-* values, checked with the others at
# startup (IO-037), with exit 2 and before any host is contacted. Until then
# export-overlay checked them itself, some after logging where it was
# writing and --overlay-window not at all (a Python traceback), and in a run
# that was the end of the round: the error came after every test had run.
_validate_overlay() {
    local LC_ALL=C run
    [ -z "$IPERF_OVERLAY_WINDOW" ] \
        || _validate_uint "IPERF_OVERLAY_WINDOW / --overlay-window" "$IPERF_OVERLAY_WINDOW" 0
    [ -z "$IPERF_OVERLAY_LINE_RATE" ] \
        || _validate_uint "IPERF_OVERLAY_LINE_RATE / --overlay-line-rate" "$IPERF_OVERLAY_LINE_RATE" 1
    # Empty: the format follows --overlay-out's extension, always one of these.
    case "$IPERF_OVERLAY_FORMAT" in
        ''|tsv|ndjson) ;;
        *) _value_refused "--overlay-format / IPERF_OVERLAY_FORMAT" "$IPERF_OVERLAY_FORMAT" \
               "expected 'tsv' or 'ndjson'" ;;
    esac
    # The run= label goes onto every sample line, so what the export refuses
    # is refused here: whitespace or '"' once the ends are trimmed.
    run="${IPERF_OVERLAY_RUN#"${IPERF_OVERLAY_RUN%%[![:space:]]*}"}"
    run="${run%"${run##*[![:space:]]}"}"
    case "$run" in
        *[[:blank:]$'\r\n'\"]*)
            _value_refused "--overlay-run / IPERF_OVERLAY_RUN" "$IPERF_OVERLAY_RUN" \
                "the label is written onto every sample line, so it can hold no whitespace or '\"'" ;;
    esac
    # A map naming no file, when an overlay was asked for.
    if [ -n "$IPERF_OVERLAY_MAP" ] && [ ! -f "$IPERF_OVERLAY_MAP" ] \
       && { [ "$IPERF_OVERLAY" = "1" ] || [ "${1:-}" = "export-overlay" ]; }; then
        _flag_die "--overlay-map / IPERF_OVERLAY_MAP: no such file: $(_shown "$IPERF_OVERLAY_MAP"). Nothing was run and no host was contacted."
    fi
    return 0
}

# Split-NIC fleets: if --bind is set but --server-bind is not, mirror
# --bind to the server side so the daemon only accepts on the data-plane
# NIC. Otherwise a misrouted client connection would land on a daemon
# happily listening on 0.0.0.0 and we'd quietly measure the wrong NIC.
# An empty --server-bind is one not given, so it follows --bind too. To
# keep the daemons on every address while the clients bind, give
# --server-bind the word 'any' (IPERF_SERVER_BIND=any, server_bind=any in
# the plan): the daemons then start without -B, and the clients bind and
# dial as --bind says (shared_tools IO-033). 'any' is never matched as a
# pattern. _SERVER_BIND_GIVEN is --server-bind as given, before the copy.
_SERVER_BIND_GIVEN="$IPERF_SERVER_BIND"
if [ -n "$IPERF_BIND" ] && [ -z "$IPERF_SERVER_BIND" ]; then
    IPERF_SERVER_BIND="$IPERF_BIND"
fi

# _server_bind_pattern: the pattern the daemons bind with, --server-bind's
# (the --bind pattern when it follows), or nothing for 'any'.
_server_bind_pattern() {
    [ "$_SERVER_BIND_GIVEN" = any ] || printf '%s' "$IPERF_SERVER_BIND"
}

# Build the optional iperf2 client-arg string (-b/-l/-w/-M/-N) once at
# startup. Empty if no perf knobs were set; otherwise something like
# "-b 1g -l 128K -N". Pass-through; iperf2 validates the values -- and
# reads their suffixes by case (k/m/g decimal, K/M/G binary), which only
# export-overlay's iperf_achieved has to reproduce (target_mbps).
_iperf_extra_args() {
    local parts=()
    [ -n "$IPERF_BANDWIDTH" ]   && parts+=("-b" "$IPERF_BANDWIDTH")
    [ -n "$IPERF_LENGTH" ]      && parts+=("-l" "$IPERF_LENGTH")
    [ -n "$IPERF_WINDOW" ]      && parts+=("-w" "$IPERF_WINDOW")
    [ -n "$IPERF_MSS" ]         && parts+=("-M" "$IPERF_MSS")
    [ "$IPERF_NO_NAGLE" = "1" ] && parts+=("-N")
    printf '%s' "${parts[*]}"
}

#------------------------------------------------------------------------------
# Quoting for the remote shell
#
# Every value that is pasted into a command a host runs -- an ssh_run
# snippet or a generated run script -- goes through one of these, so it
# reaches the host as the literal value it is, whatever it holds: a quote,
# ';', '$(...)', a backtick, a glob, a newline. Nothing is refused here,
# and a value made only of ordinary characters is written exactly as
# before, so the generated text does not change for it. POSIX single
# quotes (each ' becomes '\''), not bash's printf %q, because a host's
# login shell may be plain sh.
#
#   _shq  VALUE   a whole quoted word:          'a b'
#   _sqin VALUE   for inside '...' already:     a b, with ' as '\''
#   _dqin VALUE   for inside "..." already: as is when nothing in it is
#                 special there; otherwise "'...'" (close, quote, reopen)
#   _bare VALUE   where a value used to stand unquoted: as is when it is
#                 only [A-Za-z0-9._/:,+=@%^-] characters; else _shq
#   _cmt  VALUE   for a '#' comment line: newlines become spaces
#
# _sqin_to and _dqin_to VAR VALUE set VAR instead of printing, with no
# subshell: for the loops that run once per pair of hosts (N^2 at fleet
# scale), and wherever the result is not the end of a quoted word, since
# "$(...)" would drop a value's trailing newlines ('/x/keep<newline>' must
# not become '/x/keep'). _shq, _dqin and _bare always end in a quote or
# hold no newline, so they are safe in "$(...)".
#
# Byte by byte (LC_ALL=C): in GBK, Big5 or Shift_JIS a backtick or a
# backslash can be the second byte of a character, and a locale-aware
# match would not see it. The ' -> '\'' replacement comes from a variable:
# bash 4.2 kept the backslashes of a literal one, giving \'\'\'.
#------------------------------------------------------------------------------
_SQ_ESC="'\\''"
_sqin_to() { local LC_ALL=C; printf -v "$1" '%s' "${2//\'/$_SQ_ESC}"; }
_sqin() { local __q; _sqin_to __q "$1"; printf '%s' "$__q"; }
_shq()  { local __q; _sqin_to __q "$1"; printf "'%s'" "$__q"; }
_dqin_to() {
    local LC_ALL=C __q
    case "$2" in
        *[\"\$\`\\]*|*$'\n'*|*$'\r'*) _sqin_to __q "$2"; printf -v "$1" "\"'%s'\"" "$__q" ;;
        *) printf -v "$1" '%s' "$2" ;;
    esac
}
_dqin() { local __d; _dqin_to __d "$1"; printf '%s' "$__d"; }
_bare() {
    local LC_ALL=C
    case "$1" in
        ''|*[!A-Za-z0-9._/:,+=@%^-]*) _shq "$1" ;;
        *) printf '%s' "$1" ;;
    esac
}
# _cmt is defined with the plan helpers at the top: the number checks need it.

#------------------------------------------------------------------------------
# The remote work dir guard (shared_tools IO-003).
#
# _remote_dir_guard HOST [create]  prints a POSIX sh snippet that, on the
# host, makes sure REMOTE_DIR is safe to write into before anything is
# written there or run from there:
#   * with 'create', a REMOTE_DIR that does not exist yet is made private,
#     mkdir -m 700 (parents, if any, get the login shell's umask as before);
#   * it must then be a real directory -- not a symlink, not a file;
#   * owned by the SSH user (uid as `id -u` reports it);
#   * and writable by nobody else: no group-write, no other-write bit.
#     IPERF_ALLOW_SHARED_REMOTE_DIR=1 (--allow-shared-remote-dir) relaxes
#     the group-write rule only, for a group-shared NFS directory; the
#     symlink, owner and other-write rules always hold.
# On a failure the snippet prints one ERROR line naming the directory, its
# owner and its mode, and exits 1, so nothing after it runs on that host.
# Without 'create' a missing REMOTE_DIR is left alone (the command that
# follows fails on its own, as it always did).
#
# Why: the default /tmp/iperf_orchestrator is a name any user on a host can
# create first. Another user who owns it, or can write to it, can plant a
# symlink where distribute-scripts writes (overwriting the SSH user's file
# at its other end) or swap a run script before run-tests runs it as the
# SSH user. ls -ldn / ls -ld rather than stat: stat's flags differ between
# GNU and BSD, and the hosts may be either.
#------------------------------------------------------------------------------
_remote_dir_guard() {
    local host="$1" create="${2:-}" d="$REMOTE_DIR" hq
    # "dir/" names the target of a symlink "dir"; test the link itself.
    while [ "${#d}" -gt 1 ] && [ "${d%/}" != "$d" ]; do d="${d%/}"; done
    _dqin_to hq "$host"
    # One line, ending in "; ", so a caller writes "$(_remote_dir_guard
    # HOST)rm -f ..." and the whole command stays one line in -v output.
    local g
    g="_iod=$(_shq "$d"); _ioshared=$(_bare "$IPERF_ALLOW_SHARED_REMOTE_DIR"); "
    if [ "$create" = "create" ]; then
        g+="if [ ! -e \"\$_iod\" ] && [ ! -L \"\$_iod\" ]; then mkdir -p -m 700 -- \"\$_iod\" || { echo \"ERROR: $hq: could not create REMOTE_DIR \$_iod\" >&2; exit 1; }; fi; "
    fi
    g+="if [ -e \"\$_iod\" ] || [ -L \"\$_iod\" ]; then "
    g+="if [ -L \"\$_iod\" ] || [ ! -d \"\$_iod\" ]; then echo \"ERROR: $hq: REMOTE_DIR \$_iod is a symlink or not a directory (\$(ls -ld -- \"\$_iod\" 2>/dev/null | cut -c1-10)); refusing to use it\" >&2; exit 1; fi; "
    g+="_iom=\$(ls -ldn -- \"\$_iod\" | awk 'NR==1{print \$1}'); _iou=\$(ls -ldn -- \"\$_iod\" | awk 'NR==1{print \$3}'); "
    g+="_ioo=\$(ls -ld -- \"\$_iod\" | awk 'NR==1{print \$3}'); _ioid=\$(id -u); _iobad=''; "
    g+="[ \"\$_iou\" = \"\$_ioid\" ] || _iobad='it is not owned by the SSH user'; "
    g+="case \"\$_iom\" in ????????w*) _iobad=\"\${_iobad:+\$_iobad; }others can write to it\" ;; esac; "
    g+="if [ \"\$_ioshared\" != 1 ]; then case \"\$_iom\" in ?????w*) _iobad=\"\${_iobad:+\$_iobad; }its group can write to it\" ;; esac; fi; "
    g+="if [ -n \"\$_iobad\" ]; then echo \"ERROR: $hq: REMOTE_DIR \$_iod is owned by \$_ioo (uid \$_iou), mode \$_iom; the SSH user is uid \$_ioid: \$_iobad. Refusing to write to it or run from it: remove it, chmod go-w it, or pick another --remote-dir (a group-shared one needs --allow-shared-remote-dir)\" >&2; exit 1; fi; "
    g+="fi; "
    printf '%s' "$g"
}

#------------------------------------------------------------------------------
# What clean, cleanup, all and run may delete (shared_tools IO-004).
#
# They used to run `rm -rf "$REMOTE_DIR"` on every host, whatever the value
# was: IO-001 deleted a user's whole home directory with
# `--remote-dir /home/victim clean`. Now two checks stand in front of it.
#
# _remote_dir_removal_problem DIR  (here, before any host is contacted)
#   prints why DIR can never be the tool's own work dir and returns 1, or
#   prints nothing and returns 0. Refused: an empty value, '/', a top-level
#   directory (/tmp, /home, /usr), anything starting with '~' (the hosts get
#   it quoted, so it is never expanded), a '..' component, the login
#   directory itself ('.', './'), a home directory by its shape
#   (<anything>/home/<user>, <anything>/Users/<user>, /root, /var/root), and
#   this machine's $HOME or a directory above it.
#
# _remote_dir_remove HOST  prints the POSIX sh snippet that does the removal
#   on the host, after _remote_dir_guard (a real directory, owned by the SSH
#   user, not writable by others). It refuses, removing nothing, when the
#   directory is (or holds) the SSH user's own home, or when it holds
#   anything the tool does not write there: only the names below, as plain
#   files or symlinks. It looks up no other account (IO-013). Then
#   it removes those files and the directory itself (rmdir: nothing else
#   could have been in it). A REMOTE_DIR that does not exist is left alone.
#------------------------------------------------------------------------------
_REMOTE_DIR_OWN_FILES='run_iperf_*.sh .run_iperf_*.tmp iperf_test_*.log iperf_run_*.status iperf_run_*.sid iperf_server_*.log iperf_daemon_*.pid iperf_daemon_*.log cpu_*.log _results_*.tar.gz _iperf_files_*.list'

_remote_dir_removal_problem() {
    local d="$1" part dn="" home_n=""
    local -a parts=() out=()
    if [ -z "$d" ]; then echo "it is empty"; return 1; fi
    case "$d" in
        "~"*) echo "it starts with '~', which the hosts never expand (give the path itself)"; return 1 ;;
    esac
    # Split on '/', dropping empty and '.' components; refuse '..'. read -d ''
    # keeps the here-string's own newline on the last word: drop it (and only
    # it -- a newline that is part of the value stays).
    IFS=/ read -r -d '' -a parts <<< "$d" || true
    [ "${#parts[@]}" -gt 0 ] && parts[${#parts[@]}-1]="${parts[${#parts[@]}-1]%$'\n'}"
    for part in ${parts[@]+"${parts[@]}"}; do
        case "$part" in
            ''|.) ;;
            ..) echo "it has a '..' component"; return 1 ;;
            *) out+=("$part"); dn+="/$part" ;;
        esac
    done
    local n=${#out[@]}
    if [ "${d:0:1}" != "/" ]; then
        [ "$n" -gt 0 ] && return 0
        echo "it is the SSH user's login (home) directory"; return 1
    fi
    if [ "$n" -eq 0 ]; then echo "it is the root directory"; return 1; fi
    if [ "$n" -eq 1 ]; then echo "it is a top-level directory ($dn)"; return 1; fi
    case "$dn" in
        /root|/var/root) echo "it is root's home directory"; return 1 ;;
    esac
    case "${out[$((n-2))]}" in
        home|Users) echo "it looks like a home directory (/${out[$((n-2))]}/<user>)"; return 1 ;;
    esac
    # This machine's $HOME, and anything above it, normalised the same way.
    if [ "${HOME:0:1}" = "/" ]; then
        local -a hp=()
        IFS=/ read -r -a hp <<< "$HOME" || true
        for part in ${hp[@]+"${hp[@]}"}; do
            case "$part" in ''|.) ;; *) home_n+="/$part" ;; esac
        done
        case "$home_n/" in
            "$dn"/*) echo "it is \$HOME on this machine, or a directory above it"; return 1 ;;
        esac
    fi
    return 0
}

# _require_removable_remote_dir CMD: die before any host is contacted when
# REMOTE_DIR can never be the tool's own work dir.
_require_removable_remote_dir() {
    local why
    if ! why=$(_remote_dir_removal_problem "$REMOTE_DIR"); then
        die "$1: refusing to delete REMOTE_DIR '$(_cmt "$REMOTE_DIR")': $why. No host was contacted and nothing was removed. Give --remote-dir a directory of the tool's own (default /tmp/iperf_orchestrator)."
    fi
}

_remote_dir_remove() {
    local host="$1" hq s
    _dqin_to hq "$host"
    s="$(_remote_dir_guard "$host")"
    s+="if [ -e \"\$_iod\" ]; then "
    # pwd -P then '.', so a trailing newline in the path survives \$(...).
    s+="_ioreal=\$(cd -- \"\$_iod\" 2>/dev/null && { pwd -P; echo .; }) || { echo \"ERROR: $hq: cannot enter REMOTE_DIR \$_iod; nothing removed\" >&2; exit 1; }; _ioreal=\${_ioreal%?}; _ioreal=\${_ioreal%?}; "
    s+="[ \"\$_ioreal\" != / ] || { echo \"ERROR: $hq: REMOTE_DIR \$_iod is the root directory; nothing removed\" >&2; exit 1; }; "
    # The SSH user's own home (the \$HOME sshd set, so no account lookup):
    # refuse the dir if it is that home or holds it. No other account is
    # looked at (IO-013): listing every account (getent passwd) and entering
    # every home could take minutes, or never end, on a host whose accounts
    # come from LDAP or whose homes are automounted. Another user's home is
    # still refused: the guard above needs the dir to be the SSH user's, and
    # a home holds files the tool does not write (the check below).
    s+="_iohit=''; _ioh=\$(cd 2>/dev/null && pwd -P) || _ioh=''; "
    s+="if [ -n \"\$_ioh\" ]; then case \"\$_ioh/\" in \"\$_ioreal\"/*) _iohit=\$_ioh ;; esac; fi; "
    s+="if [ -n \"\$_iohit\" ]; then echo \"ERROR: $hq: REMOTE_DIR \$_iod is, or holds, the home directory \$_iohit; refusing to delete it (nothing removed)\" >&2; exit 1; fi; "
    # A daemon start-servers started from here and still running would be
    # left with no pid file, and stop-servers stops nothing else (IO-006).
    s+="for _iopf in \"\$_iod\"/iperf_daemon_*.pid; do [ -f \"\$_iopf\" ] || continue; _iop=\$(cat \"\$_iopf\" 2>/dev/null); "
    s+="case \"\$_iop\" in ''|*[!0-9]*) continue ;; esac; "
    s+="_ioa=\$(tr '\\0' ' ' 2>/dev/null < /proc/\$_iop/cmdline || ps -o args= -p \"\$_iop\" 2>/dev/null); "
    s+="case \"\$_ioa\" in *'iperf -p '*) echo \"ERROR: $hq: the iperf daemon started from REMOTE_DIR \$_iod (pid \$_iop, \${_iopf##*/}) is still running; run stop-servers first (nothing removed)\" >&2; exit 1 ;; esac; done; "
    # Anything the tool does not write there stops the removal.
    s+="_ioforeign=''; for _ioe in \"\$_iod\"/* \"\$_iod\"/.[!.]* \"\$_iod\"/..?*; do "
    s+="[ -e \"\$_ioe\" ] || [ -L \"\$_ioe\" ] || continue; _iob=\${_ioe##*/}; "
    s+="case \"\$_iob\" in ${_REMOTE_DIR_OWN_FILES// /|}) if [ -f \"\$_ioe\" ] || [ -L \"\$_ioe\" ]; then continue; fi ;; esac; "
    s+="_ioforeign=\"\$_ioforeign \$_iob\"; done; "
    s+="if [ -n \"\$_ioforeign\" ]; then echo \"ERROR: $hq: REMOTE_DIR \$_iod holds files iperf-orchestrator did not write:\$_ioforeign. Refusing to delete it (nothing removed); move them out, or pick another --remote-dir\" >&2; exit 1; fi; "
    s+="(cd -- \"\$_iod\" && rm -f -- $_REMOTE_DIR_OWN_FILES) || exit 1; "
    s+="rmdir -- \"\$_iod\" 2>/dev/null || [ ! -e \"\$_iod\" ] || { echo \"ERROR: $hq: could not remove REMOTE_DIR \$_iod (something new appeared in it?)\" >&2; exit 1; }; "
    s+="fi; "
    printf '%s' "$s"
}

IPERF_EXTRA_ARGS=$(_iperf_extra_args)
# The same arguments for a host's shell: split into words on whitespace
# exactly as the unquoted expansion always did (so '-b "1g -N"' still
# means two words), but each word _bare-quoted, so a ';' or '$(...)'
# inside a value stays part of the value instead of running on the host.
_iperf_extra_args_q() {
    local -a words=()
    local w out=""
    read -r -d '' -a words <<< "$IPERF_EXTRA_ARGS" || true
    for w in ${words[@]+"${words[@]}"}; do out+="$(_bare "$w") "; done
    printf '%s' "${out% }"
}
IPERF_EXTRA_ARGS_Q=$(_iperf_extra_args_q)

# Run ID + results directory.
#
# Each invocation that produces output writes to "$RESULTS_BASE/$RUN_ID/".
# Read-side commands (status, parse-csv, parse-cpu, make-pivot, make-heatmap,
# results-summary) default to following the "latest" symlink under
# $RESULTS_BASE if --run-id wasn't given.
#
# Auto-generation of $RUN_ID is deferred to when a write-side command first
# needs it (see _ensure_run_id), so just running `--help` or `status` or a
# read-side command never creates an empty results subdirectory.
_default_run_id() { date '+%Y-%m-%d_%H-%M-%S'; }

_ensure_run_id() {
    if [ -z "$RUN_ID" ]; then
        # A run started in the same second as another (or after one that
        # failed part way) gets a directory of its own: the first free name
        # of <timestamp>, <timestamp>_2, _3, ..., claimed by a mkdir without
        # -p, which only one of two commands started together can win
        # (IO-078). An explicit --run-id addresses that run as before. A dry
        # run claims nothing under RESULTS_BASE (IO-036).
        local base n=1
        base="$(_default_run_id)"
        RUN_ID="$base"
        if [ "${IPERF_DRY_RUN:-0}" != "1" ]; then
            mkdir -p "$RESULTS_BASE" 2>/dev/null || true
            until mkdir "$RESULTS_BASE/$RUN_ID" 2>/dev/null; do
                [ -e "$RESULTS_BASE/$RUN_ID" ] || [ -L "$RESULTS_BASE/$RUN_ID" ] \
                    || die "cannot create the run directory $RESULTS_BASE/$RUN_ID"
                n=$((n + 1))
                RUN_ID="${base}_$n"
            done
        fi
    fi
    RESULTS_DIR="$RESULTS_BASE/$RUN_ID"
    # A dry run leaves RESULTS_BASE and its latest link alone (IO-036): what
    # it writes (the run scripts, its logs) goes to a directory of its own,
    # made once per invocation and named in its output.
    if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
        if [ -z "${_DRY_RUN_DIR:-}" ]; then
            _DRY_RUN_DIR=$(mktemp -d "${TMPDIR:-/tmp}/iperf-orch-dry-run-XXXXXX") || die "mktemp failed"
            log "--dry-run: no run directory under $RESULTS_BASE, and latest stays where it is; this dry run writes its files to $_DRY_RUN_DIR"
        fi
        RESULTS_DIR="$_DRY_RUN_DIR"
    fi
    LOGS_DIR="$RESULTS_DIR/logs"
    SCRIPTS_DIR="$RESULTS_DIR/scripts"
    mkdir -p "$RESULTS_DIR" "$LOGS_DIR" "$SCRIPTS_DIR"
    [ -z "${_DRY_RUN_DIR:-}" ] || return 0
    # Update the latest symlink to point at this run. Best effort: a
    # non-symlink "latest" (a file or directory the user created by hand)
    # is left alone with a warning.
    local link="$RESULTS_BASE/latest"
    if [ -L "$link" ] || [ ! -e "$link" ]; then
        ln -sfn "$RUN_ID" "$link" 2>/dev/null || true
    fi
}

# Resolve $RESULTS_DIR for read-side commands. Order:
#   1. explicit --run-id <id>                -> $RESULTS_BASE/<id>
#   2. $RESULTS_BASE/latest symlink target   -> use it
#   3. else: error with a hint
_resolve_existing_run() {
    # Always follow the 'latest' symlink so each command picks up
    # whatever create-scripts most recently wrote. --run-id (set
    # _RUN_ID_EXPLICIT=1) is the only way to pin a different run.
    if [ -n "${_DRY_RUN_DIR:-}" ]; then
        # This invocation's dry run wrote its files here (_ensure_run_id).
        RESULTS_DIR="$_DRY_RUN_DIR"
    elif [ "${_RUN_ID_EXPLICIT:-0}" = "1" ] && [ -n "$RUN_ID" ]; then
        RESULTS_DIR="$RESULTS_BASE/$RUN_ID"
    elif [ -L "$RESULTS_BASE/latest" ] || [ -d "$RESULTS_BASE/latest" ]; then
        local real
        real=$(readlink "$RESULTS_BASE/latest" 2>/dev/null || echo "latest")
        RUN_ID="$real"
        RESULTS_DIR="$RESULTS_BASE/$RUN_ID"
    else
        die "no results found at $RESULTS_BASE; run 'create-scripts' first or pass --run-id <id>"
    fi
    LOGS_DIR="$RESULTS_DIR/logs"
    SCRIPTS_DIR="$RESULTS_DIR/scripts"
    [ -d "$RESULTS_DIR" ] || die "results directory not found: $RESULTS_DIR"
    mkdir -p "$LOGS_DIR" 2>/dev/null || true
}

# Server list resolution. Priority: --servers / IPERF_SERVERS env; else
# the plan's hosts; else "servers.txt" next to the script (in the current
# directory for the installed command, which passes it as
# IPERF_ORCH_DEFAULT_SERVERS). Read commands also accept the file passed
# via the global flag.
_DEFAULT_SERVERS="${IPERF_ORCH_DEFAULT_SERVERS:-$SCRIPT_DIR/servers.txt}"
_resolve_server_list() {
    if [ -z "$SERVER_LIST_FILE" ]; then
        if [ -f "$_DEFAULT_SERVERS" ]; then
            SERVER_LIST_FILE="$_DEFAULT_SERVERS"
        fi
    fi
}
_resolve_server_list

# Logging targets: written into the active run's logs/ dir when a write
# command has called _ensure_run_id; otherwise echoed-only. The logging
# functions below tolerate $LOGS_DIR being unset.
LOGS_DIR="${LOGS_DIR:-}"
RESULTS_DIR="${RESULTS_DIR:-}"
SCRIPTS_DIR="${SCRIPTS_DIR:-}"
_DRY_RUN_DIR=""   # set by _ensure_run_id under --dry-run (IO-036)

#------------------------------------------------------------------------------
# Logging
#------------------------------------------------------------------------------
# The -v trace (vlog) and the --dry-run lines (IO-036) go to file descriptor
# 3: this invocation's own error output, whatever a caller has done with 1
# and 2 (IO-030). A host's answer
# is read from ssh_run's standard output, its error output thrown away, and
# a test round's output goes to that host's log; the trace was on the
# standard output and became part of both. parallel_hosts gives each worker
# a buffer of its own for it, replayed in server-list order, and ssh and scp
# run with fd 3 closed, so nothing they leave running holds it open.
exec 3>&2
ts()    { date '+%Y-%m-%d %H:%M:%S'; }
_log_to_file() {
    # Append to $LOGS_DIR/orchestrator.log only if a write command has
    # established a logs directory. Read-only commands skip the file
    # write so they don't create empty directories.
    [ -n "${LOGS_DIR:-}" ] && [ -d "${LOGS_DIR}" ] || return 0
    printf '%s\n' "$1" >> "$LOGS_DIR/orchestrator.log"
}
log() {
    local line="[$(ts)] $*"
    _log_to_file "$line"
    [ "${IPERF_VERBOSITY:-1}" -ge 1 ] && echo "$line"
    return 0
}
vlog() {
    local line="[$(ts)] $*"
    _log_to_file "$line"
    [ "${IPERF_VERBOSITY:-1}" -ge 2 ] && echo "$line" >&3
    return 0
}
warn()  { local line="[$(ts)] WARN: $*";  _log_to_file "$line"; echo "$line" >&2; }
err()   { local line="[$(ts)] ERROR: $*"; _log_to_file "$line"; echo "$line" >&2; }
die()   { err "$*"; exit 1; }

#------------------------------------------------------------------------------
# Hostname sanitization
#
# Hostnames go into filenames at many places: run_<host>.sh, run_<host>.log,
# iperf_test_<src>_to_<dst>.log, cpu_<host>.log, iperf_daemon_<host>_<port>.log,
# iperf_run_<host>.status. Most names round-trip fine, but bracketed IPv6
# (`[fe80::1]`) and rare hostnames containing `:` or `/` produce filenames
# that confuse glob patterns and FAT/Windows-mounted shares. We replace
# those characters with `_` for the on-disk name only -- the original
# hostname is preserved inside file headers (`# pair_a=...`, `# host=...`)
# so the analysis tooling sees the real value.
#
# Idempotent on plain DNS / IPv4 names.
#------------------------------------------------------------------------------
_sanitize_host() {
    printf '%s' "$1" | tr ':/[] \t' '_______'
}

#------------------------------------------------------------------------------
# Server list helpers
#------------------------------------------------------------------------------
read_servers() {
    if [ -z "$SERVER_LIST_FILE" ]; then
        die "no server list. Pass --servers <file> (or set IPERF_SERVERS, or place servers.txt next to the script)"
    fi
    [ -f "$SERVER_LIST_FILE" ] || die "server list not found: $SERVER_LIST_FILE"
    # Two accepted shapes. Plain: one host per line ('#' comments). Grid
    # (written by `gen --grid`, mx matrix.csv shape): a 'src\dst,...'
    # header row whose columns are the hosts, then one row per source
    # whose cells mark which directed pairs to test. Hosts here come from
    # the header; the cells are parsed separately by _load_pair_grid.
    local first
    first=$(sed -e 's/^[[:space:]]*//' "$SERVER_LIST_FILE" | grep -v -E '^(#|$)' | head -n1)
    case "$first" in
        'src\dst,'*)
            printf '%s\n' "${first#src\\dst,}" | tr ',' '\n' \
                | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | grep -v '^$'
            ;;
        *)
            # Strip blank lines, comments, and surrounding whitespace
            sed -e 's/[[:space:]]*#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
                "$SERVER_LIST_FILE" | grep -v '^$'
            ;;
    esac
}

#------------------------------------------------------------------------------
# Pair grid (partial mesh)
#
# When the server list is a grid ('src\dst,...' header), a non-empty cell
# enables that directed (row -> column) pair and a blank cell skips it --
# exactly matrix.csv's editing model: blank a cell to drop a flow, blank
# both cells to drop the pair entirely. A plain host list means full mesh.
#
# _load_pair_grid parses the grid once (cached per file) into:
#   _GRID_PRESENT       1 when the file is a grid
#   PAIR_OK[src|dst]    set when that directed pair is enabled
#   GRID_TX_COUNT[src]  how many directed pairs src originates
# pair_enabled() is the single lookup every mode goes through.
#------------------------------------------------------------------------------
_GRID_PRESENT=0
_GRID_LOADED=""

_load_pair_grid() {
    local f="$1"
    [ -n "$f" ] && [ -f "$f" ] || return 0
    [ "$_GRID_LOADED" = "$f" ] && return 0
    _GRID_LOADED="$f"
    _GRID_PRESENT=0
    declare -gA PAIR_OK=() GRID_TX_COUNT=()

    local first
    first=$(sed -e 's/^[[:space:]]*//' "$f" | grep -v -E '^(#|$)' | head -n1)
    case "$first" in 'src\dst,'*) ;; *) return 0 ;; esac
    _GRID_PRESENT=1

    local cols=() line cells=() src cell i cnt
    IFS=',' read -r -a cols <<< "$first"    # cols[0] is the src\dst label
    declare -A _col_set=()
    for ((i=1; i<${#cols[@]}; i++)); do _col_set["${cols[$i]}"]=1; done
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"   # ltrim
        case "$line" in ''|'#'*|'src\dst,'*) continue ;; esac
        IFS=',' read -r -a cells <<< "$line"
        src="${cells[0]//[[:space:]]/}"     # hosts never contain whitespace
        if [ -z "${_col_set[$src]:-}" ]; then
            warn "pair grid: row '$src' is not a header column; row ignored"
            continue
        fi
        cnt=0
        for ((i=1; i<${#cols[@]}; i++)); do
            cell="${cells[$i]:-}"
            cell="${cell//[[:space:]]/}"
            if [ -n "$cell" ] && [ "${cols[$i]}" != "$src" ]; then
                PAIR_OK["$src|${cols[$i]}"]=1
                cnt=$((cnt + 1))
            fi
        done
        GRID_TX_COUNT["$src"]=$cnt
    done < "$f"
}

pair_enabled() {
    # pair_enabled <src> <dst>: true when src should run iperf -c against
    # dst. Full mesh (no grid) enables everything.
    _load_pair_grid "$SERVER_LIST_FILE"
    [ "$_GRID_PRESENT" = "1" ] || return 0
    [ -n "${PAIR_OK["$1|$2"]:-}" ]
}

# Validate the server list once, when something needs hosts, before any
# script is generated or any host is contacted: it must exist, and every
# entry must be a host name or address (_host_ok), so a URL, a user@host,
# two names on one line or a name with a quote in it is refused here
# rather than failing at ssh (shared_tools IO-002). An entry listed twice,
# or two that would share file names, is refused too (IO-038).
_validate_server_list() {
    [ -n "$SERVER_LIST_FILE" ] && [ -f "$SERVER_LIST_FILE" ] \
        || die "no server list. Pass --servers <file> or set IPERF_SERVERS"
    local hosts h bad=()
    hosts=$(read_servers)
    if [ "${_IPERF_NO_VALUE_CHECKS:-0}" != 1 ]; then
        while IFS= read -r h; do
            if [ -n "$h" ] && ! _host_ok "$h"; then bad+=("$(_shown "$h")"); fi
        done <<< "$hosts"
        if [ "${#bad[@]}" -gt 0 ]; then
            local list="${bad[0]}" i
            for ((i = 1; i < ${#bad[@]}; i++)); do list+=", ${bad[$i]}"; done
            die "server list $(_cmt "$SERVER_LIST_FILE"): not a host name or address: $list ($_HOST_RULE). No host was contacted."
        fi
    fi
    # The same entry twice, or two entries that differ only where file
    # names have '_' (_sanitize_host: node:1 and node_1 both get
    # run_node_1_<run-id>.sh), would write over each other's run scripts and
    # logs. 2.13.2 warned about the first, and the run failed later in
    # create-scripts; it missed the second. Both are refused now, naming
    # every such entry (IO-038).
    local files key e n same list dup=() clash=() order=()
    local -A first=() all=()
    files=$(_sanitize_host "$hosts")
    while IFS= read -r h && IFS= read -r key <&3; do
        [ -n "$h" ] || continue
        if [ -z "${first[$key]+x}" ]; then
            first[$key]="$h"; all[$key]="$h"
        else
            [ "${all[$key]}" = "${first[$key]}" ] && order+=("$key")
            all[$key]+=$'\n'"$h"
        fi
    done <<< "$hosts" 3<<< "$files"
    for key in ${order[@]+"${order[@]}"}; do
        n=0 same=1 list=""
        while IFS= read -r e; do
            n=$((n + 1))
            [ "$e" = "${first[$key]}" ] || same=0
            list+="${list:+, }$(_shown "$e")"
        done <<< "${all[$key]}"
        if [ "$same" = 1 ]; then
            dup+=("$(_shown "${first[$key]}") ($n times)")
        elif [ "$n" -eq 2 ]; then
            clash+=("$list (both $(_shown "$key") in file names)")
        else
            clash+=("$list (all $(_shown "$key") in file names)")
        fi
    done
    if [ "${#dup[@]}" -gt 0 ] || [ "${#clash[@]}" -gt 0 ]; then
        local what="" i
        if [ "${#dup[@]}" -gt 0 ]; then
            what="the same entry more than once: ${dup[0]}"
            for ((i = 1; i < ${#dup[@]}; i++)); do what+=", ${dup[$i]}"; done
        fi
        if [ "${#clash[@]}" -gt 0 ]; then
            what+="${what:+; }entries that would share file names: ${clash[0]}"
            for ((i = 1; i < ${#clash[@]}; i++)); do what+="; ${clash[$i]}"; done
        fi
        die "server list $(_cmt "$SERVER_LIST_FILE"): $what. List each host once; file names turn ':', '/', '[', ']', spaces and tabs into '_', so no two entries may differ only there. No host was contacted."
    fi
}

#------------------------------------------------------------------------------
# SSH wrappers
#
# The destination always follows `--`, so an --ssh-user (or a plan's
# ssh_user=) that starts with '-' is a user name ssh refuses, never an
# option such as -oProxyCommand=... that would run on THIS machine.
#
# IPv6 literals: ssh wants the bare address (it does not strip brackets,
# so user@[fe80::1] fails to resolve), while scp splits user@host:path at
# the first colon unless the address is in brackets (user@2001:db8::1:/p
# goes to host "2001"). _ssh_host and _scp_host give each tool its form,
# so a server list may use either.
#------------------------------------------------------------------------------
_ssh_host() {
    case "$1" in
        \[*\]) local h="${1#\[}"; printf '%s' "${h%\]}" ;;
        *) printf '%s' "$1" ;;
    esac
}
_scp_host() {
    case "$1" in
        \[*\]) printf '%s' "$1" ;;
        *:*) printf '[%s]' "$1" ;;
        *) printf '%s' "$1" ;;
    esac
}

# A remote path scp may be given as it is: nothing in it means anything
# to a shell. scp before OpenSSH 9.0 (and scp -O) hands the remote path to
# the remote shell, where a '$(...)' or ';' in --remote-dir or --run-id
# would run; such a path goes over ssh + cat instead, quoted.
_scp_plain_path() {
    local LC_ALL=C
    case "$1" in
        ''|*[!A-Za-z0-9._/:,+=@%^~-]*) return 1 ;;
    esac
    return 0
}

ssh_run() {
    # ssh_run <host> <command...>
    local host="$1"; shift
    vlog "ssh $SSH_USER@$host: $*"
    if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
        echo "DRY-RUN ssh $SSH_USER@$host -- $*" >&3
        return 0
    fi
    # shellcheck disable=SC2086
    ssh $SSH_BATCH_OPTS -- "$SSH_USER@$(_ssh_host "$host")" "$@" 3>&-
}

# _dry_run_row HOST: the line a host check prints for HOST under --dry-run,
# which asks no host anything, in place of a verdict it did not get (IO-036).
_dry_run_row() { printf '%-30s DRY-RUN       not asked (--dry-run)\n' "$1"; }

scp_to() {
    # scp_to <local_src> <host> <remote_dst>
    # -v and --dry-run show the transport and host form actually used.
    local src="$1" host="$2" dst="$3"
    if ! _scp_plain_path "$dst"; then
        local cmd; cmd="cat > $(_shq "$dst")"
        vlog "ssh $SSH_USER@$host: $cmd < $src"
        if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
            echo "DRY-RUN ssh $SSH_USER@$host -- $cmd < $src" >&3
            return 0
        fi
        # shellcheck disable=SC2086
        ssh $SSH_BATCH_OPTS -- "$SSH_USER@$(_ssh_host "$host")" "$cmd" < "$src" 3>&-
        return
    fi
    local sh; sh=$(_scp_host "$host")
    vlog "scp $src -> $SSH_USER@$sh:$dst"
    if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
        echo "DRY-RUN scp $src -> $SSH_USER@$sh:$dst" >&3
        return 0
    fi
    # shellcheck disable=SC2086
    scp $SSH_BATCH_OPTS -- "$src" "$SSH_USER@$sh:$dst" >/dev/null 3>&-
}

scp_from() {
    # scp_from <host> <remote_src> <local_dst>
    local host="$1" src="$2" dst="$3"
    if ! _scp_plain_path "$src"; then
        local cmd; cmd="cat $(_shq "$src")"
        vlog "ssh $SSH_USER@$host: $cmd > $dst"
        if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
            echo "DRY-RUN ssh $SSH_USER@$host -- $cmd > $dst" >&3
            return 0
        fi
        # shellcheck disable=SC2086
        ssh $SSH_BATCH_OPTS -- "$SSH_USER@$(_ssh_host "$host")" "$cmd" > "$dst" 2>/dev/null 3>&- \
            || { rm -f -- "$dst"; return 1; }
        return 0
    fi
    local sh; sh=$(_scp_host "$host")
    vlog "scp $SSH_USER@$sh:$src -> $dst"
    if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
        echo "DRY-RUN scp $SSH_USER@$sh:$src -> $dst" >&3
        return 0
    fi
    # shellcheck disable=SC2086
    scp $SSH_BATCH_OPTS -- "$SSH_USER@$sh:$src" "$dst" >/dev/null 2>&1 3>&-
}

#------------------------------------------------------------------------------
# Capped-concurrency parallel host fan-out
#
# parallel_hosts <worker_fn>
#   Runs <worker_fn> <host> in the background for every host in the server
#   list, with at most $IPERF_SSH_JOBS concurrent workers. Each worker's stdout
#   and stderr are captured to a per-host buffer and replayed in original
#   server-list order after all workers finish, so output stays readable
#   even when 100 hosts are running in parallel. A worker's -v trace (fd 3)
#   has a buffer of its own, replayed to fd 3 just before that host's
#   output (IO-030).
#
#   Workers are subshells of this script and can call log()/warn(), use
#   ssh_run / scp_to / scp_from, etc. log() still appends to the central
#   orchestrator.log in real time via tee -a (POSIX guarantees PIPE_BUF-
#   sized atomic appends), so `tail -f` shows live progress while the
#   per-worker stdout/stderr is buffered for ordered replay.
#
#   The worker's exit status is recorded; PARALLEL_FAILED is set to the
#   list of hosts whose worker exited non-zero. Caller checks that array
#   instead of a return value.
#------------------------------------------------------------------------------
parallel_hosts() {
    local fn="$1"
    local jobs="$IPERF_SSH_JOBS"
    [ "$jobs" -lt 1 ] && jobs=1

    # read_servers calls die() when the list is missing, but we invoke
    # it inside a process substitution below -- its exit only kills
    # the subshell, so the parent would silently see an empty host
    # list. Check up front so the failure surfaces.
    if [ -z "$SERVER_LIST_FILE" ] || [ ! -f "$SERVER_LIST_FILE" ]; then
        die "no server list. Pass --servers <file> or set IPERF_SERVERS"
    fi

    local hosts=() h
    while IFS= read -r h; do
        [ -z "$h" ] && continue
        hosts+=("$h")
    done < <(read_servers)
    local n=${#hosts[@]}

    PARALLEL_FAILED=()
    [ "$n" -eq 0 ] && return 0

    # Cap effective parallelism at the host count; running 64 jobs for 4
    # hosts is just confusing log lines, not faster.
    if [ "$jobs" -gt "$n" ]; then
        jobs="$n"
    fi

    local tmpdir
    tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/iperf-orch-XXXXXX") || die "mktemp failed"

    local i running=0 pids=()
    for ((i=0; i<n; i++)); do
        if [ "$running" -ge "$jobs" ]; then
            wait -n 2>/dev/null || wait
            running=$((running - 1))
        fi
        (
            "$fn" "${hosts[$i]}" > "$tmpdir/$i.out" 2>&1 3> "$tmpdir/$i.trace"
            echo $? > "$tmpdir/$i.rc"
        ) &
        pids+=("$!")
        running=$((running + 1))
    done
    # Only this fan-out's workers: a bare `wait` would also wait for any
    # other background job of the caller's, such as a test round's ssh.
    # (A worker that `wait -n || wait` above already reaped is "not a
    # child" here: nothing to wait for, and nothing to say.)
    wait "${pids[@]}" 2>/dev/null
    # A signal with a trap ends a wait at once (a second Ctrl-C while the
    # interrupt handler is stopping the hosts, IO-041): wait again for any
    # worker still running, so its result is in before it is read.
    local p
    for p in "${pids[@]}"; do
        while kill -0 "$p" 2>/dev/null; do
            wait "$p" 2>/dev/null; [ $? -eq 127 ] && break    # not ours
        done
    done

    for ((i=0; i<n; i++)); do
        [ -s "$tmpdir/$i.trace" ] && cat "$tmpdir/$i.trace" >&3
        [ -s "$tmpdir/$i.out" ] && cat "$tmpdir/$i.out"
        local rc
        rc=$(cat "$tmpdir/$i.rc" 2>/dev/null)
        [ "${rc:-1}" -ne 0 ] && PARALLEL_FAILED+=("${hosts[$i]}")
    done
    rm -rf "$tmpdir"
}

# _fleet_failed MESSAGE: after a parallel_hosts fan-out, warn MESSAGE and
# name the hosts that failed, and return 1, when any did (shared_tools
# IO-008). The step commands (start-servers, stop-servers,
# distribute-scripts, collect-results, cleanup) end with it, so a script
# or CI job calling one sees a host failure in the exit status, not only
# in a WARN line. Returns 0, saying nothing, when every host succeeded.
_fleet_failed() {
    [ "${#PARALLEL_FAILED[@]}" -eq 0 ] && return 0
    local h list=""
    for h in "${PARALLEL_FAILED[@]}"; do list+="${list:+, }$(_cmt "$h")"; done
    warn "$1 ($list)"
    return 1
}

# The steps that failed on the way through a command that runs several
# (all and run since IO-045, process and summarize since IO-077): each as
# "step" or "step (host, host)". Such a command goes on past a failed step
# where it can, prints what it has, and then names them all in its last
# line and exits 1.
_STEP_FAILURES=()

# The hosts the last collect-results of this process could not collect from.
# all and run delete nothing there: their logs exist nowhere else (IO-079).
_COLLECT_FAILED=()
_ROUND_FAILED=()    # hosts whose part of the test round failed (run-tests)

# _step_failed STEP [HOST...]: record STEP as failed, on those hosts.
_step_failed() {
    local step="$1" h list=""; shift
    for h in "$@"; do list+="${list:+, }$(_cmt "$h")"; done
    _STEP_FAILURES+=("$step${list:+ ($list)}")
}

# _steps_failed_since N WHO: when steps were recorded from the Nth on,
# warn one line naming each, as WHO's last word, and return 1.
_steps_failed_since() {
    local i list=""
    for ((i = $1; i < ${#_STEP_FAILURES[@]}; i++)); do
        list+="${list:+; }${_STEP_FAILURES[$i]}"
    done
    [ -n "$list" ] || return 0
    warn "$2: $(( ${#_STEP_FAILURES[@]} - $1 )) step(s) failed: $list"
    return 1
}

#------------------------------------------------------------------------------
# Peer data-plane IP resolution
#
# When the SSH/login IP differs from the iperf data-plane NIC, plain
# `iperf -c <login_ip>` either rides the wrong NIC (kernel routes the
# login IP over the management interface) or fails outright if the peer
# daemon is bound to its data-plane IP via --server-bind. The fix is to
# connect to each peer's data-plane IP directly. We discover them once,
# up front, by SSHing to every host (via its login IP) and running the
# same substring against its `ip -o -4 addr show` output.
#
# _resolve_peer_bind_ips PATTERN [FLAG]: sets the global associative array
# PEER_BIND_IPS keyed by login-IP (as in servers.txt) -> the IPv4 PATTERN
# finds there. Aborts up front if any host lacks a matching interface so
# the operator can fix the pattern before we launch a full mesh of broken
# tests. FLAG (default --bind) is the flag its messages name.
_resolve_peer_bind_ips() {
    declare -gA PEER_BIND_IPS=()
    local pattern="$1" flag="${2:---bind}"
    [ -z "$pattern" ] && return 0

    if [ -z "$SERVER_LIST_FILE" ] || [ ! -f "$SERVER_LIST_FILE" ]; then
        die "no server list. Pass --servers <file> or set IPERF_SERVERS"
    fi

    local hosts=() h
    while IFS= read -r h; do
        [ -z "$h" ] && continue
        hosts+=("$h")
    done < <(read_servers)
    local n=${#hosts[@]}
    [ "$n" -eq 0 ] && return 0

    log "Resolving peer data-plane IPs for $flag '$pattern' (parallel x$IPERF_SSH_JOBS)..."

    local tmpdir
    tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/iperf-orch-bind-XXXXXX") || die "mktemp failed"

    local jobs=$IPERF_SSH_JOBS
    [ "$jobs" -gt "$n" ] && jobs=$n

    local i running=0
    for ((i=0; i<n; i++)); do
        if [ "$running" -ge "$jobs" ]; then
            wait -n 2>/dev/null || wait
            running=$((running - 1))
        fi
        (
            ssh_run "${hosts[$i]}" "
                BIND_RAW=$(_shq "$pattern")
                command -v ip >/dev/null 2>&1 || { echo NO-IP; exit 0; }
                _line=\$(ip -o -4 addr show 2>/dev/null | grep -F -- \"\$BIND_RAW\" | head -n1)
                [ -n \"\$_line\" ] || exit 1
                echo \"\$_line\" | awk '{print \$4}' | cut -d/ -f1
            " > "$tmpdir/$i.ip" 2>/dev/null 3> "$tmpdir/$i.trace"
        ) &
        running=$((running + 1))
    done
    wait

    local missing=() noip=() ip
    for ((i=0; i<n; i++)); do
        # The -v trace, in server-list order; never part of the address.
        [ -s "$tmpdir/$i.trace" ] && cat "$tmpdir/$i.trace" >&3
        # A dry run asked no host: there is no address to read (IO-036).
        [ "${IPERF_DRY_RUN:-0}" = "1" ] && continue
        ip=$(tr -d '[:space:]' < "$tmpdir/$i.ip" 2>/dev/null)
        if [ "$ip" = NO-IP ]; then
            noip+=("${hosts[$i]}")
        elif [ -z "$ip" ]; then
            missing+=("${hosts[$i]}")
        else
            PEER_BIND_IPS["${hosts[$i]}"]=$ip
            vlog "  ${hosts[$i]}: '$pattern' -> $ip"
        fi
    done
    rm -rf "$tmpdir"
    if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
        log "--dry-run: no host was asked for its '$pattern' address; the run scripts it writes connect to the login addresses"
    fi

    # Without 'ip' nothing can match: say so rather than blame the pattern.
    if [ "${#noip[@]}" -gt 0 ]; then
        die "$flag '$pattern' needs the 'ip' command, which is not on host(s): ${noip[*]}"
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
        die "$flag '$pattern': no interface matched on host(s): ${missing[*]}. Check that the pattern matches a line in 'ip -o -4 addr show' on each host."
    fi
}

# _resolve_dial_ips: the up-front resolution before a run. PEER_BIND_IPS
# gets the address each client dials on a peer, which is where the peer's
# daemon listens (shared_tools IO-039): its --server-bind address when
# that has a pattern of its own, else its --bind address (the daemons
# follow --bind, or listen on every address with --server-bind any). The
# clients bind their source with --bind on every host, so that pattern is
# checked on every host too: either one matching nothing stops the run.
_resolve_dial_ips() {
    local sb; sb=$(_server_bind_pattern)
    if [ -n "$sb" ] && [ "$sb" != "$IPERF_BIND" ]; then
        _resolve_peer_bind_ips "$IPERF_BIND"
        _resolve_peer_bind_ips "$sb" --server-bind
    else
        _resolve_peer_bind_ips "$IPERF_BIND"
    fi
}

#------------------------------------------------------------------------------
# Balanced pair assignment
#
# For each unordered pair {a, b} we need to pick exactly one endpoint to
# act as the iperf2 client. The naive "lex-smaller is always the client"
# rule gives huge load imbalance: the alphabetically-first host runs N-1
# clients, the last runs 0. Bad for fan-out, bad for the lex-first host's
# uplink, and (in parallel mode) it means the lex-first host carries far
# more outbound traffic than anyone else.
#
# The fix is the parity rule on host indices: for a pair with indices i,j,
# the client is the smaller index when i+j is even, the larger when i+j
# is odd. This guarantees every host runs roughly (N-1)/2 clients:
#   - N odd:   every host runs exactly (N-1)/2 clients (perfectly balanced)
#   - N even:  every host runs (N-2)/2 or N/2 clients (max-min spread = 1)
# At N=100 that's 49 or 50 clients per host instead of 0..99.
#
# Both endpoints of a pair use the same indices and the same rule, so they
# always agree on which one is the client. No coordination required.
#------------------------------------------------------------------------------

build_host_idx() {
    # Populates the global HOST_IDX associative array: host -> 0-based
    # index in the order the servers are listed.
    declare -gA HOST_IDX
    HOST_IDX=()
    local idx=0 h
    while IFS= read -r h; do
        [ -z "$h" ] && continue
        HOST_IDX[$h]=$idx
        idx=$((idx + 1))
    done < <(read_servers)
}

is_client_for() {
    # Returns 0 (true) if `src` is the assigned client for pair {src, dst},
    # else 1. Requires HOST_IDX to be populated (call build_host_idx first).
    local src="$1" dst="$2"
    [ "$src" = "$dst" ] && return 1
    local i="${HOST_IDX[$src]:-}"
    local j="${HOST_IDX[$dst]:-}"
    if [ -z "$i" ] || [ -z "$j" ]; then return 1; fi
    if [ $(( (i + j) % 2 )) -eq 0 ]; then
        # Even sum: smaller-index endpoint is client
        [ "$i" -lt "$j" ]
    else
        # Odd sum: larger-index endpoint is client
        [ "$i" -gt "$j" ]
    fi
}

#==============================================================================
# Subcommands
#==============================================================================

first_run_banner() {
    cat <<EOF
iperf-orchestrator.sh - full-mesh iperf2 testing across a server list

Quick start (key-based SSH to every host must already be set up):
    $PROG gen --servers servers.txt
                                  # write the plan file once; every later
                                  # command reads it, so no flags repeat
    $PROG run                     # run the full pipeline + render heatmap.
                                  # Results land in $RESULTS_BASE/<run-id>/
    ('$PROG --servers servers.txt all' still works without a plan.)

The script is stateless. Re-running 'run'/'all' creates a fresh run-id; the
'latest' symlink under $RESULTS_BASE is updated each time. To re-analyze
an older run, pass --run-id <id> to parse-csv / make-pivot / make-heatmap.

Other useful commands:
    $PROG hints              What you want to know -> the command for it
    $PROG doctor             Check that local prerequisites are installed
    $PROG status             Probe hosts, list runs, show live progress
    $PROG --help             Common commands and flags (also: help, -h)
    $PROG help-advanced      Every command, every flag, every env var
    $PROG --version          Print the version and exit

EOF
}

usage() {
    cat <<EOF
iperf-orchestrator.sh - full-mesh iperf2 throughput tests

USAGE:
    $PROG [flags] <command> [args]

QUICK START (key-based SSH to every host must already be configured):
    $PROG gen --servers servers.txt   # 1. write the plan file (iperf_plan.conf)
    $PROG run                         # 2. everything end-to-end + summary

THE SIX COMMANDS (each reads the plan file, so no flags need repeating):
    gen [MODE]      Build the plan: host list + every setting in one file
                    (--grid: a src\\dst pair grid; blank a cell to skip it)
    start [MODE]    Start iperf2 daemons everywhere and run the tests
    status          One line per host: probes, daemons, live test progress
                    (--watch SECONDS keeps refreshing until ctrl-c)
    summarize       Collect results; render CSV, pivot, heatmap; print the
                    throughput summary and what to do next
    stop            Stop the iperf2 daemons (test logs stay on the hosts)
    clean [--yes]   stop + delete the remote work dir everywhere, verified.
                    Asks first (--yes skips it). Deletes only the files it
                    wrote there, then the dir; refuses an empty dir, /, ~,
                    a home dir, or a dir holding anything else

AND WHEN YOU WANT THEM:
    run [MODE] [--for N]   start + summarize + stop + clean in one shot
    hints                  What you want to know -> the command for it
    doctor                 Check local prerequisites (ssh, python, plotting)
    all [MODE]             The original spelling of 'run' (no summary/hints)

MODES:
    parallel (default)   every host pairs up at once -- fabric stress test
    sequential-pair      one connection on the wire at a time -- per-link max
    sequential-host      one host's tests at a time. --single-server HOST flips
                         it to a single all->one round: every other host tests
                         against just HOST, simultaneously (incast)
    rolling              random rolling probes for --total-time; any fleet size

COMMON FLAGS (all become plan defaults once 'gen' has run):
    --plan FILE                plan file (default ./$PLAN_FILE_DEFAULT, announced
                               on stderr when picked up from there)
    --servers, -s FILE         server list (one host per line; '#' comments)
    --duration, -d SECONDS     duration per test (default $IPERF_DURATION)
    --total-time SECONDS       wall-time for rolling mode (default $IPERF_TOTAL_TIME)
    --host-flows N             concurrent iperf processes per directed edge
                               (parallel/sequential) or per-host concurrency
                               cap (rolling). (default $IPERF_HOST_FLOWS)
    --bandwidth, -b RATE       cap each stream's rate (iperf2 -b), e.g. 100m, 1g;
                               lowercase k/m/g decimal, UPPERCASE K/M/G binary
    --streams, -P N            parallel TCP streams within each test
    --ssh-jobs, -j N           max concurrent SSH/SCP fan-out, the round's
                               logins included (default $IPERF_SSH_JOBS)
    --ssh-user, -u USER        SSH login user (default $SSH_USER)
    --output, -o DIR           results directory (default $RESULTS_BASE)
    -h, --help                 show this help
    --help-advanced            show every command, every flag, every env var
    --version                  print the version and exit

Each run writes \$RESULTS_BASE/<run-id>/; \$RESULTS_BASE/latest tracks the
newest. Analysis follows 'latest'; pass --run-id <id> for an older run.
A value that can never be valid (a run id with '/', a host name with a space
or a quote, an iperf value with ';') is refused before any host is contacted.
'export-overlay' (or 'run --overlay') also renders the run as datacenter
layout viewer overlays -- throughput, each direction against the run median,
pair asymmetry, per-host success rate and CPU -- painted onto a .dc floor plan.
The step-by-step commands (start-servers, run-tests, parse-csv, ...) all
still exist: see --help-advanced.
EOF
}

usage_advanced() {
    cat <<EOF
iperf-orchestrator.sh - full-mesh iperf2 testing across a server list

Each host pair is tested with iperf2; results are parsed into a CSV,
pivot table, and heatmap.

The script is stateless. Each invocation that produces output creates a
fresh \$RESULTS_BASE/<run-id>/ directory; analysis commands follow the
'latest' symlink unless --run-id is passed explicitly.

USAGE:
    $PROG [global flags] <command> [args]

GLOBAL FLAGS (override env vars; both --flag value and --flag=value work):
    --plan FILE                Plan file written by 'gen' (default: \$IPERF_PLAN
                               env, else ./$PLAN_FILE_DEFAULT whenever it exists --
                               loaded by every command, which then says so on
                               stderr; --quiet hides that line).
                               Holds the host list plus every setting below;
                               precedence: CLI flag > env var > plan > default.
    --servers, -s FILE         Server list file: one IP/host per line; '#' comments OK
                               (default: \$IPERF_SERVERS env, else the plan file's
                               hosts, else $_DEFAULT_SERVERS). A host is
                               letters, digits, . _ : % -, an IPv6 address
                               optionally in [ ]; any other entry is refused
                               before any host is contacted
    --output, -o DIR           Base directory for results (default $RESULTS_BASE)
    --run-id ID                Address an existing run (default: follow 'latest' symlink);
                               letters, digits, . _ - only, and not . or ..
    --port PORT                iperf2 listening port (default $IPERF_PORT)
    --duration, -d SECONDS     duration per test (default $IPERF_DURATION)
    --test-timeout SECONDS     hard cap per iperf -c, enforced with coreutils
                               'timeout' on the remote host so a wedged client
                               can't stall the round (default: duration + 30;
                               0 disables the cap). Must be longer than the
                               duration, or every test is killed before it
                               reports
    --single-server HOST       sequential-host mode only: run one all->one
                               round -- every other host tests against HOST at
                               once -- instead of the host-at-a-time sweep
    --streams, -P N            parallel streams within each test (default $IPERF_STREAMS)
    --ssh-jobs, -j N           max concurrent SSH/SCP fan-out, the round's
                               logins included (default $IPERF_SSH_JOBS)
    --total-time SECONDS       rolling mode wall-time (default $IPERF_TOTAL_TIME)
    --host-flows N             concurrent iperf procs per directed edge (parallel)
                               or per-host concurrency cap (rolling). (default $IPERF_HOST_FLOWS)
    --bandwidth, -b RATE       cap each stream's target rate (iperf2 -b), e.g.
                               100m, 1g. iperf2 reads the suffix by case:
                               k/m/g = 10^3/10^6/10^9 bit/s and K/M/G =
                               2^10/2^20/2^30, so 1000M is 1048.576 Mb/s
    --length, -l SIZE          TCP read/write buffer size (iperf2 -l; e.g. 128K)
    --window, -w SIZE          TCP window / socket buffer (iperf2 -w; e.g. 4M)
    --mss, -M SIZE             TCP maximum segment size (iperf2 -M)
                               -b/-l/-w/-M take letters, digits and . , : + -;
                               spaces split a value into several iperf words
    --no-nagle, -N             disable Nagle's algorithm (iperf2 -N)
    --bind, -B PATTERN         bind iperf -c to a local interface. PATTERN is
                               substring-matched (as it stands: a dot is a
                               dot) against 'ip -o -4 addr show' on each
                               remote; the first matching line's IPv4
                               is what iperf2 -B receives. Examples:
                                 -B eth0       -B bond       -B mlx5
                                 -B 10.0.0     -B 192.168
                               When set, the orchestrator also probes every
                               peer up front for the data-plane IP matching
                               PATTERN and uses that as the iperf -c
                               destination (instead of the SSH/login IP from
                               servers.txt), so traffic actually rides the
                               bound NIC even when login and data-plane IPs
                               live on different interfaces.
    --server-bind PATTERN      bind the iperf2 server side too. Same pattern
                               syntax as --bind. Defaults to the value of
                               --bind so the daemon only accepts on the
                               data-plane NIC; give it a different PATTERN
                               to put the daemons on another NIC: the
                               clients then dial each peer's address for
                               that PATTERN, where its daemon listens, and
                               still bind their source with --bind. Both
                               patterns are checked on every host first.
                               --server-bind any starts the daemons without
                               -B, listening on every address, while the
                               clients still bind as --bind says ('any' is
                               never matched as a pattern; also
                               IPERF_SERVER_BIND=any, server_bind=any).
    --dry-run, -n              print SSH/SCP commands without executing them
    --verbose, -v              also trace every ssh/scp invocation (on stderr)
    --quiet, -q                suppress non-WARN/ERROR log lines
    --start-delay SECONDS      synchronized-start lead time (default $START_DELAY)
    --ssh-user, -u USER        SSH login user (default $SSH_USER); letters,
                               digits, . _ @ -, and not starting with -
    --remote-dir PATH          remote working dir (default $REMOTE_DIR)
                               Never empty or holding a control character (a
                               newline, a tab): every command refuses that.
                               Filenames embed <host>_<run-id>, so hosts can share
                               it. cleanup/clean/all/run delete only the files the
                               tool writes there, then the empty dir. Refused
                               before any host is contacted: empty, /, a top-level
                               dir, ~..., a '..' component, '.', a home dir
                               (.../home/USER, .../Users/USER, /root) or this
                               machine's \$HOME or above. Refused on a host: its
                               SSH user's home (or a dir above it), or a dir
                               holding any other file.
                               Before writing to it or running from it, each host
                               checks it is a real directory (not a symlink), owned
                               by the SSH user and not writable by group or others,
                               and fails if not; a new one is made mode 700.
    --allow-shared-remote-dir  let REMOTE_DIR be group-writable (a group-shared
                               NFS dir); the symlink, owner and other-write
                               checks still apply. The plan key is
                               allow_shared_remote_dir=1, which gen writes
                               when this flag or the variable is given
    --python PATH              Python interpreter (default $PYTHON_BIN)
    --overlay                  Also write the datacenter-layout overlay during
                               'process' (so 'summarize', 'run' and 'all' too).
                               'export-overlay' writes it on its own.
    --overlay-out FILE         Overlay destination ('-' = stdout; default
                               <run-dir>/iperf_overlay.tsv). Implies --overlay.
    --overlay-format FMT       'tsv' or 'ndjson' (default: from the destination's
                               extension, else tsv). ndjson is JSON on every
                               line; its '#' header goes to stderr.
    --overlay-map FILE         '<host> <element>' lines renaming each test host to
                               its layout element, for when the server list and
                               the .dc file disagree (IPs vs hostnames).
    --overlay-prefix STR       String prepended to every target, e.g. DH1/A/ to
                               address one row of a bigger floor plan.
    --overlay-test-prefix STR  Prefix on every overlay name (default iperf_).
                               Export two runs with different prefixes to load
                               them side by side and compare, rather than
                               averaging them into one overlay.
    --overlay-run LABEL        run= tag on every sample (default: the run id).
    --overlay-window SECONDS   Only tests started in the last SECONDS of the
                               run; 0 (default) is all of it. For a long
                               rolling run whose first minutes are ramp-up.
    --overlay-line-rate MBPS   NIC line rate. Scales the throughput overlays
                               absolutely (0..MBPS) instead of to whatever this
                               run produced, and adds iperf_line_util. Without
                               it a floor running uniformly at half speed still
                               paints green.
    --overlay-append           Append to the destination instead of replacing it
                               (the viewer's results format is append-only).
    --overlay-reduce           One sample per host per test (median) instead of
                               one per measured direction.
    --overlay-no-meta          Omit the '!test' metadata lines (units, palette
                               direction, short names).
    -h, --help                 show the simple help
    --help-advanced            show this help
    --version                  print the version and exit

Key-based SSH to every host must be configured before use (e.g. via
ssh-copy-id); the orchestrator connects non-interactively with BatchMode.

PLAN WORKFLOW (each verb reads the plan file, so flags never repeat):
    gen [MODE] [--grid]    Write the plan file: host list + settings in one
                           artifact. The plan doubles as the server list;
                           CLI flags and env vars still beat its values.
                           Re-running gen preserves settings you don't
                           override (the old plan is loaded as defaults);
                           on the plan that holds its hosts it rewrites only
                           the settings lines and keeps every other line.
                           --grid writes the hosts as an mx-style src\dst
                           pair grid instead of a plain list: blank a cell
                           to skip that directed pair (partial mesh). All
                           commands accept either shape, and re-running gen
                           on a grid plan keeps its blanked cells.
    start [MODE] [--keep-going]
                           start-servers + run-tests in one verb.
    status [--watch SECONDS]
                           Probes + live per-host progress; --watch redraws
                           every SECONDS until ctrl-c (like mx status).
    summarize              process + pivot + results-summary (with hints).
    stop                   stop-servers, plus what-to-do-next breadcrumbs.
    clean [--yes]          stop-servers + remove \$REMOTE_DIR on every host, then
                           VERIFY nothing is left. Needs --yes, or a 'y' when
                           asked on a terminal. Removes only the files the tool
                           writes there, then the empty dir; see --remote-dir
                           for what is refused.
    run [MODE] [--for N] [--keep-going]
                           all + results-summary. --for N pins total-time
                           (rolling mode) or per-test duration (others).
    hints                  Goal -> command cheatsheet, sized to your fleet.

SETUP:
    check-iperf            Check which hosts have iperf2 installed
    check-servers          Check which hosts run the iperf daemon start-servers
                           started on --port (from its pid file in REMOTE_DIR)

EXECUTION:
    start-servers          Start iperf -p \$PORT -s on every host, record its pid in
                           REMOTE_DIR and wait until it listens; a host where
                           it does not (the port is taken) fails
    create-scripts         Generate per-host client run scripts (called by run-tests)
    distribute-scripts     Copy each host's run script to that host (called by run-tests)
    run-tests [MODE] [--keep-going]
                           Run the tests. Auto-runs create-scripts and
                           distribute-scripts for parallel/sequential modes.
                           Without --run-id, runs the run create-scripts staged
                           if its round has not begun; else starts a new run. MODE:
                             parallel         all hosts run simultaneously after a
                                              synchronized start (default)
                             sequential-host  hosts run one at a time. With
                                              --single-server HOST: one all->one
                                              round against just HOST instead
                             sequential-pair  one connection on the wire at any moment
                             rolling          each host independently picks its
                                              least-tested peer, repeats for
                                              --total-time, with --host-flows concurrent.
                                              Self-starting (no create-scripts).
    collect-results        Pull each host's logs as a tarball back into the run dir.
    stop-servers           Stop the iperf daemon start-servers started on every
                           host, and no other: an iperf someone else started on
                           the port is left running.
    cleanup [--yes]        Remove \$REMOTE_DIR on every host (--yes required):
                           only the tool's own files, then the empty dir.

ANALYSIS:
    parse-csv              Parse iperf2 CSV logs into results/iperf_results.csv
    parse-cpu              Parse mpstat samples into results/cpu_summary.csv
    make-pivot             Render results/iperf_pivot.txt (text pivot table)
    make-heatmap           Render results/iperf_heatmap.png (heatmap + bar chart)
    process                = collect-results + parse-csv + parse-cpu + make-pivot
                             + make-heatmap.
    results-summary        Print P50/P95/min/mean/max + 5 slowest pairs from
                           iperf_results.csv.
    export-overlay         Render this run as overlay samples for the
                           datacenter layout viewer (.dc floor plan + results
                           file), painted onto the racks that produced them:
                             throughput  iperf_mbps_out / _in per direction,
                                         iperf_mbps_duplex per host
                             relative    iperf_rel_median (each direction vs
                                         the run's own median, credited to
                                         the sender), iperf_rel_median_in
                                         (the same, credited to the
                                         receiver) and
                                         iperf_asymmetry (the gap between a
                                         pair's two directions)
                             reliability iperf_status OK/FAIL and
                                         iperf_fail_kind per direction,
                                         iperf_ok_pct and iperf_peers per host
                             cpu         iperf_cpu_peak / _mean / _softirq /
                                         _sys / _user / _idle_floor per host
                             volume      iperf_gbytes per host,
                                         iperf_line_util with --overlay-line-rate,
                                         iperf_achieved against the -b the
                                         run's tests asked for
                             coverage    iperf_state (TESTED / NO-DATA),
                                         iperf_coverage against the planned
                                         peers, iperf_tests per host
                             wiring      iperf_bind_iface, when --bind was used
                           A host that never answered -- it sent no test and
                           none sent to it measured, or it is in the server
                           list and produced no rows at all -- is exported as
                           iperf_state=NO-DATA with iperf_ok_pct and
                           iperf_coverage at 0, so it is visible rather than
                           simply absent or marked TESTED.
                           Writes <run-dir>/iperf_overlay.tsv unless
                           --overlay-out says otherwise; see the --overlay-*
                           flags above.

CONVENIENCE:
    all [MODE] [--keep-going]  Run the full pipeline (doctor + start-servers +
                               run-tests + process + stop-servers + cleanup).
                               Says up front which REMOTE_DIR it will delete,
                               and refuses one cleanup would refuse. A host
                               whose results could not be collected keeps it.
                               --keep-going continues past per-host failures.
                               Exits 1 if any step failed on any host; its
                               last line then names each step and its hosts.
    doctor                     Check local prerequisites (ssh tools, Python,
                               numpy, matplotlib) and print install hints.
    status                     Probe hosts (iperf installed? server running?) and
                               list available runs.
    help                       Show the simple help (this command's short form).
    help-advanced              Show this message.
    version                    Print the version and exit (same as --version).

CONFIG (env vars; CLI flags above take precedence, plan values yield):
    IPERF_PLAN=${IPERF_PLAN:-}             # plan file path (--plan)
    IPERF_MODE=${IPERF_MODE:-}             # default run mode (plan 'mode=' key)
    IPERF_PORT=$IPERF_PORT
    IPERF_DURATION=$IPERF_DURATION
    IPERF_TEST_TIMEOUT=${IPERF_TEST_TIMEOUT:-} # per-test hard cap, seconds (empty = duration+30; 0 = off)
    IPERF_SINGLE_SERVER=${IPERF_SINGLE_SERVER:-} # sequential-host: all->one against this host
    IPERF_STREAMS=$IPERF_STREAMS
    IPERF_SSH_JOBS=$IPERF_SSH_JOBS
    IPERF_TOTAL_TIME=$IPERF_TOTAL_TIME
    IPERF_HOST_FLOWS=$IPERF_HOST_FLOWS
    IPERF_BANDWIDTH=${IPERF_BANDWIDTH:-}   # iperf2 -b (per-stream cap; 1000m = 1000 Mb/s)
    IPERF_LENGTH=${IPERF_LENGTH:-}         # iperf2 -l (TCP read/write buffer)
    IPERF_WINDOW=${IPERF_WINDOW:-}         # iperf2 -w (TCP window / socket buffer)
    IPERF_MSS=${IPERF_MSS:-}               # iperf2 -M (TCP MSS)
    IPERF_NO_NAGLE=$IPERF_NO_NAGLE         # iperf2 -N (1 = disable Nagle's)
    IPERF_BIND=${IPERF_BIND:-}             # iperf2 -B (bind to local addr/iface)
    IPERF_SERVER_BIND=${IPERF_SERVER_BIND:-} # iperf2 -B for the server side
    IPERF_VERBOSITY=$IPERF_VERBOSITY     # 0=quiet, 1=normal, 2=verbose
    IPERF_DRY_RUN=$IPERF_DRY_RUN
    SSH_USER=$SSH_USER
    SSH_OPTS=$SSH_OPTS
    START_DELAY=$START_DELAY
    IPERF_OVERLAY=$IPERF_OVERLAY             # 1 = export the overlay during 'process'
    IPERF_OVERLAY_OUT=${IPERF_OVERLAY_OUT:-}      # overlay destination ('-' = stdout)
    IPERF_OVERLAY_FORMAT=${IPERF_OVERLAY_FORMAT:-}   # tsv | ndjson (--overlay-format)
    IPERF_OVERLAY_MAP=${IPERF_OVERLAY_MAP:-}      # host -> element map (--overlay-map)
    IPERF_OVERLAY_PREFIX=${IPERF_OVERLAY_PREFIX:-}   # target prefix (--overlay-prefix)
    IPERF_OVERLAY_TEST_PREFIX=$IPERF_OVERLAY_TEST_PREFIX  # overlay name prefix (--overlay-test-prefix)
    IPERF_OVERLAY_RUN=${IPERF_OVERLAY_RUN:-}      # run= label (--overlay-run)
    IPERF_OVERLAY_WINDOW=$IPERF_OVERLAY_WINDOW      # last N seconds only (--overlay-window)
    IPERF_OVERLAY_LINE_RATE=${IPERF_OVERLAY_LINE_RATE:-}  # NIC Mb/s (--overlay-line-rate)
    IPERF_OVERLAY_APPEND=$IPERF_OVERLAY_APPEND      # 1 = append (--overlay-append)
    IPERF_OVERLAY_REDUCE=$IPERF_OVERLAY_REDUCE      # 1 = one sample per host (--overlay-reduce)
    IPERF_OVERLAY_META=$IPERF_OVERLAY_META        # 0 = no !test lines (--overlay-no-meta)
    IPERF_SERVERS=${IPERF_SERVERS:-}
    IPERF_RUN_ID=${IPERF_RUN_ID:-}           # run to address (--run-id)
    RESULTS_BASE=$RESULTS_BASE
    REMOTE_DIR=$REMOTE_DIR
    IPERF_ALLOW_SHARED_REMOTE_DIR=$IPERF_ALLOW_SHARED_REMOTE_DIR  # 1 = group-writable REMOTE_DIR ok (--allow-shared-remote-dir)
    PYTHON_BIN=$PYTHON_BIN

FILES:
    Plan file:    ${PLAN_FILE:-(none; 'gen' writes ./$PLAN_FILE_DEFAULT)}${_PLAN_MISSING:+ (not found: every command but gen, help and version stops on it)}
    Server list:  ${SERVER_LIST_FILE:-(unset)}
    Results base: $RESULTS_BASE
    Latest run:   $RESULTS_BASE/latest -> ...
EOF
    # help-advanced shows each setting as it stands, a refused one too, and
    # says what every other command would refuse at startup (IO-034).
    local refused
    if ! refused=$( { _validate_numbers; _check_test_timeout; _validate_values; _validate_overlay; } 2>&1 >/dev/null ); then
        refused="${refused##*$'\n'}"
        refused="${refused#iperf-orchestrator: }"
        refused="${refused% Nothing was run and no host was contacted.}"
        warn "$refused -- every command but help, help-advanced and version stops on it (exit 2)"
    fi
}

#------------------------------------------------------------------------------
# Which test logs are this run's (shared_tools IO-009). Remote file names
# are iperf_test_<src>_to_<dst>_<run-id>.log, with _f<N> before the run id
# when a pair has several flows and _<N> (a sequence number) in rolling
# mode. Host names and run ids may both hold '_', so the glob
# iperf_test_*_<run-id>.log also matches another run whose id ends in
# _<run-id>: run 'baseline' took 'tuned_baseline''s logs, and
# distribute-scripts deleted them. _run_log_pred [RUN] prints POSIX sh
# defining _iorunlog NAME, true only when NAME splits as that pattern with
# <src> and <dst> hosts from the server list (sanitized as the files name
# them) and the optional part a flow or sequence number, digits only.
# The callers list every iperf_test_*.log and let _iorunlog choose, so the
# run id appears in one place, quoted. Every host name goes in through _shq. It is used on the hosts (in an ssh
# snippet) and here (eval'd), so both sides select the same files.
_run_log_pred() {
    local run="${1:-$RUN_ID}" h safe list="" pat=""
    while IFS= read -r h; do
        [ -n "$h" ] || continue
        safe=$(_shq "$(_sanitize_host "$h")")
        list+=" $safe"
        pat+="${pat:+|}$safe"
    done < <(read_servers)
    [ -n "$pat" ] || pat="''"
    local rsuf; rsuf=$(_shq "_${run}.log")
    printf '%s' "_iohost() { case \"\$1\" in $pat) return 0 ;; esac; return 1; }; "
    printf '%s' "_iorunlog() { case \"\$1\" in iperf_test_*$rsuf) ;; *) return 1 ;; esac; "
    printf '%s' "_iom=\${1#iperf_test_}; _iom=\${_iom%$rsuf}; "
    printf '%s' "for _ioa in$list; do case \"\$_iom\" in \"\$_ioa\"_to_*) ;; *) continue ;; esac; "
    printf '%s' "_ior=\${_iom#\"\$_ioa\"_to_}; _iohost \"\$_ior\" && return 0; "
    printf '%s' "_ios=\${_ior##*_}; case \"\$_ios\" in f*) _ios=\${_ios#f} ;; esac; "
    printf '%s' "case \"\$_ios\" in ''|*[!0-9]*) continue ;; esac; "
    printf '%s' "case \"\$_ior\" in *_*) _iohost \"\${_ior%_*}\" && return 0 ;; esac; done; return 1; }; "
}

#------------------------------------------------------------------------------
# One live-progress line per host for the run named in $_PROGRESS_RUN_ID
# (mx-style status ticker). Reads the host's own status file -- written by
# the generated run script, or the rolling loop -- plus its per-test log
# count, so it works from a second terminal while run-tests blocks in the
# first. NOT-STARTED covers hosts the run never reached; the expected
# total (per-host directed edges x host-flows) is shown only when a status
# file exists. The run's mode, read by _status_once from the record
# run-tests writes as it starts (IO-074), refines the reading: a
# sequential-pair host's status file ends in DONE after each of its
# rounds, so it is DONE only once its count is in or the run has ended,
# and WAITING between rounds; a --single-server sender owes host-flows
# tests, and the target, which sends none, is shown as the target. A
# rolling host has no count to reach: RUNNING with its count so far until
# its loop writes DONE (IO-061).
_worker_run_progress() {
    local host="$1" run="$_PROGRESS_RUN_ID" expected="${_PROGRESS_EXPECTED:-}"
    local mode="${_PROGRESS_MODE:-}" over="${_PROGRESS_OVER:-0}"
    # Pair grids give each host its own expected count (see _status_once).
    if [ -n "${_PROGRESS_EXPECTED_MAP[$host]:-}" ]; then
        expected="${_PROGRESS_EXPECTED_MAP[$host]}"
    fi
    local safe; safe=$(_sanitize_host "$host")
    local out
    if ! out=$(ssh_run "$host" "
            cd $(_shq "$REMOTE_DIR") 2>/dev/null || { echo 'NOT-STARTED'; exit 0; }
            st=$(_shq "iperf_run_${safe}_${run}.status")
            $(_run_log_pred "$run")
            logs=0
            for _iof in iperf_test_$(_bare "$safe")_to_*.log; do
                [ -f \"\$_iof\" ] && _iorunlog \"\$_iof\" && logs=\$((logs + 1))
            done
            if [ -f \"\$st\" ]; then
                printf '%s|%s\n' \"\$logs\" \"\$(tail -n 1 \"\$st\")\"
            elif [ \"\$logs\" -gt 0 ]; then
                printf '%s|\n' \"\$logs\"
            else
                echo 'NOT-STARTED'
            fi
        " 2>/dev/null); then
        printf '%-30s UNREACHABLE\n' "$host"
        return 0
    fi
    [ "${IPERF_DRY_RUN:-0}" = "1" ] && { _dry_run_row "$host"; return 0; }
    if [ -n "${_PROGRESS_TARGET:-}" ] && [ "$host" = "$_PROGRESS_TARGET" ]; then
        case "$out" in
            *'|'*INTERRUPTED*) printf '%-30s INTERRUPTED (the --single-server target)\n' "$host" ;;
            *) if [ "$over" = 1 ]; then
                   printf '%-30s TARGET    received from %s host(s)\n' "$host" "${_PROGRESS_SENDERS:-0}"
               else
                   printf '%-30s TARGET    receiving from %s host(s)\n' "$host" "${_PROGRESS_SENDERS:-0}"
               fi ;;
        esac
        return 0
    fi
    case "$out" in
        NOT-STARTED)
            printf '%-30s NOT-STARTED\n' "$host" ;;
        *'|'*)
            local logs="${out%%|*}" last="${out#*|}"
            local total=""
            [ -n "$expected" ] && [ -n "$last" ] && total="/$expected"
            case "$last" in
                *INTERRUPTED*) printf '%-30s INTERRUPTED %s%s tests\n' "$host" "$logs" "$total" ;;
                *DONE*)
                    if [ "$mode" = sequential-pair ] && [ "$over" != 1 ] \
                       && [ -n "$expected" ] && [ "$logs" -lt "$expected" ] 2>/dev/null; then
                        printf '%-30s WAITING   %s%s tests (between its rounds)\n' "$host" "$logs" "$total"
                    else
                        printf '%-30s DONE      %s%s tests\n' "$host" "$logs" "$total"
                    fi ;;
                '')     printf '%-30s RUNNING   %s tests so far\n' "$host" "$logs" ;;
                *)  if [ "$mode" = rolling ]; then
                        printf '%-30s RUNNING   %s tests so far\n' "$host" "$logs"
                    else
                        printf '%-30s RUNNING   %s%s tests   %s\n' "$host" "$logs" "$total" "$last"
                    fi ;;
            esac ;;
        '')
            printf '%-30s (no data)\n' "$host" ;;
        *)
            printf '%-30s %s\n' "$host" "$out" ;;
    esac
}

#------------------------------------------------------------------------------
# Probe hosts and list local run directories. No state file is read or
# written; everything is derived live. cmd_status parses --watch and loops
# over _status_once, mirroring `mx status --watch`.
cmd_status() {
    local watch=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --watch)   _flag_need "$1" "${2:-}"; watch="$2"; shift 2 ;;
            --watch=*) watch="${1#*=}"; shift ;;
            *) die "status: unknown argument: $1 (expected --watch SECONDS)" ;;
        esac
    done
    if [ "$watch" != "0" ]; then
        _validate_uint "--watch" "$watch" 1
    fi
    # status asks every host in the list, so the list is checked first,
    # as every other command that contacts hosts does (IO-002).
    if [ -n "$SERVER_LIST_FILE" ] && [ -f "$SERVER_LIST_FILE" ]; then
        _validate_server_list
    fi
    while :; do
        if [ "$watch" != "0" ]; then
            # Clear + home, like watch(1) / mx status --watch.
            printf '\033[2J\033[H'
            echo "status -- $(date '+%H:%M:%S') (every ${watch}s, ctrl-c to stop)"
            echo
        fi
        _status_once
        [ "$watch" != "0" ] || break
        sleep "$watch"
    done
}

_status_once() {
    echo "Results base: $RESULTS_BASE"
    echo "Server list:  ${SERVER_LIST_FILE:-(none; pass --servers)}"
    echo "Plan file:    ${PLAN_FILE:-(none; '$PROG gen' writes one)}"
    echo
    echo "Runs:"
    if [ -d "$RESULTS_BASE" ]; then
        local latest=""
        [ -L "$RESULTS_BASE/latest" ] && latest=$(readlink "$RESULTS_BASE/latest" 2>/dev/null)
        local d found=0
        for d in "$RESULTS_BASE"/*/; do
            [ -d "$d" ] || continue
            local base="${d%/}"; base="${base##*/}"
            [ "$base" = "latest" ] && continue
            local marker=""
            [ "$base" = "$latest" ] && marker="  <- latest"
            echo "  $base$marker"
            found=1
        done
        [ "$found" = "0" ] && echo "  (none)"
    else
        echo "  (none)"
    fi
    if [ -n "$SERVER_LIST_FILE" ] && [ -f "$SERVER_LIST_FILE" ]; then
        echo
        echo "iperf2 + mpstat:"
        parallel_hosts _worker_check_iperf | sed 's/^/  /'
        echo
        echo "Daemons:"
        parallel_hosts _worker_check_servers | sed 's/^/  /'

        # Live per-host ticker for the active run (or --run-id): what each
        # host's remote status file and log count say right now.
        local prun=""
        if [ "${_RUN_ID_EXPLICIT:-0}" = "1" ] && [ -n "$RUN_ID" ]; then
            prun="$RUN_ID"
        elif [ -L "$RESULTS_BASE/latest" ]; then
            prun=$(readlink "$RESULTS_BASE/latest" 2>/dev/null)
        fi
        if [ -n "$prun" ]; then
            local nh; nh=$(read_servers | wc -l)
            _PROGRESS_RUN_ID="$prun"
            _PROGRESS_EXPECTED=$(( (nh - 1) * IPERF_HOST_FLOWS ))
            # With a pair grid, each host owes its own directed-edge
            # count rather than N-1; the worker prefers this map.
            declare -gA _PROGRESS_EXPECTED_MAP=()
            _load_pair_grid "$SERVER_LIST_FILE"
            if [ "$_GRID_PRESENT" = "1" ]; then
                local ph
                while IFS= read -r ph; do
                    [ -n "$ph" ] || continue
                    _PROGRESS_EXPECTED_MAP[$ph]=$(( ${GRID_TX_COUNT[$ph]:-0} * IPERF_HOST_FLOWS ))
                done < <(read_servers)
            fi
            # The run's mode and --single-server target, as run-tests
            # recorded them when the run started (IO-074); a run with no
            # record is read as parallel. It has ended once .run_mode,
            # written as it ends, is no older than the record.
            local rec="$RESULTS_BASE/$prun/.run_start"
            _PROGRESS_MODE="" _PROGRESS_TARGET="" _PROGRESS_SENDERS=0 _PROGRESS_OVER=0
            if [ -f "$rec" ]; then
                _PROGRESS_MODE=$(sed -n 's/^mode=//p' "$rec" | head -n 1)
                _PROGRESS_TARGET=$(sed -n 's/^single_server=//p' "$rec" | head -n 1)
                [ -f "$RESULTS_BASE/$prun/.run_mode" ] && ! [ "$rec" -nt "$RESULTS_BASE/$prun/.run_mode" ] \
                    && _PROGRESS_OVER=1
            fi
            if [ "$_PROGRESS_MODE" = rolling ]; then
                # Probes until --total-time is up: no count to reach.
                _PROGRESS_EXPECTED=""
                _PROGRESS_EXPECTED_MAP=()
            elif [ -n "$_PROGRESS_TARGET" ]; then
                # One test (x host-flows) for each sender, to the target.
                _PROGRESS_EXPECTED=$IPERF_HOST_FLOWS
                _PROGRESS_EXPECTED_MAP=()
                local ph
                while IFS= read -r ph; do
                    [ -n "$ph" ] && [ "$ph" != "$_PROGRESS_TARGET" ] || continue
                    pair_enabled "$ph" "$_PROGRESS_TARGET" && _PROGRESS_SENDERS=$((_PROGRESS_SENDERS + 1))
                done < <(read_servers)
            fi
            echo
            echo "Progress (run $prun):"
            parallel_hosts _worker_run_progress | sed 's/^/  /'
        fi
    fi
}

#------------------------------------------------------------------------------
_worker_check_iperf() {
    local host="$1"
    # iperf2's binary is `iperf` (vs `iperf3`). Ask the host whether it has
    # an `iperf` at all (NO-IPERF when not), then probe it with -v and check
    # the version string says "version 2". Also probe mpstat -- if it's
    # missing the run-script falls back to /proc/stat, which works but
    # gives only box-wide CPU (no per-core breakdown). ssh's status is kept
    # (IO-018): a host it could not reach (a refused login, no route, a
    # time-out) is UNREACHABLE, not a host without iperf, and is not asked
    # about mpstat.
    local ver mp rc
    ver=$(ssh_run "$host" 'command -v iperf >/dev/null 2>&1 || { echo NO-IPERF; exit 0; }; iperf -v 2>&1 | head -n1' 2>/dev/null)
    rc=$?
    mp="?"
    [ "$rc" -eq 0 ] && mp=$(ssh_run "$host" 'command -v mpstat >/dev/null && echo yes || echo no' 2>/dev/null || echo "?")
    [ "${IPERF_DRY_RUN:-0}" = "1" ] && { _dry_run_row "$host"; return 0; }

    local iperf_status=""
    if [ "$rc" -ne 0 ]; then
        iperf_status="UNREACHABLE"; ver=""
    elif [ "$ver" = NO-IPERF ]; then
        iperf_status="MISSING"; ver=""
    elif echo "$ver" | grep -qE 'iperf[[:space:]]*version[[:space:]]*2'; then
        iperf_status="INSTALLED"
    else
        # Something called iperf answered, but it's not v2 (probably v3
        # with an `iperf` symlink, or some other binary).
        iperf_status="WRONG_VERSION"
    fi

    printf "%-30s %-13s %-12s %s\n" "$host" "$iperf_status" "mpstat=$mp" "$ver"
    # A host is ready for a test only when its iperf2 answered (IO-020); a
    # missing mpstat alone is not a failure.
    [ "$iperf_status" = INSTALLED ]
}

# Exits 1 when a host is not ready (IO-020), so a script can use the
# status, and all and run stop at their check-iperf gate.
cmd_check_iperf() {
    _validate_server_list
    log "Checking iperf2 + mpstat on every host..."
    parallel_hosts _worker_check_iperf
    _fleet_failed "check-iperf: ${#PARALLEL_FAILED[@]} host(s) not ready"
}

#------------------------------------------------------------------------------
_worker_check_servers() {
    local host="$1"
    # The daemon start-servers started on this port, from its pid file:
    # another iperf, or one on another port, is not it (IO-006).
    # _DAEMON_CHECK exits 0 on any host it reaches, so a non-zero status
    # is ssh's own (255): the host was not asked, and is UNREACHABLE, never
    # STOPPED (IO-019).
    local result
    if ! result=$(ssh_run "$host" ": iperf-orchestrator check-server
_iod=$(_shq "$REMOTE_DIR")
$(_daemon_vars "$host")
$_DAEMON_FUNCS
$_DAEMON_CHECK" 2>/dev/null); then
        printf "%-30s UNREACHABLE\n" "$host"
        return 1
    fi
    [ "${IPERF_DRY_RUN:-0}" = "1" ] && { _dry_run_row "$host"; return 0; }
    result=$(printf '%s\n' "$result" | head -n1)
    result="${result% }"
    case "$result" in
        '')   printf "%-30s STOPPED\n" "$host" ;;
        '? '*) printf "%-30s UNKNOWN    no /proc and no ps on the host to look at pid %s\n" "$host" "${result#? }"
               return 1 ;;
        *)    printf "%-30s RUNNING    pid %s: %s\n" "$host" "${result%% *}" "${result#* }" ;;
    esac
}

# Exits 1 when a host could not be asked (IO-020); RUNNING and STOPPED
# are answers, not failures.
cmd_check_servers() {
    _validate_server_list
    log "Checking iperf2 daemon status on port $IPERF_PORT..."
    parallel_hosts _worker_check_servers
    _fleet_failed "check-servers: ${#PARALLEL_FAILED[@]} host(s) could not be asked"
}

#------------------------------------------------------------------------------
#------------------------------------------------------------------------------
# The iperf daemons this tool starts (shared_tools IO-006)
#
# start-servers starts `iperf -p PORT [-B ip] -s` on each host in the
# background, with SIGHUP ignored as -D would have it, and records its pid
# in REMOTE_DIR/iperf_daemon_<host>_<port>.pid; what it prints goes to the
# .log beside it. stop-servers (and stop, clean, and Ctrl-C) stops that pid
# and nothing else, once it has checked that the pid is still
# `iperf -p PORT`. An operator's own daemon on the same port, or another
# tool's, is left alone. Before 2.13.0 both ran `pkill -f '^iperf -p
# PORT '`, which killed every such daemon the SSH user could signal, and
# start-servers ran `iperf -s -D`, which detaches before it binds, so a
# taken port still "started".
#
# iperf 2.1.9 with its port taken logs "listener bind failed: Address
# already in use" and stays alive for a while before it exits 0, so a
# running process proves nothing: start-servers waits until that pid holds
# a listening socket on the port, and fails for the host if it does not.
#
# Each snippet starts with a ': iperf-orchestrator <what>' line, a no-op
# that says in -v output what the snippet is.
#------------------------------------------------------------------------------
_daemon_base() { printf 'iperf_daemon_%s_%s' "$(_sanitize_host "$1")" "$IPERF_PORT"; }

# _daemon_vars HOST: the shell variables every daemon snippet starts with:
# the port, the host for messages, and the pid and log file names.
_daemon_vars() {
    local host="$1" base hq
    base=$(_daemon_base "$host")
    _dqin_to hq "$host"
    printf '_ioport=%s; _iohost="%s"; _iopf=%s; _iolf=%s\n' \
        "$IPERF_PORT" "$hq" "$(_shq "$base.pid")" "$(_shq "$base.log")"
}

# POSIX sh functions the daemon snippets share. They read $_ioport.
_DAEMON_FUNCS=$(cat <<'SH'
# _ioargs PID: its command line, nothing once it is gone (or a zombie);
# status 2 when this host has neither /proc nor ps to tell.
_ioargs() {
    if [ -r /proc/self/cmdline ]; then
        tr '\0' ' ' 2>/dev/null < "/proc/$1/cmdline"
        return 0
    fi
    command -v ps >/dev/null 2>&1 || return 2
    ps -o args= -p "$1" 2>/dev/null
    return 0
}
# _ioours ARGS: true when ARGS is the command line of iperf -s on our port.
_ioours() {
    case "$1" in "iperf -p $_ioport "*|*"/iperf -p $_ioport "*) return 0 ;; esac
    return 1
}
# _ioalive PID: true while PID is still our daemon.
_ioalive() {
    _ioa=$(_ioargs "$1") && _ioours "$_ioa"
}
# _iolisten PID: 0 when PID holds a listening TCP socket on our port, 1
# when it does not, 2 when this host has no ss and no /proc to tell.
_iolisten() {
    if command -v ss >/dev/null 2>&1; then
        ss -ltnp 2>/dev/null | awk -v p="$_ioport" -v me="pid=$1," \
            'index($0, me) { n = split($4, a, ":"); if (a[n] == p) f = 1 } END { exit !f }'
        return
    fi
    if [ -r /proc/net/tcp ] && [ -d "/proc/$1/fd" ]; then
        _iohp=$(printf ':%04X' "$_ioport")
        for _ioino in $(cat /proc/net/tcp /proc/net/tcp6 2>/dev/null \
                | awk -v hp="$_iohp" '$4 == "0A" && substr($2, length($2) - 4) == hp { print $10 }'); do
            ls -l "/proc/$1/fd" 2>/dev/null | grep -q "socket:\[$_ioino\]" && return 0
        done
        return 1
    fi
    return 2
}
_iosleep() { sleep 0.2 2>/dev/null || sleep 1; }
SH
)

_DAEMON_START=$(cat <<'SH'
BIND_FLAG=''
if [ -n "$BIND_RAW" ]; then
    command -v ip >/dev/null 2>&1 \
        || { echo "ERROR: $_iohost: --server-bind needs the 'ip' command, which is not on this host" >&2; exit 1; }
    _line=$(ip -o -4 addr show 2>/dev/null | grep -F -- "$BIND_RAW" | head -n1)
    [ -n "$_line" ] || { echo "ERROR: $_iohost: --server-bind: no interface matched '$BIND_RAW'" >&2; exit 1; }
    _ip=$(echo "$_line" | awk '{print $4}' | cut -d/ -f1)
    BIND_FLAG="-B $_ip"
    echo "[server-bind] $_iohost: '$BIND_RAW' -> ip=$_ip"
fi
# A daemon of ours already up on this port is left as it is.
if [ -f "$_iopf" ]; then
    _iop=$(cat "$_iopf")
    if _ioalive "$_iop"; then
        echo "$_iohost: the iperf daemon on port $_ioport is already running (pid $_iop)"
        exit 0
    fi
    rm -f -- "$_iopf"
fi
# A host with no iperf, or with iperf3 under iperf's name, is told so
# (IO-021), rather than left to read it from the daemon's log beside advice
# about the port.
command -v iperf >/dev/null 2>&1 \
    || { echo "ERROR: $_iohost: iperf2 is not installed (no iperf command on this host's PATH)" >&2; exit 1; }
_iover=$(iperf -v 2>&1 | head -n 1)
case "$_iover" in
    "iperf 3"*|iperf3*) echo "ERROR: $_iohost: the iperf on this host is iperf3, not iperf2 (iperf -v: $_iover); install iperf2" >&2; exit 1 ;;
esac
# The log is appended to: what this start writes begins after line $_ion.
_ion=0
[ -f "$_iolf" ] && _ion=$(wc -l < "$_iolf")
( trap '' HUP; exec iperf -p "$_ioport" $BIND_FLAG -s ) </dev/null >>"$_iolf" 2>&1 &
_iop=$!
echo "$_iop" > "$_iopf"
# Up to 5 s for that pid to listen on the port. With neither ss nor /proc
# to look with, a second without a bind error in its log has to do.
_ioup=''; _ioi=0
while [ "$_ioi" -lt 25 ]; do
    _iosleep
    _ioi=$((_ioi + 1))
    _ioalive "$_iop" || break
    if _iolisten "$_iop"; then _ioup=1; break; else _iorc=$?; fi
    if [ "$_iorc" = 2 ] && [ "$_ioi" -ge 5 ] \
       && ! grep -qiE 'bind failed|address already in use' "$_iolf" 2>/dev/null; then
        _ioup=1; break
    fi
done
if [ -z "$_ioup" ]; then
    kill "$_iop" 2>/dev/null || true
    rm -f -- "$_iopf"
    _iolog=$(tail -n "+$((_ion + 1))" "$_iolf" 2>/dev/null || true)
    _iolast=$(printf '%s\n' "$_iolog" | tail -n 1)
    # The port advice only when this start's log shows the port is taken
    # (IO-021); any other cause names the log to look in.
    if printf '%s\n' "$_iolog" | grep -qiE 'bind failed|address already in use'; then
        echo "ERROR: $_iohost: iperf -s is not listening on port $_ioport${_iolast:+ (its log: $_iolast)}. If the port is taken, stop what holds it or pick another --port. A daemon an iperf-orchestrator before 2.13.0 started has no pid file, and stop-servers leaves it alone: stop it by hand (pkill -f '^iperf -p $_ioport ')." >&2
    else
        echo "ERROR: $_iohost: iperf -s is not listening on port $_ioport${_iolast:+ (its log: $_iolast)}; the daemon's log on the host is $_iod/$_iolf" >&2
    fi
    exit 1
fi
echo "$_iohost: the iperf daemon is listening on port $_ioport (pid $_iop)"
SH
)

_DAEMON_STOP=$(cat <<'SH'
[ -d "$_iod" ] || exit 0
cd -- "$_iod" || exit 1
[ -f "$_iopf" ] || exit 0
_iop=$(cat "$_iopf")
case "$_iop" in ''|*[!0-9]*) rm -f -- "$_iopf"; exit 0 ;; esac
if ! _ioa=$(_ioargs "$_iop"); then
    echo "ERROR: $_iohost: cannot tell whether pid $_iop is still the iperf daemon on port $_ioport (no /proc and no ps on this host); it was not stopped" >&2
    exit 1
fi
# Gone, or the pid is something else now: only the pid file is left.
if _ioours "$_ioa"; then
    kill "$_iop" 2>/dev/null || true
    _ioi=0
    while _ioalive "$_iop" && [ "$_ioi" -lt 25 ]; do _iosleep; _ioi=$((_ioi + 1)); done
    if _ioalive "$_iop"; then
        echo "ERROR: $_iohost: the iperf daemon on port $_ioport (pid $_iop) did not stop" >&2
        exit 1
    fi
fi
rm -f -- "$_iopf"
SH
)

_DAEMON_CHECK=$(cat <<'SH'
cd -- "$_iod" 2>/dev/null || exit 0
[ -f "$_iopf" ] || exit 0
_iop=$(cat "$_iopf")
case "$_iop" in ''|*[!0-9]*) exit 0 ;; esac
_ioa=$(_ioargs "$_iop") || { echo "? $_iop"; exit 0; }
if _ioours "$_ioa"; then echo "$_iop $_ioa"; fi
exit 0
SH
)

_worker_start_server() {
    local host="$1"
    # If --server-bind is set, the remote shell resolves the substring
    # against its own interface list and passes -B <ip> to iperf -s.
    # Failure is fatal so the operator notices a wrong pattern instead
    # of silently falling back to a 0.0.0.0 listener. --server-bind any
    # sends no pattern: the daemon starts without -B (IO-033).
    ssh_run "$host" ": iperf-orchestrator start-server
set -e
$(_remote_dir_guard "$host" create)cd -- \"\$_iod\"
$(_daemon_vars "$host")
BIND_RAW=$(_shq "$(_server_bind_pattern)")
$_DAEMON_FUNCS
$_DAEMON_START"
}

cmd_start_servers() {
    _validate_server_list
    log "Starting iperf2 -s on port $IPERF_PORT (parallel x$IPERF_SSH_JOBS)..."
    parallel_hosts _worker_start_server
    _fleet_failed "start-servers: ${#PARALLEL_FAILED[@]} failure(s)"
}

#------------------------------------------------------------------------------
# Every run script samples the CPU for --duration plus this many seconds,
# and waits for the sampler before it ends, so a round lasts at least
# --duration + CPU_SAMPLE_TAIL seconds. `hints` sizes runs from the same
# value.
CPU_SAMPLE_TAIL=4

cmd_create_scripts() {
    _ensure_run_id
    _validate_server_list
    log "Generating per-host client run scripts (every host as client to every peer)..."
    log "Run ID: $RUN_ID"
    # Slurp the host list into a plain array up front. Nested `while read
    # <<<` loops have produced empty inner iterations in the field that I
    # haven't been able to reproduce locally; iterating arrays sidesteps
    # the here-string mechanism entirely and is easier to reason about.
    local hosts_arr=() h
    while IFS= read -r h; do
        [ -z "$h" ] && continue
        hosts_arr+=("$h")
    done < <(read_servers)
    [ "${#hosts_arr[@]}" -gt 0 ] || die "No hosts in server list"

    # Resolve each peer's data-plane IP when --bind (or --server-bind) is
    # set, so the generated run scripts can `iperf -c <data_plane_ip>`
    # instead of connecting to the SSH/login IP (which may route over the
    # wrong NIC). No-op when neither is set.
    _resolve_dial_ips

    build_host_idx

    # Track per-host target counts so we can show the user the load
    # distribution after generation. Every host is a client to every
    # other host (one iperf invocation per directed edge), so counts
    # should be N-1 for all hosts.
    local target_counts=()
    local src

    for src in "${hosts_arr[@]}"; do
        local src_safe; src_safe=$(_sanitize_host "$src")
        local script="$SCRIPTS_DIR/run_${src_safe}_${RUN_ID}.sh"

        # Every host is a client against every other host -- unless the
        # server list is a pair grid, in which case only the enabled
        # directed edges get a client invocation. Each directed edge
        # (src -> dst) is its own iperf2 invocation, producing a log
        # with exactly one direction's data. This sidesteps the iperf2
        # --full-duplex CSV reporting quirks (per-direction row vs
        # SUM-of-both-directions row) that made cell values unreliable
        # across -P values and iperf2 builds.
        local targets=() t
        for t in "${hosts_arr[@]}"; do
            [ "$t" = "$src" ] && continue
            pair_enabled "$src" "$t" || continue
            targets+=("$t")
        done

        # Hard guard: every host must end up with the target count the
        # input calls for -- N-1 in full mesh, the grid row's count when
        # a pair grid restricts the mesh. An unexpected shortfall means
        # the run script would silently no-op for that source, and the
        # pivot would show '-(1)' for everything in that row -- the
        # exact failure mode we saw before this guard was added. (A grid
        # row that legitimately enables 0 pairs is fine: the host still
        # runs its CPU sampler and receives traffic.)
        local expected_targets=$(( ${#hosts_arr[@]} - 1 ))
        [ "$_GRID_PRESENT" = "1" ] && expected_targets="${GRID_TX_COUNT[$src]:-0}"
        if [ "${#targets[@]}" -ne "$expected_targets" ]; then
            die "create-scripts: $src ended up with ${#targets[@]} target(s), expected $expected_targets. Server list: ${hosts_arr[*]}"
        fi

        target_counts+=("${#targets[@]}")

        local targets_str="" conn_ips_str="" qt qc
        for t in "${targets[@]}"; do
            _dqin_to qt "$t"
            targets_str+="\"$qt\" "
            # Parallel array: conn IP to actually feed to iperf -c. When
            # --bind isn't set (or PEER_BIND_IPS is empty) this stays
            # empty per slot and the generated script falls back to the
            # login IP. We resolved every host in _resolve_peer_bind_ips
            # so missing entries here mean --bind wasn't set.
            _dqin_to qc "${PEER_BIND_IPS[$t]:-}"
            conn_ips_str+="\"$qc\" "
        done

        cat > "$script" <<EOF || die "create-scripts: could not write $script"
#!/usr/bin/env bash
# Auto-generated by iperf-orchestrator. Do not edit by hand.
# Source host: $(_cmt "$src")
# Run ID:      $(_cmt "$RUN_ID")
# Targets:     $(_cmt "${targets[*]}")
#
# Runs one unidirectional iperf2 against each target. One iperf -c per
# directed (src -> dst) edge, producing a log with exactly one
# direction's bytes. The peer host's matching script handles the reverse
# direction, so both directions are measured simultaneously across the
# fleet. Filenames embed both host and run-id so multiple hosts whose
# \$REMOTE_DIR is on a shared filesystem (e.g. NFS home) don't overwrite
# each other.
set -u

START_TIME="\${1:-0}"
SINGLE_TARGET="\${2:-}"
# A third argument "receive" runs no clients: this host only receives in
# this round of a sequential mode, so the script only samples its CPU for
# the round (IO-055) and leaves its status file to its own rounds.
RECEIVE_ONLY=0
[ "\${3:-}" = receive ] && RECEIVE_ONLY=1
SOURCE="$(_dqin "$src")"
RUN_ID="$(_dqin "$RUN_ID")"
PORT=$IPERF_PORT
DURATION=$IPERF_DURATION
TEST_TIMEOUT=${IPERF_TEST_TIMEOUT:-$((IPERF_DURATION + 30))}
PARALLEL=$IPERF_STREAMS
BIND_RAW="$(_dqin "$IPERF_BIND")"
TARGETS=( $targets_str )
# Parallel to TARGETS: the data-plane IP to feed to iperf -c. Empty
# slots fall back to the matching TARGETS entry (the SSH/login IP), so
# this is a no-op when --bind is unset.
TARGET_CONN_IPS=( $conn_ips_str )
HOST_FLOWS=$IPERF_HOST_FLOWS

# Hard per-test cap: iperf2's -t bounds the send window, but a client that
# can't connect or wedges on a dead peer sits past it and stalls the whole
# round's wait. Wrap each iperf -c in coreutils timeout where available;
# TEST_TIMEOUT=0 disables the cap.
TIMEOUT_CMD=""
if [ "\$TEST_TIMEOUT" -gt 0 ] && command -v timeout >/dev/null 2>&1; then
    TIMEOUT_CMD="timeout \${TEST_TIMEOUT}s"
fi

cd "\$(dirname "\$0")"

# Sanitizer matching the orchestrator's _sanitize_host(). Keeps file
# names safe for IPv6 hostnames like [fe80::1] and any host with \`:\`,
# \`/\`, \`[\`, \`]\`, or whitespace. Real hostname is preserved inside
# headers (# pair_a=..., # host=...) so the parser sees the truth.
_san() { printf '%s' "\$1" | tr ':/[] \\t' '_______'; }
SOURCE_SAFE=\$(_san "\$SOURCE")

# Record this script's session (shared_tools IO-007): sshd starts each
# remote command in a session of its own, and everything this script
# starts stays in it -- its iperf clients and CPU sampler, including the
# clients coreutils timeout moves into process groups of their own. If
# the orchestrator is interrupted, it reads this file and stops the whole
# session, which a killed ssh client would otherwise leave running to the
# end of the round. The file goes again when the script ends, however it
# ends.
SID_FILE="iperf_run_\${SOURCE_SAFE}_\${RUN_ID}.sid"
_sid=\$(ps -o sid= -p \$\$ 2>/dev/null | tr -d ' ')
[ -n "\$_sid" ] || _sid=\$(sed 's/.*) //' /proc/\$\$/stat 2>/dev/null | cut -d' ' -f4)
case "\$_sid" in
    ''|*[!0-9]*) ;;
    *) echo "\$_sid" > "\$SID_FILE" && trap 'rm -f "\$SID_FILE"' EXIT ;;
esac

# Resolve --bind. The value is a substring matched against this host's
# 'ip -o -4 addr show' output (full line, so it matches against iface
# name OR address). The first matching line's IPv4 wins.
BIND_ARG=""
BIND_IP=""
BIND_IFACE=""
if [ -n "\$BIND_RAW" ] && [ "\$RECEIVE_ONLY" = 0 ]; then
    command -v ip >/dev/null 2>&1 || {
        echo "ERROR: \$SOURCE: --bind needs the 'ip' command, which is not on this host" >&2
        exit 1
    }
    _bind_line=\$(ip -o -4 addr show 2>/dev/null | grep -F -- "\$BIND_RAW" | head -n1)
    [ -n "\$_bind_line" ] || {
        echo "ERROR: \$SOURCE: no interface matched '\$BIND_RAW'" >&2
        exit 1
    }
    BIND_IFACE=\$(echo "\$_bind_line" | awk '{print \$2}')
    BIND_IP=\$(echo "\$_bind_line"    | awk '{print \$4}' | cut -d/ -f1)
    BIND_ARG="-B \$BIND_IP"
    echo "[bind] \$SOURCE: '\$BIND_RAW' -> iface=\$BIND_IFACE ip=\$BIND_IP"
fi

# Synchronized launch: wait until START_TIME (epoch seconds), if given.
if [ "\$START_TIME" -gt 0 ]; then
    now=\$(date +%s)
    if [ "\$START_TIME" -gt "\$now" ]; then
        sleep \$(( START_TIME - now ))
    fi
fi

# Pick the target list: a single target overrides the full list (used by
# sequential-pair mode, which calls this script once per pair). When a
# single target is given we still want its resolved conn IP (if --bind
# was set), so look it up in the parallel TARGETS / TARGET_CONN_IPS
# arrays and fall back to the target itself when nothing matches.
if [ "\$RECEIVE_ONLY" = 1 ]; then
    run_targets=()
    run_conn_ips=()
elif [ -n "\$SINGLE_TARGET" ]; then
    run_targets=( "\$SINGLE_TARGET" )
    _single_conn="\$SINGLE_TARGET"
    for ((_i=0; _i<\${#TARGETS[@]}; _i++)); do
        if [ "\${TARGETS[\$_i]}" = "\$SINGLE_TARGET" ]; then
            _single_conn="\${TARGET_CONN_IPS[\$_i]:-\$SINGLE_TARGET}"
            [ -z "\$_single_conn" ] && _single_conn="\$SINGLE_TARGET"
            break
        fi
    done
    run_conn_ips=( "\$_single_conn" )
else
    run_targets=( "\${TARGETS[@]}" )
    run_conn_ips=( "\${TARGET_CONN_IPS[@]}" )
fi

STATUS_FILE="iperf_run_\${SOURCE_SAFE}_\${RUN_ID}.status"

[ "\$RECEIVE_ONLY" = 1 ] || echo "\$(date '+%F %T') START \$SOURCE -> \${run_targets[*]}" >> "\$STATUS_FILE"

# Start CPU sampling. We want to capture the test window plus a small tail
# so the "after" baseline is visible. mpstat with -P ALL gives per-core
# breakdown; that's important because softirq load on a single hashed core
# can be the bottleneck even when the box-wide average looks fine.
#
# If mpstat isn't installed we fall back to sampling /proc/stat directly,
# which gives box-wide CPU but no per-core. The fallback file format is
# made deliberately distinguishable from mpstat's so the parser can tell
# them apart. We always prepend a "# host=<original>" line so the parser
# knows the unsanitized hostname even if the on-disk filename was
# rewritten. Each run of this script adds its samples to the log, header
# and all: in sequential-pair it runs once per target, and every round's
# samples are kept (IO-054). distribute-scripts starts the log afresh.
SAMPLE_DURATION=\$(( DURATION + $CPU_SAMPLE_TAIL ))
cpu_log="cpu_\${SOURCE_SAFE}_\${RUN_ID}.log"
cpu_pid=""

{
    echo "# host=\$SOURCE"
    if command -v mpstat >/dev/null 2>&1; then
        LC_ALL=C S_TIME_FORMAT=ISO mpstat -P ALL 1 "\$SAMPLE_DURATION" 2>&1
    else
        echo "# fallback=proc_stat host=\$SOURCE samples=\$SAMPLE_DURATION"
        for _ in \$(seq 1 "\$SAMPLE_DURATION"); do
            date '+%F %T'
            head -n1 /proc/stat
            sleep 1
        done
    fi
} >> "\$cpu_log" 2>&1 &
cpu_pid=\$!

# Even hosts with no client work still receive inbound traffic from their
# peers, so we want CPU samples from them too. They skip the iperf-client
# loop but still wait for the sampler.
if [ \${#run_targets[@]} -gt 0 ]; then
    # Fire every client in parallel and wait for the whole batch. Each
    # invocation is unidirectional: the peer host's matching script
    # handles the reverse direction simultaneously, so both directions
    # are measured without iperf2 SUM-row ambiguity.
    # When HOST_FLOWS>1 we fire that many concurrent iperf processes
    # per directed edge so the cell value reflects the aggregate
    # bandwidth of N parallel flows. Each flow gets its own log; the
    # parser sums them per pair via mbps*duration / wall_time.
    # -y C gives CSV summaries; -e enables enhanced reports.
    pids=()
    for (( ti=0; ti<\${#run_targets[@]}; ti++ )); do
        target="\${run_targets[\$ti]}"
        # Connection IP: the peer's data-plane IP when --bind was set;
        # otherwise the SSH/login IP from servers.txt. We keep \$target
        # as pair_b in the header so the analysis labels match the
        # server-list hostnames (the conn IP is informational only).
        conn_ip="\${run_conn_ips[\$ti]:-\$target}"
        [ -z "\$conn_ip" ] && conn_ip="\$target"
        target_safe=\$(_san "\$target")
        echo "\$(date '+%F %T') testing -> \$target [\$conn_ip] (x\$HOST_FLOWS)" >> "\$STATUS_FILE"
        for (( flow=1; flow<=HOST_FLOWS; flow++ )); do
            if [ "\$HOST_FLOWS" -gt 1 ]; then
                out="iperf_test_\${SOURCE_SAFE}_to_\${target_safe}_f\${flow}_\${RUN_ID}.log"
            else
                out="iperf_test_\${SOURCE_SAFE}_to_\${target_safe}_\${RUN_ID}.log"
            fi
            (
                # Header line consumed by the parser. Keys are space-separated to keep parsing trivial.
                # full_duplex=0 tells parse-csv this log carries one direction only (pair_a -> pair_b).
                # conn_ip records the actual destination handed to iperf -c, which differs from pair_b
                # when the login IP and data-plane NIC live on different interfaces.
                echo "# pair_a=\$SOURCE pair_b=\$target conn_ip=\$conn_ip run_id=\$RUN_ID duration=\$DURATION port=\$PORT parallel=\$PARALLEL host_flows=\$HOST_FLOWS flow=\$flow full_duplex=0 bind_iface=\$BIND_IFACE bind_ip=\$BIND_IP test_start=\$(date +%s)" > "\$out"
                # Build the exact iperf invocation as a single string and
                # echo it into the per-test log BEFORE running. Anyone
                # debugging a failure can copy-paste this directly.
                cmd="\${TIMEOUT_CMD:+\$TIMEOUT_CMD }iperf -c \$conn_ip -p \$PORT -t \$DURATION -P \$PARALLEL $(_dqin "$IPERF_EXTRA_ARGS") \$BIND_ARG -e -y C"
                echo "# cmd: \$cmd" >> "\$out"
                \$TIMEOUT_CMD iperf -c "\$conn_ip" -p "\$PORT" -t "\$DURATION" -P "\$PARALLEL" $IPERF_EXTRA_ARGS_Q \$BIND_ARG -e -y C >> "\$out" 2>&1
                rc=\$?
                # iperf2 sometimes returns 0 even when the connection failed
                # (it writes "connect failed" to stdout and exits cleanly).
                # Catch both: non-zero exit OR known error tokens in output.
                if [ "\$rc" -ne 0 ] || grep -qE 'connect failed|Connection refused|Connection timed out|bind failed|No route to host|read failed|write failed' "\$out"; then
                    err_tail=\$(grep -E 'connect failed|Connection (refused|timed out)|bind failed|No route to host|read failed|write failed' "\$out" | head -n1)
                    # coreutils timeout exits 124 when it had to kill the client.
                    if [ -z "\$err_tail" ] && [ "\$rc" -eq 124 ] && [ -n "\$TIMEOUT_CMD" ]; then
                        err_tail="killed by test timeout after \${TEST_TIMEOUT}s"
                    fi
                    [ -z "\$err_tail" ] && err_tail="exit_status=\$rc"
                    echo "# exit_status: \$rc" >> "\$out"
                    # Say so in the test log too: parse-csv puts it in the
                    # row's error column (IO-065).
                    if [ "\$rc" -eq 124 ] && [ -n "\$TIMEOUT_CMD" ]; then
                        echo "# killed by test timeout after \${TEST_TIMEOUT}s" >> "\$out"
                    fi
                    # Surface failure into the per-host SSH log (which is
                    # collected back as run_<host>.log) so the operator
                    # sees the inciting command without having to grep
                    # every iperf_test_*.log.
                    echo "[FAIL] \$SOURCE -> \$target [\$conn_ip] flow=\$flow: \$err_tail" >&2
                    echo "       cmd: \$cmd" >&2
                fi
            ) &
            pids+=(\$!)
        done
    done

    for p in "\${pids[@]}"; do
        wait "\$p" || true
    done
fi

# Wait for the CPU sampler to finish its window. It runs for DURATION+$CPU_SAMPLE_TAIL
# seconds so it captures a couple of post-test samples too.
if [ -n "\$cpu_pid" ]; then
    wait "\$cpu_pid" 2>/dev/null || true
fi

[ "\$RECEIVE_ONLY" = 1 ] || echo "\$(date '+%F %T') DONE" >> "\$STATUS_FILE"
EOF
        chmod +x "$script" || die "create-scripts: could not make $script executable"
        vlog "  created $script (targets: ${#targets[@]})"
    done

    # Summarize the client-load distribution so the user can confirm the
    # fan-out. Every host is now a client to every other host, so all
    # counts should equal N-1 and total iperf processes per host = (N-1)
    # * IPERF_HOST_FLOWS. Total directed edges across the fleet = N*(N-1)
    # and total iperf processes = N*(N-1)*IPERF_HOST_FLOWS.
    if [ ${#target_counts[@]} -gt 0 ]; then
        local mn=${target_counts[0]} mx=${target_counts[0]} sum=0 c
        for c in "${target_counts[@]}"; do
            [ "$c" -lt "$mn" ] && mn=$c
            [ "$c" -gt "$mx" ] && mx=$c
            sum=$((sum + c))
        done
        local n=${#target_counts[@]}
        # Integer mean to one decimal: (sum*10)/n with rounding
        local mean10=$(( (sum * 10 + n / 2) / n ))
        local total_procs=$(( sum * IPERF_HOST_FLOWS ))
        if [ "$IPERF_HOST_FLOWS" -gt 1 ]; then
            log "Client load: min=$mn, max=$mx, mean=$((mean10/10)).$((mean10%10)), edges=$sum, flows/edge=$IPERF_HOST_FLOWS, total iperf procs=$total_procs"
        else
            log "Client load: min=$mn, max=$mx, mean=$((mean10/10)).$((mean10%10)), total tests=$sum"
        fi
    fi

    vlog "All run scripts created in $SCRIPTS_DIR"
}

#------------------------------------------------------------------------------
_worker_distribute_script() {
    local host="$1"
    local host_safe; host_safe=$(_sanitize_host "$host")
    local script="$SCRIPTS_DIR/run_${host_safe}_${RUN_ID}.sh"
    local remote_name="run_iperf_${host_safe}_${RUN_ID}.sh"
    if [ ! -f "$script" ]; then
        warn "  no script for $host (run create-scripts first)"
        return 1
    fi
    # Only delete files belonging to this run-id so prior runs sharing
    # the same $REMOTE_DIR aren't collateral damage. The run id is quoted
    # as well: a '*' or a space in it must not widen what rm matches.
    local rd h statuses="" cpus=""
    _sqin_to rd "$REMOTE_DIR"
    # This run's test logs, by _iorunlog (IO-009), and each listed host's
    # status file by its exact name: not iperf_run_*_<run-id>.status,
    # which also matches a run whose id ends in _<run-id>. Its CPU log
    # too, by name: each run of the script adds to it (IO-054), so an
    # earlier attempt at this run must not leave its samples there.
    while IFS= read -r h; do
        [ -n "$h" ] && statuses+=" $(_shq "iperf_run_$(_sanitize_host "$h")_${RUN_ID}.status")"
        [ -n "$h" ] && cpus+=" $(_shq "cpu_$(_sanitize_host "$h")_${RUN_ID}.log")"
    done < <(read_servers)
    local clean_run="( cd '$rd' && $(_run_log_pred)for _iof in iperf_test_*.log; do _iorunlog \"\$_iof\" && rm -f -- \"\$_iof\"; done; rm -f --$statuses$cpus ); "
    # The script goes to a temp name first and is then renamed over the
    # real one, after rm -f has removed whatever stood there: a symlink
    # planted at the run script's name is replaced, never followed (a
    # plain mv onto a symlink to a directory would move the file into
    # that directory). Each step re-checks REMOTE_DIR (IO-003).
    local tmp=".${remote_name}.$$.${RANDOM}.tmp"
    local q_tmp q_dst
    q_tmp=$(_shq "$REMOTE_DIR/$tmp"); q_dst=$(_shq "$REMOTE_DIR/$remote_name")
    if ssh_run "$host" "$(_remote_dir_guard "$host" create)${clean_run}rm -f $q_tmp" \
       && scp_to "$script" "$host" "$REMOTE_DIR/$tmp" \
       && ssh_run "$host" "$(_remote_dir_guard "$host")chmod +x $q_tmp && rm -f -- $q_dst && mv -f -- $q_tmp $q_dst"; then
        vlog "  OK: $host"
    else
        warn "  FAILED: $host"
        return 1
    fi
}

cmd_distribute_scripts() {
    _resolve_existing_run
    _validate_server_list
    [ -d "$SCRIPTS_DIR" ] || die "no generated scripts at $SCRIPTS_DIR; run create-scripts first"
    log "Distributing run scripts to each host (parallel x$IPERF_SSH_JOBS)..."
    parallel_hosts _worker_distribute_script

    _fleet_failed "distribute-scripts had ${#PARALLEL_FAILED[@]} failure(s)" || return 1
    vlog "All run scripts distributed"
}

#------------------------------------------------------------------------------
# Stop this run's work on one host after an interrupt (shared_tools IO-007).
# A real ssh does not end the remote command when the client dies, so
# killing our ssh jobs leaves each host's run script (or rolling loop)
# running to the end of its window, still sampling and launching clients,
# and then writing DONE. The script recorded its session id (sshd gives
# each remote command a session of its own) in iperf_run_<host>_<run-id>.sid.
# Stop every process in that session -- a process group is not enough,
# since coreutils timeout moves each iperf client into a group of its own
# -- but only if the session's leader still names this run's script or
# sid file on its command line, so a stale file (an id since reused) never
# makes us signal anything else. SIGTERM first, SIGKILL for whatever is
# left after two seconds. Then mark the run INTERRUPTED in its status file,
# which `status` shows. A host with no sid file is left alone: its part of
# the run already ended.
_worker_stop_run() {
    local host="$1" safe f st script_mark
    safe=$(_sanitize_host "$host")
    f=$(_shq "iperf_run_${safe}_${RUN_ID}.sid")
    st=$(_shq "iperf_run_${safe}_${RUN_ID}.status")
    script_mark=$(_shq "run_iperf_${safe}_${RUN_ID}.sh")
    local s
    s="cd $(_shq "$REMOTE_DIR") 2>/dev/null || exit 0; [ -f $f ] || exit 0; "
    s+="_iosid=\$(head -n 1 $f); rm -f $f; "
    s+="case \"\$_iosid\" in ''|*[!0-9]*|0|1) _iosid='' ;; esac; "
    # The processes in session \$_iosid. Every process as "pid pgid sid",
    # from ps, or from /proc where there is no ps; then those whose session
    # (not process group: timeout makes groups of its own) is the run's.
    s+="_iosess() { if command -v ps >/dev/null 2>&1; then ps -e -o pid=,pgid=,sid= 2>/dev/null; "
    s+="else for _iop in /proc/[0-9]*; do echo \"\${_iop#/proc/} \$(sed 's/.*) //' \"\$_iop/stat\" 2>/dev/null | cut -d' ' -f3,4)\"; done; fi "
    s+="| awk -v s=\"\$_iosid\" '\$3 == s {print \$1}'; }; "
    s+="if [ -n \"\$_iosid\" ]; then "
    s+="_ioargs=\$(tr '\\0' ' ' < /proc/\$_iosid/cmdline 2>/dev/null) || _ioargs=\$(ps -o args= -p \"\$_iosid\" 2>/dev/null); "
    s+="case \"\$_ioargs\" in *$script_mark*|*$f*) "
    s+="kill -TERM \$(_iosess) 2>/dev/null; "
    s+="for _ in 1 2 3 4 5 6 7 8 9 10; do [ -n \"\$(_iosess)\" ] || break; sleep 0.2; done; "
    s+="_iorest=\$(_iosess); [ -z \"\$_iorest\" ] || kill -KILL \$_iorest 2>/dev/null ;; esac; fi; "
    s+="tail -n 1 $st 2>/dev/null | grep -q DONE || echo \"\$(date '+%F %T') INTERRUPTED\" >> $st; true"
    ssh_run "$host" "$s"
}

# Signal handler: on Ctrl-C or SIGTERM during start, run-tests or cmd_all,
# stop this run's work on every host (_worker_stop_run), then the iperf
# daemons we spawned, so nothing lingers. Both steps are idempotent and
# parallel. A second Ctrl-C or SIGTERM does not cut them short (IO-041):
# it only says that the stop is still going on.
_orchestrator_signal_cleanup() {
    trap '_orchestrator_signal_again' INT TERM
    trap - EXIT
    warn "interrupted; stopping this run and the iperf servers on all hosts"
    _orchestrator_stop_all
    exit 130
}

# EXIT handler for all and run (IO-024), set when start-servers begins and
# cleared once stop-servers has run: an error that ends the run in between
# (a failed gate, the --bind check, a step of the analysis that cannot go
# on) would otherwise leave every daemon that started listening until
# someone ran stop. It does what the
# signal handler does and keeps the error's exit status. Bash does not run
# it in subshells, so a worker's own exit never sets it off; it clears
# itself first, so an error inside it ends the clean-up, not a loop.
_orchestrator_exit_cleanup() {
    local rc=$?
    trap - EXIT
    trap '_orchestrator_signal_again' INT TERM
    warn "the run stopped with an error (exit status $rc); stopping this run and the iperf servers on all hosts before exiting (the files on the hosts stay)"
    _orchestrator_stop_all
    exit "$rc"
}

# Ctrl-C or SIGTERM while a handler above is stopping things.
_orchestrator_signal_again() {
    warn "still stopping this run and the iperf servers on all hosts: this ends once every host has answered, or ssh has given up on it (after ConnectTimeout, 10 s by default). SIGKILL (kill -9) ends it at once and leaves running whatever it has not stopped yet."
}

# --single-server can only be used by a sequential-host round, against a
# host in the list. run-tests checks it once the scripts are out; all,
# run and start check it here first, before any host is contacted, so a
# value they cannot use starts no daemon (IO-024).
_check_single_server() {
    [ -n "$IPERF_SINGLE_SERVER" ] || return 0
    [ "$1" = "sequential-host" ] \
        || die "--single-server only applies to sequential-host mode (got $1)"
    _validate_server_list
    read_servers | grep -xF -- "$IPERF_SINGLE_SERVER" >/dev/null \
        || die "--single-server: '$IPERF_SINGLE_SERVER' is not in the server list"
}

# What both handlers do: end this run's ssh jobs, then stop this run's work
# on every host and the iperf daemons. Best effort throughout.
_orchestrator_stop_all() {
    # First end this run's own ssh jobs (a test round still in flight).
    # A Ctrl-C at a terminal reaches them anyway, but a SIGTERM sent to
    # this process alone does not: they would run on until the round
    # ended, and the stop below waited for them. Each job is a subshell
    # running ssh, so take its children (pkill -P) and then the job.
    local j
    for j in $(jobs -p); do
        command -v pkill >/dev/null 2>&1 && pkill -TERM -P "$j" 2>/dev/null
        kill -TERM "$j" 2>/dev/null
    done
    # Best-effort: don't let a failure here mask the original signal.
    if [ -n "${RUN_ID:-}" ]; then
        _validate_server_list && parallel_hosts _worker_stop_run || true
    fi
    cmd_stop_servers || true
}

# _check_mode VERB MODE: refuse a run mode that is none of the four (IO-023).
# One typed on the command line is refused as an unknown argument, so a bad
# MODE here came from the plan's mode= or IPERF_MODE. gen, start, run, all
# and run-tests check it after reading their own arguments, so a mode given
# there still wins (`gen parallel` repairs the plan), and before they contact
# any host.
_check_mode() {
    case "$2" in
        parallel|sequential-host|sequential-pair|rolling) return 0 ;;
    esac
    local from="IPERF_MODE / mode= in the plan"
    [ -n "$PLAN_FILE" ] && [ -f "$PLAN_FILE" ] && from+=" $(_plan_name)"
    die "$1: unknown mode $(_shown "$2") from $from (expected parallel, sequential-host, sequential-pair or rolling). No host was contacted."
}

cmd_run_tests() {
    # --keep-going, or a caller's (all, start, run) own keep_going, lets
    # the round go ahead when distributing the scripts failed on a host.
    local kg="${keep_going:-0}" mode="" a
    for a in "$@"; do
        case "$a" in
            --keep-going) kg=1 ;;
            # One mode at most, as with run and start; any other word is
            # refused, not dropped (IO-035).
            parallel|sequential-host|sequential-pair|rolling)
                [ -z "$mode" ] || die "run-tests: unknown argument: $a (a mode was already given: $mode)"
                mode="$a" ;;
            *) die "run-tests: unknown argument: $a (expected a mode and/or --keep-going)" ;;
        esac
    done
    mode="${mode:-${IPERF_MODE:-parallel}}"
    _check_mode run-tests "$mode"
    if [ -n "$IPERF_SINGLE_SERVER" ] && [ "$mode" != "sequential-host" ]; then
        die "--single-server only applies to sequential-host mode (got $mode)"
    fi
    # Without --run-id, run the run that create-scripts (and
    # distribute-scripts) staged, if 'latest' names one whose round has
    # not begun, rather than start a second run beside it (IO-046). Its
    # scripts are still written and copied again below, with this
    # command's settings.
    if [ "${_RUN_ID_EXPLICIT:-0}" = 0 ] && [ -z "$RUN_ID" ] && [ -L "$RESULTS_BASE/latest" ]; then
        local staged f
        staged=$(readlink "$RESULTS_BASE/latest" 2>/dev/null)
        case "$staged" in ""|.|..|*/*) staged="" ;; esac
        if [ -n "$staged" ] && [ ! -e "$RESULTS_BASE/$staged/.run_mode" ] \
           && ! grep -q '\] Mode: ' "$RESULTS_BASE/$staged/logs/orchestrator.log" 2>/dev/null; then
            for f in "$RESULTS_BASE/$staged/scripts/"run_*.sh; do
                [ -f "$f" ] || continue
                RUN_ID="$staged"
                _ensure_run_id
                log "Run ID: $RUN_ID (staged by create-scripts)"
                break
            done
        fi
    fi
    # rolling is self-starting (doesn't use per-host run scripts).
    # Other modes generate + distribute the per-host scripts as part
    # of run-tests so users don't have to chain create-scripts and
    # distribute-scripts by hand.
    if [ "$mode" = "rolling" ]; then
        _ensure_run_id
        _validate_server_list
        # Rolling mode is self-starting (no create-scripts step), so it
        # needs its own peer-IP probe before _run_rolling spawns iperf.
        _resolve_dial_ips
    else
        cmd_create_scripts
        # A host without its script cannot run the round, so stop here
        # rather than go on to "Mode: parallel" and run nothing on it
        # (shared_tools IO-008), unless told to keep going.
        if ! cmd_distribute_scripts; then
            if [ "$kg" = "1" ]; then
                warn "run-tests: continuing without the host(s) that failed distribute-scripts (--keep-going)"
                _step_failed distribute-scripts ${PARALLEL_FAILED[@]+"${PARALLEL_FAILED[@]}"}
            else
                die "run-tests: distribute-scripts failed on ${#PARALLEL_FAILED[@]} host(s); fix them and re-run, or pass --keep-going to test the rest"
            fi
        fi
    fi
    # Install the interrupt handler, unless a caller (all, run) already
    # has: then leave it in place at the end too, or a Ctrl-C during that
    # caller's collect and process steps would no longer stop the daemons.
    local own_trap=1
    [ -n "$(trap -p INT)" ] && own_trap=0
    trap '_orchestrator_signal_cleanup' INT TERM
    local n_hosts; n_hosts=$(read_servers | wc -l)
    [ "$n_hosts" -ge 2 ] || die "run-tests needs at least 2 hosts (got $n_hosts)"
    log "Mode: $mode  Run ID: $RUN_ID"
    # What `status` needs to read a run's progress while it runs (IO-074):
    # its mode and any --single-server target. .run_mode is written only
    # when the run ends.
    {
        printf 'mode=%s\n' "$mode"
        [ -z "$IPERF_SINGLE_SERVER" ] || printf 'single_server=%s\n' "$IPERF_SINGLE_SERVER"
    } > "$RESULTS_DIR/.run_start"
    # Rounds add to their hosts' run logs (IO-054): start this run's empty.
    if [ "$mode" != rolling ]; then
        while IFS= read -r h; do
            [ -n "$h" ] && : > "$LOGS_DIR/run_$(_sanitize_host "$h").log"
        done < <(read_servers)
    fi
    _ROUND_FAILED=()

    case "$mode" in
        parallel)         _run_one_round "$(( $(date +%s) + START_DELAY ))" "" ;;
        sequential-host)
            if [ -n "$IPERF_SINGLE_SERVER" ]; then
                _run_all_to_one "$IPERF_SINGLE_SERVER"
            else
                while IFS= read -r h; do [ -n "$h" ] && _run_one_round 0 "" "$h"; done < <(read_servers)
            fi
            ;;
        sequential-pair)
            # One directed iperf connection on the wire at any moment.
            # Iterates every (s, d) where s != d, so both directions of
            # each unordered pair are measured in separate rounds.
            local hosts=()
            while IFS= read -r h; do [ -n "$h" ] && hosts+=("$h"); done < <(read_servers)
            local s d
            for s in "${hosts[@]}"; do
                for d in "${hosts[@]}"; do
                    [ "$s" = "$d" ] && continue
                    pair_enabled "$s" "$d" || continue
                    _run_one_round 0 "$d" "$s"
                done
            done
            ;;
        rolling)          _run_rolling ;;
    esac

    printf '%s\n' "$mode" > "$RESULTS_DIR/.run_mode"
    # A host whose part of the round ended in an error (its log under
    # logs/ says which) is a failed step for all and run (IO-045); the
    # round itself goes on, and run-tests' own exit status is as it was.
    if [ "${#_ROUND_FAILED[@]}" -gt 0 ]; then
        local -A _rf_seen=()
        local _rf _rf_hosts=()
        for _rf in "${_ROUND_FAILED[@]}"; do
            [ -n "${_rf_seen[$_rf]:-}" ] && continue
            _rf_seen[$_rf]=1; _rf_hosts+=("$_rf")
        done
        _step_failed run-tests "${_rf_hosts[@]}"
    fi
    [ "$own_trap" = 1 ] && trap - INT TERM
    return 0
}

# The round's ssh sessions (parallel, all->one, rolling) are opened at
# most --ssh-jobs at a time (IO-042): a jump host's sshd refuses logins
# beyond its MaxStartups. Each session stays open until its host's part
# ends, so the cap is on the opening only. A session is opening until the
# first line its remote command prints, _SESSION_OPEN, is in its log, or
# it has ended. _OPENING holds, in threes, the pid, the log and the log's
# size when the session started, of those opening: a host's log can hold
# its earlier rounds (IO-054), so only what follows that size is read.
_SESSION_OPEN='iperf-orchestrator: session open'
_OPENING=()
# _opening_wait MAX: return once fewer than MAX sessions are opening.
_opening_wait() {
    local max="$1" i still
    while :; do
        still=()
        for ((i = 0; i < ${#_OPENING[@]}; i += 3)); do
            kill -0 "${_OPENING[i]}" 2>/dev/null || continue
            tail -c "+$(( _OPENING[i+2] + 1 ))" "${_OPENING[i+1]}" 2>/dev/null \
                | grep -qxF -- "$_SESSION_OPEN" && continue
            still+=("${_OPENING[i]}" "${_OPENING[i+1]}" "${_OPENING[i+2]}")
        done
        _OPENING=(${still[@]+"${still[@]}"})
        [ $(( ${#_OPENING[@]} / 3 )) -lt "$max" ] && return 0
        sleep 0.1 2>/dev/null || sleep 1
    done
}

# Rolling probe: each host runs an independent loop for IPERF_TOTAL_TIME
# seconds. Each iteration: pick the least-tested peer (random tiebreak),
# small jitter to desync hosts, run one short iperf -c, log result. No
# global scheduler -- per-host probes are independent. Scales to any N
# because each host has at most one outbound flow at any moment.
_run_rolling() {
    log "Rolling: ${IPERF_TOTAL_TIME}s wall-time, ${IPERF_DURATION}s per test, up to ${IPERF_HOST_FLOWS} flow(s) per host"
    local test_timeout="${IPERF_TEST_TIMEOUT:-$((IPERF_DURATION + 30))}"
    local hosts=()
    while IFS= read -r h; do [ -n "$h" ] && hosts+=("$h"); done < <(read_servers)
    local pids=() src
    _OPENING=()
    for src in "${hosts[@]}"; do
        local peers="" peer_conn_ips_decl="declare -A PEER_CONN_IPS=( " p qp qc
        for p in "${hosts[@]}"; do
            [ "$p" = "$src" ] && continue
            pair_enabled "$src" "$p" || continue
            _dqin_to qp "$p"
            peers+="\"$qp\" "
            # Embed an associative-array entry per peer so the rolling
            # loop can look up the data-plane IP by name. Empty value
            # when --bind wasn't set; the loop falls back to the login IP.
            _dqin_to qc "${PEER_BIND_IPS[$p]:-}"
            peer_conn_ips_decl+="[\"$qp\"]=\"$qc\" "
        done
        peer_conn_ips_decl+=")"
        local src_safe; src_safe=$(_sanitize_host "$src")
        # The snippet below is one double-quoted string; every value in it
        # goes in through the quoting helpers (see _shq).
        local q_src q_safe q_rid rd
        q_src=$(_dqin "$src"); q_safe=$(_dqin "$src_safe"); q_rid=$(_dqin "$RUN_ID")
        _sqin_to rd "$REMOTE_DIR"
        local hostlog="$LOGS_DIR/rolling_${src_safe}.log"
        # Its -v trace (fd 3) goes to this host's session log, as it always
        # has: the hosts' long snippets, traced at once, would interleave.
        # The CPU sampler's bound: the window, plus one probe for those
        # still running at its end (the test timeout, or duration + 30 with
        # none) and a margin for the launch jitter. The loop stops it once
        # its last probe has drained (IO-073). A host with no enabled peers
        # samples the window only.
        local sample_secs="$IPERF_TOTAL_TIME"
        if [ -n "$peers" ]; then
            if [ "$test_timeout" -gt 0 ]; then
                sample_secs=$((IPERF_TOTAL_TIME + test_timeout + 3))
            else
                sample_secs=$((IPERF_TOTAL_TIME + IPERF_DURATION + 33))
            fi
        fi
        _opening_wait "$IPERF_SSH_JOBS"
        ssh_run "$src" "
            echo $(_shq "$_SESSION_OPEN")
            set -u
            $(_remote_dir_guard "$src" create)
            cd '$rd'
            # This loop's session, for an interrupted orchestrator to stop
            # (shared_tools IO-007); see the run script's SID_FILE.
            _sidf=\"iperf_run_${q_safe}_$q_rid.sid\"
            _sid=\$(ps -o sid= -p \$\$ 2>/dev/null | tr -d ' ')
            [ -n \"\$_sid\" ] || _sid=\$(sed 's/.*) //' /proc/\$\$/stat 2>/dev/null | cut -d' ' -f4)
            case \"\$_sid\" in
                ''|*[!0-9]*) ;;
                *) echo \"\$_sid\" > \"\$_sidf\" && trap 'rm -f \"\$_sidf\"' EXIT ;;
            esac
            # Background CPU sampler (mpstat if present, /proc/stat
            # fallback otherwise). Same filename + header format as the
            # parallel/sequential modes, so parse-cpu and make-heatmap
            # consume it unchanged. It samples until the last probe has
            # drained, which can be up to one probe past the window, and is
            # stopped then (IO-073). Started from a subshell, so the loop's
            # waits see only its probes, and through exec, so cpu_pid is
            # mpstat's own.
            cpu_pid=\$( (
                {
                    echo \"# host=$q_src\"
                    if command -v mpstat >/dev/null 2>&1; then
                        LC_ALL=C S_TIME_FORMAT=ISO exec mpstat -P ALL 1 $sample_secs 2>&1
                    else
                        echo \"# fallback=proc_stat host=$q_src samples=$sample_secs\"
                        for _ in \$(seq 1 $sample_secs); do
                            date '+%F %T'
                            head -n1 /proc/stat
                            sleep 1
                        done
                    fi
                } > \"cpu_${q_safe}_$q_rid.log\" 2>&1 < /dev/null &
                echo \$!
            ) )
            # Stop it: only while that pid is still in this loop's session,
            # never a process that has taken its number since.
            _iostopcpu() {
                _iops=\$(ps -o sid= -p \"\$cpu_pid\" 2>/dev/null | tr -d ' ')
                [ -n \"\$_iops\" ] || _iops=\$(sed 's/.*) //' /proc/\$cpu_pid/stat 2>/dev/null | cut -d' ' -f4)
                [ -n \"\$_sid\" ] && [ \"\$_iops\" = \"\$_sid\" ] && kill \"\$cpu_pid\" 2>/dev/null
                return 0
            }
            # Resolve --bind once for this host. The value is a substring
            # matched against 'ip -o -4 addr show'; the first matching
            # line's IPv4 is what we bind to.
            BIND_RAW=\"$(_dqin "$IPERF_BIND")\"
            BIND_ARG=\"\"
            BIND_IP=\"\"
            BIND_IFACE=\"\"
            if [ -n \"\$BIND_RAW\" ]; then
                command -v ip >/dev/null 2>&1 || {
                    echo \"ERROR: $q_src: --bind needs the 'ip' command, which is not on this host\" >&2
                    exit 1
                }
                _bind_line=\$(ip -o -4 addr show 2>/dev/null | grep -F -- \"\$BIND_RAW\" | head -n1)
                [ -n \"\$_bind_line\" ] || {
                    echo \"ERROR: $q_src: no interface matched '\$BIND_RAW'\" >&2
                    exit 1
                }
                BIND_IFACE=\$(echo \"\$_bind_line\" | awk '{print \$2}')
                BIND_IP=\$(echo \"\$_bind_line\"    | awk '{print \$4}' | cut -d/ -f1)
                BIND_ARG=\"-B \$BIND_IP\"
                echo \"[bind] $q_src: '\$BIND_RAW' -> iface=\$BIND_IFACE ip=\$BIND_IP\"
            fi
            # This host's status file, as the run scripts keep theirs:
            # START now, DONE once its loop has ended, so status can tell
            # a finished rolling run from one still going (IO-061).
            _stf=\"iperf_run_${q_safe}_$q_rid.status\"
            echo \"\$(date '+%F %T') START $q_src rolling\" > \"\$_stf\"
            PEERS=( $peers )
            # Same hard per-test cap as the generated run scripts: a probe
            # that wedges on a dead peer must not eat the rolling window.
            TIMEOUT_CMD=\"\"
            if [ $test_timeout -gt 0 ] && command -v timeout >/dev/null 2>&1; then
                TIMEOUT_CMD=\"timeout ${test_timeout}s\"
            fi
            # Peer name -> data-plane IP (or empty when --bind unset).
            # The rolling loop picks targets by name (for fair-share
            # counting) but connects via the resolved conn IP.
            $peer_conn_ips_decl
            # A pair grid can leave this host with no outbound pairs at
            # all (receive-only). Keep the CPU sampler running for the
            # window, but skip the probe loop -- an empty PEERS array
            # would divide by zero at target-pick time.
            if [ \${#PEERS[@]} -eq 0 ]; then
                echo \"[rolling] $q_src: no enabled outbound pairs; sampling CPU only\"
                sleep $IPERF_TOTAL_TIME
                _iostopcpu
                echo \"\$(date '+%F %T') DONE\" >> \"\$_stf\"
                exit 0
            fi
            END_TIME=\$(( \$(date +%s) + $IPERF_TOTAL_TIME ))
            declare -A counts
            for t in \"\${PEERS[@]}\"; do counts[\"\$t\"]=0; done
            seq=0
            active=0
            # Startup jitter: each host begins its loop at a different
            # fraction of a second so initial target picks don't all
            # land at the same wall-clock moment across the fleet.
            sleep 0.\$((RANDOM % 1000))
            while [ \$(date +%s) -lt \$END_TIME ]; do
                # Wait for a slot if we're at the per-host concurrency cap.
                while [ \$active -ge $IPERF_HOST_FLOWS ]; do
                    wait -n 2>/dev/null || wait
                    active=\$((active - 1))
                done
                # A slot can free after the window has closed: then start
                # no more probes (IO-073).
                [ \$(date +%s) -lt \$END_TIME ] || break
                min=999999
                cands=()
                for t in \"\${PEERS[@]}\"; do
                    c=\${counts[\"\$t\"]}
                    if [ \$c -lt \$min ]; then min=\$c; cands=(\"\$t\")
                    elif [ \$c -eq \$min ]; then cands+=(\"\$t\")
                    fi
                done
                target=\${cands[\$((RANDOM % \${#cands[@]}))]}
                conn_ip=\${PEER_CONN_IPS[\"\$target\"]:-\$target}
                [ -z \"\$conn_ip\" ] && conn_ip=\"\$target\"
                target_safe=\$(printf '%s' \"\$target\" | tr ':/[] \\t' '_______')
                seq=\$((seq + 1))
                # Read the count first: bash before 5.2 expands an
                # associative subscript a second time inside \$((...)), so a
                # peer named 'h\$(cmd)' would run cmd there.
                c=\${counts[\"\$target\"]}
                counts[\"\$target\"]=\$((c + 1))
                outfile=\"iperf_test_${q_safe}_to_\${target_safe}_\${seq}_$q_rid.log\"
                # Stagger launches and run iperf in background so multiple
                # flows can be in flight at once.
                (
                    sleep 0.\$((100 + RANDOM % 900))
                    cmd=\"\${TIMEOUT_CMD:+\$TIMEOUT_CMD }iperf -c \$conn_ip -p $IPERF_PORT -t $IPERF_DURATION -P $IPERF_STREAMS $(_dqin "$IPERF_EXTRA_ARGS") \$BIND_ARG -y C\"
                    echo \"# pair_a=$q_src pair_b=\$target conn_ip=\$conn_ip run_id=$q_rid duration=$IPERF_DURATION port=$IPERF_PORT parallel=$IPERF_STREAMS full_duplex=0 bind_iface=\$BIND_IFACE bind_ip=\$BIND_IP test_start=\$(date +%s)\" > \"\$outfile\"
                    echo \"# cmd: \$cmd\" >> \"\$outfile\"
                    \$TIMEOUT_CMD iperf -c \"\$conn_ip\" -p $IPERF_PORT -t $IPERF_DURATION -P $IPERF_STREAMS $IPERF_EXTRA_ARGS_Q \$BIND_ARG -y C >> \"\$outfile\" 2>&1
                    rc=\$?
                    if [ \"\$rc\" -ne 0 ] || grep -qE 'connect failed|Connection refused|Connection timed out|bind failed|No route to host|read failed|write failed' \"\$outfile\"; then
                        err_tail=\$(grep -E 'connect failed|Connection (refused|timed out)|bind failed|No route to host|read failed|write failed' \"\$outfile\" | head -n1)
                        # coreutils timeout exits 124 when it had to kill the
                        # client: say so here and in the test log, as the run
                        # scripts do (IO-065).
                        if [ -z \"\$err_tail\" ] && [ \"\$rc\" -eq 124 ] && [ -n \"\$TIMEOUT_CMD\" ]; then
                            err_tail=\"killed by test timeout after ${test_timeout}s\"
                        fi
                        [ -z \"\$err_tail\" ] && err_tail=\"exit_status=\$rc\"
                        echo \"# exit_status: \$rc\" >> \"\$outfile\"
                        if [ \"\$rc\" -eq 124 ] && [ -n \"\$TIMEOUT_CMD\" ]; then
                            echo \"# killed by test timeout after ${test_timeout}s\" >> \"\$outfile\"
                        fi
                        echo \"[FAIL] $q_src -> \$target [\$conn_ip] seq=\$seq: \$err_tail\" >&2
                        echo \"       cmd: \$cmd\" >&2
                    fi
                ) &
                active=\$((active + 1))
            done
            # Drain any in-flight flows, then stop the sampler, which ran on
            # for them (IO-073).
            wait
            _iostopcpu
            echo \"\$(date '+%F %T') DONE\" >> \"\$_stf\"
        " > "$hostlog" 2>&1 3>&1 &
        pids+=("$!")
        _OPENING+=("$!" "$hostlog" 0)
    done
    log "Rolling loops started on ${#pids[@]} host(s): new probes for ${IPERF_TOTAL_TIME}s, then the ones still running finish..."
    local pid
    local i=0
    for pid in "${pids[@]}"; do
        wait "$pid" || _ROUND_FAILED+=("${hosts[$i]}")
        i=$((i + 1))
    done
    # A dry run's commands went to the session logs with the trace: show them.
    if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
        for src in "${hosts[@]}"; do cat "$LOGS_DIR/rolling_$(_sanitize_host "$src").log" >&3; done
    fi
    log "Rolling phase complete."
}

# All->one round for --single-server: every other host runs its script
# against the one named target, with a synchronized start like parallel
# mode so the flows genuinely overlap. This measures the target's inbound
# under incast — the whole fleet converging on one box — rather than each
# sender's uncontended path to it.
_run_all_to_one() {
    local target="$1"
    read_servers | grep -qxF -- "$target" \
        || die "--single-server: '$target' is not in the server list"
    local sources=() h
    while IFS= read -r h; do
        [ -n "$h" ] || continue
        [ "$h" = "$target" ] && continue
        pair_enabled "$h" "$target" || continue
        sources+=("$h")
    done < <(read_servers)
    [ ${#sources[@]} -ge 1 ] \
        || die "--single-server: no enabled source for '$target' (check the pair grid)"
    log "Single-server round: ${#sources[@]} host(s) -> $target (all->one)"
    _run_one_round "$(( $(date +%s) + START_DELAY ))" "$target" "${sources[@]}"
}

# Run one batch: each named source host invokes its remote run script with
# the given start_time and (optional) single target. With no source list,
# fan out to every host in the server list (this is what `parallel` mode
# uses). With one source, run just it (sequential-host / sequential-pair).
# A batch with named sources also runs the script of each host that only
# receives in it -- the target, or each host a source sends to -- as
# "receive": it samples that host's CPU for the round and starts no
# client, so a receiving host's CPU is sampled as a sender's is (IO-055).
_run_one_round() {
    local start_time="$1" target="$2"; shift 2
    local sources=() receivers=() named=0 h s
    if [ "$#" -gt 0 ]; then
        sources=("$@")
        named=1
        if [ -n "$target" ]; then
            receivers=("$target")
        else
            while IFS= read -r h; do
                [ -n "$h" ] || continue
                for s in "${sources[@]}"; do [ "$h" = "$s" ] && continue 2; done
                for s in "${sources[@]}"; do
                    pair_enabled "$s" "$h" && { receivers+=("$h"); break; }
                done
            done < <(read_servers)
        fi
    else
        while IFS= read -r h; do [ -n "$h" ] && sources+=("$h"); done < <(read_servers)
    fi
    local pids=() who=() src r off
    _OPENING=()
    # The receivers first, so their samplers are running when the
    # senders' clients start. Their sessions count against --ssh-jobs as
    # the senders' do (IO-042).
    for r in ${receivers[@]+"${receivers[@]}"}; do
        local rsafe; rsafe=$(_sanitize_host "$r")
        local rlog="$LOGS_DIR/run_${rsafe}.log"
        printf '=== %s %s -> %s (receiving: CPU samples only) ===\n' "$(ts)" "${sources[*]}" "$r" >> "$rlog"
        _opening_wait "$IPERF_SSH_JOBS"
        off=$(wc -c < "$rlog")
        ssh_run "$r" "echo $(_shq "$_SESSION_OPEN"); $(_remote_dir_guard "$r")$(_shq "$REMOTE_DIR/run_iperf_${rsafe}_${RUN_ID}.sh") $start_time '' receive" >> "$rlog" 2>&1 &
        pids+=("$!"); who+=("$r")
        _OPENING+=("$!" "$rlog" "$off")
    done
    for src in "${sources[@]}"; do
        local safe; safe=$(_sanitize_host "$src")
        local hostlog="$LOGS_DIR/run_${safe}.log"
        local script="$REMOTE_DIR/run_iperf_${safe}_${RUN_ID}.sh"
        local arg=""
        [ -n "$target" ] && arg=" $(_shq "$target")"
        # A host takes part in several rounds of a sequential mode (one
        # per target in sequential-pair, one per sender it receives from):
        # each round adds its session to the host's run log under a line
        # naming the round, so every round's output is kept (IO-054);
        # cmd_run_tests starts the run logs empty.
        if [ "$named" = 1 ]; then
            local to="$target"
            [ -n "$to" ] || to="${receivers[*]+"${receivers[*]}"}"
            printf '=== %s %s -> %s ===\n' "$(ts)" "$src" "${to:-(no targets)}" >> "$hostlog"
        else
            : > "$hostlog"
        fi
        _opening_wait "$IPERF_SSH_JOBS"
        off=$(wc -c < "$hostlog")
        # REMOTE_DIR is checked again right before its script runs as the
        # SSH user (IO-003): a directory someone else can write to may
        # hold a script swapped in since distribute-scripts.
        ssh_run "$src" "echo $(_shq "$_SESSION_OPEN"); $(_remote_dir_guard "$src")$(_shq "$script") $start_time$arg" >> "$hostlog" 2>&1 &
        pids+=("$!"); who+=("$src")
        _OPENING+=("$!" "$hostlog" "$off")
    done
    # The scripts wait for start_time; a session that opened after it
    # started its host's tests late, out of step with the others.
    if [ "$start_time" -gt 0 ] && [ "${START_DELAY:-0}" -gt 0 ]; then
        _opening_wait 1
        local late=$(( $(date +%s) - start_time ))
        [ "$late" -gt 0 ] && warn "opening the round's ${#pids[@]} ssh session(s), --ssh-jobs $IPERF_SSH_JOBS at a time, ran ${late} s past the scheduled start, so the hosts did not start their tests together: raise --start-delay (now $START_DELAY s)"
    fi
    local p
    local i=0
    for p in "${pids[@]}"; do
        wait "$p" || _ROUND_FAILED+=("${who[$i]}")
        i=$((i + 1))
    done
}

#------------------------------------------------------------------------------
_worker_collect_results() {
    local host="$1"
    local host_safe; host_safe=$(_sanitize_host "$host")
    # Tarball name uses sanitized hostname + run-id so two hosts on a
    # shared FS can write to $REMOTE_DIR concurrently without colliding.
    local tarball_remote="$REMOTE_DIR/_results_${host_safe}_${RUN_ID}.tar.gz"
    local tarball_local="$RESULTS_DIR/_results_${host_safe}_${RUN_ID}.tar.gz"

    # Files to grab are scoped to this RUN_ID so we never accidentally
    # pull files from a concurrent or older run that shares $REMOTE_DIR.
    # Every value is quoted (see _shq). A tarball left over from an earlier
    # collect is written over, or removed when none is built, so only one
    # built now can be fetched. After the cd the tarball is named relative
    # to REMOTE_DIR: with a relative --remote-dir its full path would point
    # one level too deep.
    # The daemon log is per host and port, not per run: start-servers
    # appends to it, so it comes back whole (IO-062).
    local hs rid tr_q dlog dl_q
    dlog="$(_daemon_base "$host").log"
    _sqin_to hs "$host_safe"; _sqin_to rid "$RUN_ID"; _sqin_to dl_q "$dlog"
    _sqin_to tr_q "_results_${host_safe}_${RUN_ID}.tar.gz"
    # Status 3, and no other, means there was nothing to pack: everything
    # else is a failure, so that all and run keep the host's files (IO-079).
    # tar's status 1 is a file that changed as it was read (a daemon still
    # writing its log); 2 and up is an archive that is not whole.
    local rc=0 rerr
    rerr=$(ssh_run "$host" "
        $(_remote_dir_guard "$host")
        [ -e \"\$_iod\" ] || exit 3
        cd $(_shq "$REMOTE_DIR") || exit 4
        listfile='_iperf_files_${hs}_${rid}.list'
        $(_run_log_pred)
        : > \"\$listfile\" || exit 4
        _ion=0
        {
            for _iof in iperf_test_*.log; do
                [ -f \"\$_iof\" ] && _iorunlog \"\$_iof\" && _ion=\$((_ion + 1)) && printf '%s\\n' \"\$_iof\"
            done
            for _iof in '$dl_q' 'iperf_run_${hs}_${rid}.status' 'cpu_${hs}_${rid}.log'; do
                [ -f \"\$_iof\" ] && _ion=\$((_ion + 1)) && printf '%s\\n' \"\$_iof\"
            done
        } > \"\$listfile\"
        if [ \"\$_ion\" -eq 0 ]; then rm -f \"\$listfile\" '$tr_q'; exit 3; fi
        if [ \"\$(wc -l < \"\$listfile\")\" -ne \"\$_ion\" ]; then
            rm -f \"\$listfile\" '$tr_q'; echo 'could not write the list of files to pack (disk full?)' >&2; exit 4
        fi
        tar -czf '$tr_q' -T \"\$listfile\"; _iorc=\$?
        rm -f \"\$listfile\"
        if [ \"\$_iorc\" -gt 1 ] || [ ! -f '$tr_q' ]; then
            rm -f '$tr_q'; echo \"tar failed (exit \$_iorc)\" >&2; exit 4
        fi
        exit 0
    " 2>&1 >/dev/null) || rc=$?
    if [ "$rc" -ne 0 ]; then
        # ssh exits 255 when it could not reach the host at all: that host
        # failed, and collect-results says so in its exit status (IO-008).
        if [ "$rc" -eq 255 ]; then
            warn "  $host: could not connect (ssh exit 255); nothing collected"
            return 1
        fi
        if [ "$rc" -eq 3 ]; then
            warn "  $host: nothing to collect (none of this run's files in REMOTE_DIR)"
            return 0  # empty is normal for the lex-last host; not a failure
        fi
        [ -z "$rerr" ] || printf '%s\n' "$rerr" >&2
        warn "  $host: could not pack its results (exit $rc); nothing collected"
        return 1
    fi

    if ! scp_from "$host" "$tarball_remote" "$tarball_local"; then
        warn "  $host: scp of tarball failed"
        return 1
    fi

    # Don't fail on tar's exit code 1 -- it returns that on harmless
    # warnings (e.g. clock skew between hosts producing future-dated
    # timestamps) but the files are still extracted. 2 and up means they
    # were not all (this disk is full, a cut-off tarball), and then nothing
    # is deleted, here or on the host (IO-079). Surface any tar output
    # verbatim.
    #
    # The tarball comes from the host, so it is unpacked into a scratch
    # directory first, and only what a run writes is moved into the
    # results: regular files named like a test log, daemon log, status or
    # cpu file. A symlink (parse-csv would read whatever it points at), a
    # directory, or a file such as iperf_pivot.txt stays behind.
    local tarout tarrc=0 xdir
    xdir=$(mktemp -d "$RESULTS_DIR/.extract-XXXXXX") || { warn "  $host: mktemp failed"; return 1; }
    tarout=$(tar -xzf "$tarball_local" -C "$xdir" 2>&1)
    tarrc=$?
    [ "${IPERF_DRY_RUN:-0}" = "1" ] && tarrc=0    # nothing was fetched
    # A host's daemon log, status and cpu files carry its own name; test
    # logs may be any host's (on a shared REMOTE_DIR every host lists them
    # all), but only this run's: _iorunlog (IO-009). What is kept is counted
    # for the -v line.
    local xf xbase keep skipped=0 n_client=0 got_daemon="" got_cpu="" got_status=""
    eval "$(_run_log_pred)"
    for xf in "$xdir"/* "$xdir"/.[!.]* "$xdir"/..?*; do
        [ -e "$xf" ] || [ -L "$xf" ] || continue
        xbase=${xf##*/}
        keep=0
        case "$xbase" in
            "$dlog"|"iperf_run_${host_safe}_${RUN_ID}.status"|"cpu_${host_safe}_${RUN_ID}.log")
                keep=1 ;;
            iperf_test_*)
                _iorunlog "$xbase" && keep=1 ;;
        esac
        if [ "$keep" = 1 ] && [ -f "$xf" ] && [ ! -L "$xf" ]; then
            mv -f -- "$xf" "$RESULTS_DIR/$xbase" || { tarrc=2; continue; }
            case "$xbase" in
                iperf_test_*) n_client=$((n_client + 1)) ;;
                "$dlog") got_daemon=", daemon log" ;;
                cpu_*) got_cpu=", CPU log" ;;
                *) got_status=", status" ;;
            esac
            continue
        fi
        skipped=$((skipped + 1))
    done
    rm -rf -- "$xdir"
    if [ "$tarrc" -gt 1 ]; then
        [ -z "$tarout" ] || printf '%s\n' "$tarout" >&2
        warn "  $host: could not unpack all of its results into $(_cmt "$RESULTS_DIR"); the tarball is kept as $(_cmt "$tarball_local"), and on the host"
        return 1
    fi
    [ "$skipped" -eq 0 ] \
        || warn "  $host: ignored $skipped unexpected tarball member(s); only regular log, status and cpu files are kept"
    # Say what actually came back (IO-062).
    local got="$n_client client logs$got_daemon$got_cpu$got_status"
    if [ -n "$tarout" ]; then
        # tar warnings (e.g. clock skew) are noise but worth keeping at -v.
        vlog "  $host: $got (tar: $tarout)"
    else
        vlog "  $host: $got"
    fi
    rm -f "$tarball_local"
    ssh_run "$host" "rm -f $(_shq "$tarball_remote")" 2>/dev/null || true
}

cmd_collect_results() {
    _resolve_existing_run
    _validate_server_list
    log "Collecting results from all hosts -> $RESULTS_DIR (tar-batched, parallel x$IPERF_SSH_JOBS)"
    parallel_hosts _worker_collect_results
    _COLLECT_FAILED=(${PARALLEL_FAILED[@]+"${PARALLEL_FAILED[@]}"})

    local total
    total=$(ls "$RESULTS_DIR"/iperf_test_*.log 2>/dev/null | wc -l)
    if [ ${#PARALLEL_FAILED[@]} -eq 0 ]; then
        log "Collected $total client logs total"
    fi
    _fleet_failed "collect-results: ${#PARALLEL_FAILED[@]} host(s) had transfer failures"
}

#------------------------------------------------------------------------------
_worker_stop_server() {
    local host="$1"
    ssh_run "$host" ": iperf-orchestrator stop-server
$(_remote_dir_guard "$host")
$(_daemon_vars "$host")
$_DAEMON_FUNCS
$_DAEMON_STOP"
}

cmd_stop_servers() {
    _validate_server_list
    log "Stopping iperf2 servers on port $IPERF_PORT..."
    parallel_hosts _worker_stop_server
    _fleet_failed "stop-servers: ${#PARALLEL_FAILED[@]} failure(s)"
}

#------------------------------------------------------------------------------
# In all and run, a host whose results could not be collected keeps its
# REMOTE_DIR (IO-079). So does a host that shares that directory: on a shared
# filesystem, emptying it from one host empties it for all, and another
# host's status or CPU file of this run in it is the sign.
_worker_cleanup() {
    local host="$1" h
    if [ "${_IPERF_ORCH_INTERNAL:-0}" = "1" ] && [ "${#_COLLECT_FAILED[@]}" -gt 0 ]; then
        for h in "${_COLLECT_FAILED[@]}"; do
            [ "$h" = "$host" ] || continue
            warn "  $host: REMOTE_DIR $(_cmt "$REMOTE_DIR") kept: its results were not collected"
            return 1
        done
        local hs rid hq kept
        _sqin_to hs "$(_sanitize_host "$host")"; _sqin_to rid "$RUN_ID"; _dqin_to hq "$host"
        kept="_iod=$(_shq "$REMOTE_DIR"); for _iof in \"\$_iod\"/iperf_run_*'_${rid}.status' \"\$_iod\"/cpu_*'_${rid}.log'; do "
        kept+="[ -f \"\$_iof\" ] || continue; case \"\${_iof##*/}\" in 'iperf_run_${hs}_${rid}.status'|'cpu_${hs}_${rid}.log') continue ;; esac; "
        kept+="echo \"WARN:   $hq: REMOTE_DIR \$_iod kept: other hosts share it, and the results of one were not collected\" >&2; exit 1; done; "
        ssh_run "$host" "$kept$(_remote_dir_remove "$host")"
        return
    fi
    ssh_run "$host" "$(_remote_dir_remove "$host")"
}

cmd_cleanup() {
    local seen_yes=0 a
    for a in "$@"; do
        case "$a" in
            --yes) seen_yes=1 ;;
            *) die "cleanup: unknown argument: $a (expected --yes)" ;;
        esac
    done
    _require_removable_remote_dir cleanup
    if [ "${_IPERF_ORCH_INTERNAL:-0}" != "1" ] && [ "$seen_yes" -ne 1 ]; then
        die "cleanup will delete REMOTE_DIR $(_cmt "$REMOTE_DIR") on every host (only if it holds nothing but the files this tool writes)$(_plan_origin). Pass --yes to confirm."
    fi
    _validate_server_list
    log "Removing $REMOTE_DIR on every host (only the files this tool writes, then the directory)$(_plan_origin)..."
    parallel_hosts _worker_cleanup
    _fleet_failed "cleanup: ${#PARALLEL_FAILED[@]} failure(s)"
}

#------------------------------------------------------------------------------
# _host_list_label: the host list parse-csv and parse-cpu keep rows for, as
# their messages name it (IO-048): "the plan (./iperf_plan.conf)" when the
# plan carries it, else "the server list (<file>)".
_host_list_label() {
    if [ -n "${_PLAN_GAVE_IPERF_SERVERS+x}" ] && [ "$SERVER_LIST_FILE" = "$_PLAN_GAVE_IPERF_SERVERS" ]; then
        printf 'the plan (%s)' "$(_plan_name)"
    else
        printf 'the server list (%s)' "$(_cmt "$SERVER_LIST_FILE")"
    fi
}

cmd_parse_csv() {
    _resolve_existing_run
    local csv="$RESULTS_DIR/iperf_results.csv"
    log "Parsing iperf2 CSV logs -> $csv"
    command -v "$PYTHON_BIN" >/dev/null || die "$PYTHON_BIN not found; install Python 3"

    # If a server list is reachable, build a filter: only keep rows
    # whose pair_a/pair_b are both in the active list. Lets users
    # comment hosts out of servers.txt to drop them from the analysis
    # without re-running the test. The label names the list in the
    # message about what it left out (IO-048).
    local active_list="" list_label=""
    if [ -n "$SERVER_LIST_FILE" ] && [ -f "$SERVER_LIST_FILE" ]; then
        active_list=$(read_servers | tr '\n' ',')
        list_label=$(_host_list_label)
    fi

    "$PYTHON_BIN" - "$RESULTS_DIR" "$csv" "$active_list" "$list_label" <<'PYEOF'
import sys; sys.path[:] = [p for p in sys.path if p not in ("", ".")]  # PY_NO_CWD (IO-010)
import os, sys, csv, glob

results_dir, out_csv = sys.argv[1], sys.argv[2]
active = set(h for h in (sys.argv[3] if len(sys.argv) > 3 else "").split(",") if h)
list_label = (sys.argv[4] if len(sys.argv) > 4 else "") or "the server list"

# Each iperf2 --full-duplex log has the structure:
#
#   # pair_a=A pair_b=B duration=10 port=5001 parallel=1 test_start=...
#   <iperf2 CSV summary lines>
#
# iperf2's CSV format (-y C -e), one summary row per direction per stream:
#   timestamp,src_addr,src_port,dst_addr,dst_port,transfer_id,
#     interval,bytes,bits_per_second[,extra fields with -e]
#
# In --full-duplex mode iperf2 emits two summary lines for the aggregate
# (one per direction). Each line's source_address tells us which host's
# traffic that line measured. We map back to (pair_a, pair_b) by matching
# the source_address to one of the two ends.

def parse_header(line):
    """Parse '# key=value key=value ...' into a dict."""
    out = {}
    if not line.startswith("#"):
        return out
    for tok in line.lstrip("#").strip().split():
        if "=" in tok:
            k, v = tok.split("=", 1)
            out[k] = v
    return out

def addr_matches(line_addr, host):
    """iperf2 may report an IP even if we identified the host by hostname.
    Be lenient: exact match or substring either way."""
    if not line_addr or not host:
        return False
    return line_addr == host or line_addr in host or host in line_addr

def find_summary_rows(csv_lines, duration):
    """Return CSV rows that look like aggregate summaries (full-duration
    intervals). With -P > 1 iperf2 also emits per-stream lines plus a SUM
    line; we want the aggregates."""
    summaries = []
    for cols in csv_lines:
        if len(cols) < 9:
            continue
        interval = cols[6]
        # interval looks like "0.0000-10.0000" or "0.0-10.0"
        if "-" not in interval:
            continue
        try:
            start_s, end_s = interval.split("-", 1)
            span = float(end_s) - float(start_s)
        except ValueError:
            continue
        if abs(span - float(duration)) <= 0.5:
            summaries.append(cols)
    return summaries

def make_blank_row(pair_a, pair_b, src, dst, base, status, error="", header=None):
    h = header or {}
    return {
        "timestamp": "", "source": src, "target": dst, "status": status,
        "protocol": "TCP", "duration_s": h.get("duration", ""),
        "parallel_streams": h.get("parallel", ""),
        "bind_iface": h.get("bind_iface", ""),
        "bind_ip": h.get("bind_ip", ""),
        "bandwidth": h.get("bandwidth", ""),
        "bytes_transferred": "", "bps": "", "mbps": "",
        "src_port": "", "dst_port": "",
        "pair_a": pair_a, "pair_b": pair_b,
        "filename": base, "error": error,
        "test_start": h.get("test_start", ""),
    }

rows = []
logs = sorted(glob.glob(os.path.join(results_dir, "iperf_test_*.log")))
for path in logs:
    base = os.path.basename(path)

    try:
        with open(path) as f:
            raw = f.read()
    except Exception as e:
        rows.append(make_blank_row("", "", "", "", base, "READ_ERROR", f"{type(e).__name__}: {e}"))
        continue

    lines = raw.splitlines()
    header = {}
    csv_lines = []
    killed, exit_status, cap = "", "", ""
    for line in lines:
        if line.startswith("#"):
            header.update(parse_header(line))
            # The -b rate this test asked iperf2 for, from the command the
            # run script recorded ('# cmd: iperf -c ... -b 2g ...'), so the
            # row says what it was asked for: export-overlay measures
            # iperf_achieved against it.
            words = line.split()
            if words[:2] == ["#", "cmd:"] and "-b" in words[:-1]:
                header.setdefault("bandwidth", words[words.index("-b") + 1])
            # A test the per-test cap killed (IO-065): the run script says
            # "# killed by test timeout after Ns"; 2.13.2 and earlier wrote
            # only "# exit_status: 124" under "# cmd: timeout Ns iperf ...".
            note = line.lstrip("#").strip()
            if note.startswith("killed by test timeout"):
                killed = note[:200]
            elif note.startswith("exit_status:"):
                exit_status = note[len("exit_status:"):].strip()
            elif note.startswith("cmd: timeout "):
                cap = (note.split() + ["", "", ""])[2]
            continue
        if not line.strip():
            continue
        # iperf2 may emit error/info text that ends up in the log. Identify
        # real CSV rows by structure: enough fields and an interval like
        # "X.X-Y.Y" at index 6. Don't filter on cols[0].isdigit() -- iperf2
        # 2.1.9+ prefixes timestamps with a timezone offset like "+0000:".
        cols = line.split(",")
        if len(cols) >= 9 and "-" in cols[6]:
            try:
                start_s, end_s = cols[6].split("-", 1)
                float(start_s); float(end_s)
                csv_lines.append(cols)
            except ValueError:
                pass

    pair_a = header.get("pair_a", "")
    pair_b = header.get("pair_b", "")
    duration = header.get("duration", "10")
    try:
        listening_port = int(header.get("port", "5001"))
    except ValueError:
        listening_port = 5001
    # full_duplex=0 (the new default written by cmd_create_scripts) means
    # this log is one direction only: pair_a (the iperf -c invoker) sent
    # bytes to pair_b. The reverse direction is captured in a separate
    # log produced by pair_b's matching iperf -c against pair_a. If the
    # header is missing or full_duplex=1, fall back to the legacy
    # --full-duplex two-row parse for backwards compatibility with old
    # log files. A header that carries conn_ip= is one-way whatever it
    # says about full_duplex: conn_ip arrived after --full-duplex was
    # dropped, and rolling probes wrote it without full_duplex=0 until
    # 2.6.0 -- which made every probe sprout a phantom DIRECTION_MISSING
    # row for the reverse direction.
    full_duplex = (header.get("full_duplex", "1") != "0"
                   and "conn_ip" not in header)

    if not pair_a or not pair_b:
        rows.append(make_blank_row(pair_a, pair_b, "", "", base, "NO_HEADER",
                                   "Log file is missing the # pair_a=... header"))
        continue

    # Look for any iperf error text in the body (no socket, refused, etc.)
    err_text = ""
    for line in lines:
        s = line.lower()
        if "error" in s or "failed" in s or "refused" in s:
            err_text = line.strip()[:200]
            break

    if not killed and exit_status == "124" and cap:
        killed = "killed by test timeout after " + cap

    summaries = find_summary_rows(csv_lines, duration)
    if not summaries:
        # The header still says what the test was asked to do and when it
        # started, so a failure can be placed in time (IO-049). A test the
        # cap killed says so first: that is why it has no summary.
        rows.append(make_blank_row(pair_a, pair_b, pair_a, pair_b, base,
                                   "NO_SUMMARY",
                                   killed or err_text or "No full-duration summary line found",
                                   header))
        if full_duplex:
            rows.append(make_blank_row(pair_a, pair_b, pair_b, pair_a, base,
                                       "NO_SUMMARY",
                                       killed or err_text or "No full-duration summary line found",
                                       header))
        continue

    # Direction detection. In --full-duplex CSV iperf2 emits, per
    # direction:
    #   -P 1:    one summary row.
    #   -P N>1:  N per-stream rows + one SUM row (transfer_id='-1',
    #            and src_port='SUM' in newer iperf2 builds).
    # The row whose source port equals the listening port is the
    # server-as-sender direction (pair_b -> pair_a); the other is
    # client-as-sender (pair_a -> pair_b).
    #
    # Algorithm:
    #   1. Group summaries by source address. Each group corresponds
    #      to one direction.
    #   2. From each group pick ONE aggregate row: the SUM row if
    #      present (-P > 1), otherwise the single per-stream row
    #      (-P 1), otherwise the row with the highest bps.
    #   3. Classify aggregates by source port == listening_port.
    #   4. For aggregates with a non-numeric src_port (SUM marker),
    #      fall back to EXACT pair_a/pair_b address match. Substring
    #      matching is intentionally NOT used here -- it gives false
    #      positives for IP prefixes (e.g. "10.0.0.1" is a substring
    #      of "10.0.0.10").
    def _is_sum_row(cols):
        # Newer iperf2: src_port is the literal "SUM" / "-1".
        # Either way, transfer_id == "-1" marks the aggregate.
        return cols[5] == "-1" or cols[2] in ("SUM", "-1")

    def _pick_aggregate(group):
        for r in group:
            if _is_sum_row(r):
                return r
        if len(group) == 1:
            return group[0]
        # Multiple per-stream rows without an explicit SUM marker:
        # the aggregate has bps >= any single stream's, so pick max.
        def _bps(r):
            try:
                return float(r[8])
            except (ValueError, IndexError):
                return 0.0
        return max(group, key=_bps)

    groups = {}
    for cols in summaries:
        groups.setdefault(cols[1], []).append(cols)
    aggregates = {addr: _pick_aggregate(rows) for addr, rows in groups.items()}

    listening_aggs = []   # source port == listening_port -> server-as-sender
    ephemeral_aggs = []   # source port != listening_port (but numeric)
    unknown_aggs   = []   # source port not numeric (SUM marker)
    for addr, agg in aggregates.items():
        sp = agg[2]
        if sp.isdigit():
            if int(sp) == listening_port:
                listening_aggs.append((addr, agg))
            else:
                ephemeral_aggs.append((addr, agg))
        else:
            unknown_aggs.append((addr, agg))

    a_to_b = None  # pair_a (client) -> pair_b (server)
    b_to_a = None  # pair_b (server) -> pair_a (client)

    # Best path: exactly 1 listening + 1 ephemeral, the standard layout.
    if len(listening_aggs) == 1:
        b_to_a = listening_aggs[0][1]
    if len(ephemeral_aggs) == 1:
        a_to_b = ephemeral_aggs[0][1]

    # Both directions ephemeral (some non-standard iperf2 builds):
    # disambiguate via exact pair_a/pair_b address match, then by
    # listed order. Substring matching is intentionally avoided here
    # because IP prefixes give false positives (e.g. "10.0.0.1" is a
    # substring of "10.0.0.10").
    if a_to_b is None and b_to_a is None and len(ephemeral_aggs) == 2:
        for addr, agg in ephemeral_aggs:
            if addr == pair_a and a_to_b is None:
                a_to_b = agg
            elif addr == pair_b and b_to_a is None:
                b_to_a = agg
        if a_to_b is None and b_to_a is None:
            a_to_b = ephemeral_aggs[0][1]
            b_to_a = ephemeral_aggs[1][1]

    # SUM-marker rows (port unknown): classify by exact address.
    for addr, agg in unknown_aggs:
        if addr == pair_a and a_to_b is None:
            a_to_b = agg
        elif addr == pair_b and b_to_a is None:
            b_to_a = agg

    # Single-direction log (full_duplex=0): there is exactly one
    # aggregate, representing pair_a -> pair_b. If the address-matching
    # fallbacks didn't pick it up (hostname vs IP mismatch with a SUM
    # marker), assign the lone aggregate to a_to_b directly.
    if not full_duplex and a_to_b is None and len(aggregates) == 1:
        a_to_b = next(iter(aggregates.values()))

    # Final fallback: still both unset but we have ≥2 aggregates.
    # Assign positionally so the row count stays correct (caller still
    # sees both directions, even if labels could be swapped).
    if a_to_b is None and b_to_a is None and len(aggregates) >= 2:
        addrs = list(aggregates.keys())
        a_to_b = aggregates[addrs[0]]
        b_to_a = aggregates[addrs[1]]

    def emit(direction_cols, src, dst):
        if direction_cols is None:
            rows.append(make_blank_row(pair_a, pair_b, src, dst, base,
                                       "DIRECTION_MISSING",
                                       err_text or "iperf2 did not report this direction",
                                       header))
            return
        ts        = direction_cols[0]
        src_addr  = direction_cols[1]
        src_port  = direction_cols[2]
        dst_addr  = direction_cols[3]
        dst_port  = direction_cols[4]
        nbytes    = direction_cols[7]
        bps       = direction_cols[8]
        try:
            bps_f = float(bps)
            mbps = round(bps_f / 1e6, 3)
        except ValueError:
            bps_f, mbps = "", ""
        rows.append({
            "timestamp": ts, "source": src, "target": dst, "status": "OK",
            "protocol": "TCP",
            "test_start": header.get("test_start", ""),
            "duration_s": header.get("duration", ""),
            "parallel_streams": header.get("parallel", ""),
            "bind_iface": header.get("bind_iface", ""),
            "bind_ip": header.get("bind_ip", ""),
            "bandwidth": header.get("bandwidth", ""),
            "bytes_transferred": nbytes, "bps": bps_f, "mbps": mbps,
            "src_port": src_port, "dst_port": dst_port,
            "pair_a": pair_a, "pair_b": pair_b,
            "filename": base, "error": "",
        })

    emit(a_to_b, pair_a, pair_b)
    if full_duplex:
        emit(b_to_a, pair_b, pair_a)

# Filter against the current server list, if one was supplied. Drops
# rows whose pair_a or pair_b is not in the active set, so commented
# hosts in servers.txt disappear from the analysis automatically.
# NO_HEADER and READ_ERROR rows name no host, so the list cannot rule
# them out: they stay, and count as failures (IO-048).
left_out = 0
if active:
    def _listed(r):
        return (r["status"] in ("NO_HEADER", "READ_ERROR")
                or (r["pair_a"] in active and r["pair_b"] in active))
    dropped = [r for r in rows if not _listed(r)]
    rows = [r for r in rows if _listed(r)]
    left_out = len(dropped)
    if left_out:
        hosts = sorted(set(h for r in dropped for h in (r["pair_a"], r["pair_b"])
                           if h not in active))
        shown = ", ".join(hosts[:10])
        if len(hosts) > 10:
            shown += f" and {len(hosts) - 10} more"
        print(f"Left out {left_out} row(s) for host(s) not in {list_label}: {shown}",
              file=sys.stderr)

if not rows:
    if logs:
        print(f"{list_label[:1].upper()}{list_label[1:]} left no rows: every row "
              f"from the {len(logs)} log file(s) names a host not in it; nothing written",
              file=sys.stderr)
    else:
        print("No log files found", file=sys.stderr)
    sys.exit(1)

# test_start is appended last so no existing column position shifts. It
# is the epoch the generated run script stamped just before invoking
# iperf, which is what make-pivot/make-heatmap use to tell concurrent
# flows apart from repeated probes -- see the aggregation note there.
# bandwidth (the test's -b rate, blank without one) comes after it, for the
# same reason.
cols = ["timestamp","source","target","status","protocol","duration_s",
        "parallel_streams","bind_iface","bind_ip",
        "bytes_transferred","bps","mbps",
        "src_port","dst_port","pair_a","pair_b","filename","error",
        "test_start","bandwidth"]

# Lines end in LF alone, like every other file the tool writes; csv's
# default is CRLF (IO-059). Readers take either.
with open(out_csv, "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=cols, lineterminator="\n")
    w.writeheader()
    w.writerows(rows)

ok = sum(1 for r in rows if r["status"] == "OK")
also = f", {left_out} left out" if left_out else ""
print(f"Wrote {len(rows)} rows ({ok} OK{also}) from {len(logs)} log files to {out_csv}")
PYEOF
    local rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
}

#------------------------------------------------------------------------------
# cmd_parse_cpu: parse cpu_<host>.log files into cpu_summary.csv
#
# Output columns per host:
#   host, n_cpus, peak_total_pct, mean_total_pct,
#   peak_softirq_pct, peak_softirq_cpu,
#   peak_sys_pct, peak_user_pct, peak_idle_floor_pct,
#   source ("mpstat" or "proc_stat" fallback)
#
# Reading these:
#   - peak_total_pct = max box-wide CPU usage during the test
#       (100 - %idle averaged across all cores at that sample)
#   - peak_softirq_pct = max softirq% on any single core during the test
#       (high values here usually mean RSS isn't spreading the NIC IRQs)
#   - peak_idle_floor_pct = lowest %idle on any single core
#       (a single-core saturation flag even when box-wide CPU looks fine)
#------------------------------------------------------------------------------
cmd_parse_cpu() {
    _resolve_existing_run
    local cpu_csv="$RESULTS_DIR/cpu_summary.csv"
    log "Parsing CPU sample logs -> $cpu_csv"
    command -v "$PYTHON_BIN" >/dev/null || die "$PYTHON_BIN not found"

    local n_cpu_logs
    n_cpu_logs=$(ls "$RESULTS_DIR"/cpu_*.log 2>/dev/null | wc -l)
    if [ "$n_cpu_logs" -eq 0 ]; then
        warn "No cpu_*.log files in $RESULTS_DIR (was the test run with this version of the script?)"
        return 0
    fi

    local active_list="" list_label=""
    if [ -n "$SERVER_LIST_FILE" ] && [ -f "$SERVER_LIST_FILE" ]; then
        active_list=$(read_servers | tr '\n' ',')
        list_label=$(_host_list_label)
    fi

    "$PYTHON_BIN" - "$RESULTS_DIR" "$cpu_csv" "$active_list" "$list_label" "$RUN_ID" <<'PYEOF'
import sys; sys.path[:] = [p for p in sys.path if p not in ("", ".")]  # PY_NO_CWD (IO-010)
import os, sys, csv, glob, re

results_dir, out_csv = sys.argv[1], sys.argv[2]
active = set(h for h in (sys.argv[3] if len(sys.argv) > 3 else "").split(",") if h)
list_label = (sys.argv[4] if len(sys.argv) > 4 else "") or "the server list"
run_id = sys.argv[5] if len(sys.argv) > 5 else ""

def parse_mpstat(path):
    """Parse `mpstat -P ALL 1 N` output. Returns dict of summary stats or
    None if the file doesn't look like mpstat output."""
    with open(path) as f:
        lines = f.readlines()

    # Detect the column layout from the first header line we find.
    header = None
    for line in lines:
        # Header has "CPU" and "%idle"
        if re.search(r'\bCPU\b', line) and '%idle' in line:
            header = line.split()
            break
    if not header:
        return None

    # Map column name -> index in the data rows. The first column is the
    # timestamp, the second is "CPU", then the metric columns. Header
    # tokens after "CPU" line up with the metric columns of the data row
    # *starting from the third token* (timestamp + CPU + metrics).
    #
    # Example header tokens: ['Time', 'CPU', '%usr', '%nice', '%sys',
    #                         '%iowait', '%irq', '%soft', '%steal',
    #                         '%guest', '%gnice', '%idle']
    metric_names = header[2:]
    def col_index(name):
        try:
            return 2 + metric_names.index(name)
        except ValueError:
            return None

    idx_idle = col_index('%idle')
    idx_soft = col_index('%soft')
    idx_sys  = col_index('%sys')
    idx_usr  = col_index('%usr')
    if idx_idle is None:
        return None

    # Walk the file sample by sample. A sample = one block of lines that
    # starts with a header line and is followed by "all" + per-core rows
    # for the same timestamp.
    samples = []   # list of (timestamp, {cpu_id: {col: float}})
    current_ts = None
    current_rows = {}
    seen_cpus = set()

    def flush_sample():
        if current_ts is not None and current_rows:
            samples.append((current_ts, dict(current_rows)))

    for line in lines:
        s = line.strip()
        if not s:
            continue
        # Skip the "Linux ..." banner and the "Average:" block. A log may
        # hold several mpstat runs one after the other (a sequential-pair
        # host samples once per round, IO-054), each with its own banner
        # and averages, so read on past them to the next run's samples.
        if s.startswith('Linux '):
            continue
        if s.startswith('Average:'):
            continue

        toks = line.split()
        if len(toks) < len(header):
            continue

        # Header row repeats per sample -- detect by seeing '%idle' in toks
        if '%idle' in toks:
            flush_sample()
            current_ts = toks[0]
            current_rows = {}
            continue

        cpu_label = toks[1]
        try:
            metrics = {name: float(toks[2 + i]) for i, name in enumerate(metric_names)}
        except (ValueError, IndexError):
            continue

        # We track the timestamp from the data row in case the header
        # format ever changes.
        if current_ts is None:
            current_ts = toks[0]
        current_rows[cpu_label] = metrics
        if cpu_label != 'all':
            seen_cpus.add(cpu_label)

    flush_sample()

    if not samples:
        return None

    n_cpus = len(seen_cpus) if seen_cpus else 1

    # Compute summaries
    total_pcts = []
    peak_softirq = 0.0
    peak_softirq_cpu = ""
    peak_sys = 0.0
    peak_user = 0.0
    lowest_idle_per_core = 100.0
    saw_percore = False  # only emit per-core metrics if we actually saw per-core rows

    for ts, rows in samples:
        all_row = rows.get('all')
        if all_row:
            total_pcts.append(100.0 - all_row.get('%idle', 100.0))
            peak_sys = max(peak_sys, all_row.get('%sys', 0.0))
            peak_user = max(peak_user, all_row.get('%usr', 0.0))

        # Per-core checks
        for cpu_label, metrics in rows.items():
            if cpu_label == 'all':
                continue
            saw_percore = True
            soft = metrics.get('%soft', 0.0)
            if soft > peak_softirq:
                peak_softirq = soft
                peak_softirq_cpu = cpu_label
            idle = metrics.get('%idle', 100.0)
            if idle < lowest_idle_per_core:
                lowest_idle_per_core = idle

    peak_total = max(total_pcts) if total_pcts else 0.0
    mean_total = sum(total_pcts) / len(total_pcts) if total_pcts else 0.0

    return {
        "n_cpus": n_cpus,
        "peak_total_pct":   round(peak_total, 2),
        "mean_total_pct":   round(mean_total, 2),
        # Leave per-core fields blank when no per-core rows were seen,
        # so they aren't misread as "softirq=0, idle floor=100" when in
        # reality the data wasn't measured.
        "peak_softirq_pct":     round(peak_softirq, 2)         if saw_percore else "",
        "peak_softirq_cpu":     peak_softirq_cpu               if saw_percore else "",
        "peak_sys_pct":         round(peak_sys, 2),
        "peak_user_pct":        round(peak_user, 2),
        "peak_idle_floor_pct":  round(lowest_idle_per_core, 2) if saw_percore else "",
        "source": "mpstat",
    }

def parse_proc_stat_fallback(path):
    """Parse the /proc/stat fallback. Each sample is a date line + the
    'cpu  ...' aggregate line. We compute deltas between samples. No
    per-core data, so per-core fields stay blank. A log may hold several
    sampling runs, each starting with its '# fallback=' line (one per
    sequential-pair round, IO-054); deltas are taken within a run only,
    never across the gap between two."""
    with open(path) as f:
        text = f.read()

    if "fallback=proc_stat" not in text:
        return None

    # /proc/stat fields after "cpu": user nice system idle iowait irq
    # softirq steal guest guest_nice
    runs = [[]]
    for line in text.splitlines():
        if line.startswith("# fallback=proc_stat") and runs[-1]:
            runs.append([])
            continue
        if not line.startswith("cpu "):
            continue
        parts = line.split()
        try:
            vals = [int(x) for x in parts[1:]]
        except ValueError:
            continue
        # Pad to 10 if older kernel
        while len(vals) < 10:
            vals.append(0)
        runs[-1].append(vals)

    pairs = []
    for samples in runs:
        pairs.extend(zip(samples, samples[1:]))
    if not pairs:
        return None

    total_pcts = []
    peak_sys = 0.0
    peak_user = 0.0
    for prev, cur in pairs:
        diff = [c - p for c, p in zip(cur, prev)]
        total = sum(diff)
        if total <= 0:
            continue
        idle = diff[3]
        sys_t = diff[2]
        user = diff[0]
        total_pcts.append(100.0 * (total - idle) / total)
        peak_sys = max(peak_sys, 100.0 * sys_t / total)
        peak_user = max(peak_user, 100.0 * user / total)

    if not total_pcts:
        return None

    return {
        "n_cpus": "",
        "peak_total_pct":   round(max(total_pcts), 2),
        "mean_total_pct":   round(sum(total_pcts) / len(total_pcts), 2),
        "peak_softirq_pct": "",
        "peak_softirq_cpu": "",
        "peak_sys_pct":     round(peak_sys, 2),
        "peak_user_pct":    round(peak_user, 2),
        "peak_idle_floor_pct": "",
        "source": "proc_stat",
    }

cols = ["host","source","n_cpus","peak_total_pct","mean_total_pct",
        "peak_softirq_pct","peak_softirq_cpu","peak_sys_pct","peak_user_pct",
        "peak_idle_floor_pct","filename"]

def host_from_header(path):
    """Read the first few lines looking for `# host=<original>`. The
    remote script writes this so the parser can recover the original
    hostname even when the on-disk filename has been sanitized
    (e.g. for bracketed IPv6 like [fe80::1] -> _fe80__1_)."""
    try:
        with open(path) as f:
            for _ in range(5):
                line = f.readline()
                if not line:
                    break
                if line.startswith("# host="):
                    return line[len("# host="):].strip()
    except OSError:
        pass
    return None

rows = []
for path in sorted(glob.glob(os.path.join(results_dir, "cpu_*.log"))):
    base = os.path.basename(path)
    # Prefer the embedded `# host=` header (round-trips IPv6 names
    # correctly); fall back to the filename for a log without one (emptied,
    # or cut before its first line). The name is cpu_<host>_<run-id>.log:
    # take the run id off too (IO-064). A sanitized name stays sanitized.
    host = host_from_header(path)
    if not host:
        host = base[len("cpu_"):-len(".log")]
        if run_id and host.endswith("_" + run_id) and len(host) > len(run_id) + 1:
            host = host[:-len(run_id) - 1]

    summary = parse_mpstat(path) or parse_proc_stat_fallback(path)
    if summary is None:
        rows.append({c: "" for c in cols})
        rows[-1].update({"host": host, "source": "PARSE_ERROR", "filename": base})
        continue
    summary["host"] = host
    summary["filename"] = base
    rows.append(summary)

# Filter against the current server list, if one was supplied. The
# message names the hosts and the list, as parse-csv's does (IO-048).
if active:
    dropped = sorted(r["host"] for r in rows if r["host"] not in active)
    rows = [r for r in rows if r["host"] in active]
    if dropped:
        shown = ", ".join(dropped[:10])
        if len(dropped) > 10:
            shown += f" and {len(dropped) - 10} more"
        print(f"Left out {len(dropped)} host(s) not in {list_label}: {shown}",
              file=sys.stderr)

# Lines end in LF alone, like every other file the tool writes; csv's
# default is CRLF (IO-059). Readers take either.
with open(out_csv, "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=cols, lineterminator="\n")
    w.writeheader()
    w.writerows(rows)

print(f"Wrote {len(rows)} host CPU summaries to {out_csv}")

# Also print a quick textual summary, sorted by peak total pct desc.
ranked = sorted(
    [r for r in rows if isinstance(r.get("peak_total_pct"), (int, float))],
    key=lambda r: r["peak_total_pct"], reverse=True
)
if ranked:
    print()
    print(f"{'host':<25} {'src':<10} {'cpus':>5} {'peak%':>7} {'mean%':>7} "
          f"{'peakSoft%':>9} {'peakSys%':>9} {'minIdle%':>9}")
    for r in ranked:
        print(f"{r['host']:<25} {r['source']:<10} {str(r['n_cpus']):>5} "
              f"{r['peak_total_pct']:>7} {r['mean_total_pct']:>7} "
              f"{str(r['peak_softirq_pct']):>9} {str(r['peak_sys_pct']):>9} "
              f"{str(r['peak_idle_floor_pct']):>9}")
PYEOF
    local rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
}

#------------------------------------------------------------------------------
cmd_make_pivot() {
    _resolve_existing_run
    local csv="$RESULTS_DIR/iperf_results.csv"
    local pivot="$RESULTS_DIR/iperf_pivot.txt"
    [ -f "$csv" ] || die "No CSV; run: $PROG parse-csv"
    log "Building pivot table -> $pivot"

    # Metadata captured for the header. Most fields reflect the run's
    # actual recorded values (mode, duration, port, parallel-streams)
    # so a `make-pivot` invocation that doesn't pass `--duration`/`-P`
    # still describes the test that was actually run. Hosts: is the
    # number of hosts in the grid (every host the CSV names), counted in
    # the Python below; make-pivot does not filter by the server list
    # (parse-csv does), so the list's length can differ from the grid's.
    local meta_run_at meta_mode
    meta_run_at="$(date '+%F %T %z')"
    meta_mode="(unknown)"
    [ -f "$RESULTS_DIR/.run_mode" ] && meta_mode=$(cat "$RESULTS_DIR/.run_mode")

    "$PYTHON_BIN" - "$csv" "$pivot" \
        "$meta_run_at" "$meta_mode" <<'PYEOF'
import sys; sys.path[:] = [p for p in sys.path if p not in ("", ".")]  # PY_NO_CWD (IO-010)
import csv, sys
from collections import Counter, defaultdict

in_csv, out_txt = sys.argv[1], sys.argv[2]
meta_run_at, meta_mode = sys.argv[3], sys.argv[4]

# duration / port / parallel come from the run's own data so they reflect
# what actually executed, not whatever this make-pivot invocation's env
# happens to have. We pick the modal value across rows for each.
def _modal(values):
    vs = [v for v in values if v not in (None, "", "0")]
    if not vs:
        return "?"
    return Counter(vs).most_common(1)[0][0]

_dur_vals, _port_vals, _par_vals = [], [], []
# bindings_per_src[src] = (iface, ip) — populated only when --bind was set.
# The bind metadata describes the host that *originated* the test (pair_a).
# We only credit it to that host's source-row to avoid placeholder rows
# (DIRECTION_MISSING from the other side's log) clobbering it.
bindings_per_src = {}
with open(in_csv) as _f:
    for _r in csv.DictReader(_f):
        _dur_vals.append(_r.get("duration_s", ""))
        _port_vals.append(_r.get("dst_port", ""))
        _par_vals.append(_r.get("parallel_streams", ""))
        _bi, _bp = _r.get("bind_iface", ""), _r.get("bind_ip", "")
        _src, _pa = _r.get("source", ""), _r.get("pair_a", "")
        if (_bi or _bp) and _src and _src == _pa:
            bindings_per_src[_src] = (_bi, _bp)
meta_duration = _modal(_dur_vals)
meta_port     = _modal(_port_vals)
meta_parallel = _modal(_par_vals)

mat = defaultdict(dict)    # mat[src][dst] = time-averaged directional Mbps
samples_per = defaultdict(dict)  # samples_per[src][dst] = sample count
attempts = defaultdict(lambda: defaultdict(int))  # attempts[src][dst] = total tries (incl. failures)
sources, targets = set(), set()

# iperf2 -y C timestamp parser. Format: "YYYYMMDDHHMMSS.fff" (e.g.
# "20260506191234.567"). Returns epoch seconds, or None on failure.
def _ts(s):
    # iperf2 -y C emits "YYYYMMDDHHMMSS" with an optional ".fff"
    # millisecond suffix. Keep the fractional part -- losing it can
    # underestimate `span` by up to a second per row and inflate the
    # directional-throughput cell on tightly-clustered samples.
    if not s or len(s) < 14:
        return None
    try:
        from datetime import datetime
        secs = datetime.strptime(s[:14], "%Y%m%d%H%M%S").timestamp()
        if len(s) > 15 and s[14] == ".":
            try:
                secs += float("0." + s[15:].strip())
            except ValueError:
                pass
        return secs
    except Exception:
        return None

# Cell value semantics: each row's own rate, iperf2's mbps over that
# test's own duration (nothing is divided by the run's wall time). Rows
# of a cell whose test windows overlap are added (--host-flows > 1: flows
# that ran at once); groups that ran at different times are averaged
# (rolling's repeated probes); see the aggregation note below. We also
# track every attempt (including rows with no measured throughput, i.e.
# failed iperf invocations) so blank cells can be annotated -- "-(5)"
# means 5 tries, all failed.
# ---- cell aggregation ------------------------------------------------
# Rows for one cell are either CONCURRENT (parallel / sequential modes
# fire every flow of a round at once, so their rates genuinely add) or
# REPEATED SAMPLES (rolling probes the same pair over and over across the
# run). Summing repeated samples is physically meaningless -- it reports
# more than the NIC can carry. Decide from the data, not the mode name:
# cluster rows whose test windows overlap, sum within a cluster, and
# average across clusters.
def _row_start(row):
    # Prefer test_start: an epoch the generated run script stamps itself,
    # so it survives whatever iperf2 does to its own CSV timestamp.
    raw = (row.get("test_start") or "").strip()
    if raw:
        try:
            return float(raw)
        except ValueError:
            pass
    return _ts(row.get("timestamp", ""))

def _cell_value(samples):
    timed = [x for x in samples if x[0] is not None and x[1] > 0]
    if not timed:
        # No usable start times: never sum. Summing un-timed rows is
        # what produced above-line-rate cells; the mean is the safe read.
        return sum(x[2] for x in samples) / float(len(samples))
    timed.sort(key=lambda x: x[0])
    clusters, cur, cur_end = [], [], None
    for start, dur, mbps in timed:
        if cur and cur_end is not None and start >= cur_end:
            clusters.append(cur)
            cur, cur_end = [], None
        cur.append(mbps)
        end = start + dur
        cur_end = end if cur_end is None else max(cur_end, end)
    if cur:
        clusters.append(cur)
    return sum(sum(c) for c in clusters) / float(len(clusters))

acc = defaultdict(lambda: defaultdict(list))   # (start_epoch|None, duration, mbps)
with open(in_csv) as f:
    for row in csv.DictReader(f):
        s, t = row["source"], row["target"]
        # A NO_HEADER or READ_ERROR row names no host (IO-048): it has no
        # cell to go in, and would add a blank-named row and column.
        if not s or not t:
            continue
        sources.add(s); targets.add(t)
        attempts[s][t] += 1
        v = row.get("mbps") or ""
        try:
            f_v = float(v) if v != "" else None
        except ValueError:
            f_v = None
        if f_v is not None:
            try:
                d = float(row.get("duration_s") or "0")
            except ValueError:
                d = 0.0
            acc[s][t].append((_row_start(row), d, f_v))

for s in acc:
    for t in acc[s]:
        vs = acc[s][t]
        if vs:
            samples_per[s][t] = len(vs)
            mat[s][t] = _cell_value(vs)
        else:
            mat[s][t] = None

# Use the union, sorted, so rows and columns line up regardless of which
# side a host appeared on.
all_hosts = sorted(sources | targets)
src_list = all_hosts
dst_list = all_hosts

# Column width: enough for the longest hostname or a number like "9999.99"
host_w = max([8] + [len(h) for h in all_hosts])
num_w  = max(host_w, 9)

def fmt_num(v):
    if v is None:
        return "-".rjust(num_w)
    return f"{v:>{num_w}.2f}"

# "full-mesh" only when every directed pair of the table's hosts has a
# row (a number or not); a pair grid, --single-server or a short rolling
# run leaves pairs out, and the title says how many were tested.
n_dirs = len(all_hosts) * (len(all_hosts) - 1)
n_tested = sum(1 for s in all_hosts for d in all_hosts
               if s != d and attempts.get(s, {}).get(d, 0) > 0)
if n_dirs and n_tested == n_dirs:
    title = "iperf2 full-mesh throughput (Mbps)"
else:
    title = (f"iperf2 throughput (Mbps), partial mesh: "
             f"{n_tested} of {n_dirs} directions")

with open(out_txt, "w") as f:
    f.write(f"{title}\n")
    f.write(f"Run at:   {meta_run_at}\n")
    f.write(f"Mode:     {meta_mode}    Duration: {meta_duration}s    "
            f"Port: {meta_port}    Parallel: {meta_parallel}    Hosts: {len(all_hosts)}\n")
    f.write(f"Rows = source (sender), Columns = target (receiver)\n")
    f.write(f"Each cell = each test's rate in Mb/s as iperf2 reported it (over the "
            f"test's own\n  duration). Tests on the same path that overlapped in "
            f"time are added;\n  tests at different times are averaged.\n")
    f.write(f"Diagonal '-' = no self-test;  'n/t' = not tested (no row in the CSV);  "
            f"'-(N)' = N attempts, none successful\n\n")

    # Header
    f.write(" " * host_w + " | ")
    f.write(" ".join(h.rjust(num_w) for h in dst_list))
    f.write("\n")
    # Separator
    f.write("-" * host_w + "-+-")
    f.write("-" * (len(dst_list) * (num_w + 1) - 1))
    f.write("\n")

    row_means = {}
    for s in src_list:
        f.write(s.ljust(host_w) + " | ")
        vals = []
        for d in dst_list:
            if s == d:
                f.write("-".rjust(num_w) + " ")
            else:
                v = mat.get(s, {}).get(d)
                if v is None:
                    a = attempts.get(s, {}).get(d, 0)
                    cell = f"-({a})" if a > 0 else "n/t"
                    f.write(cell.rjust(num_w) + " ")
                else:
                    f.write(fmt_num(v) + " ")
                    vals.append(v)
        if vals:
            row_means[s] = sum(vals) / len(vals)
        f.write("\n")

    # Per-host *incoming* total = sum of column cells = total bytes/s
    # that host receives from every other host. We deliberately do NOT
    # report (in + out) per-host: every byte appears once as someone's
    # out and once as someone else's in, so adding them inside one host
    # double-counts at the fleet level. Reporting only incoming lets
    # each byte be counted exactly once, and sum(incoming across hosts)
    # equals the fleet aggregate by construction.
    col_sums = {}
    for d in dst_list:
        vals = [mat.get(s, {}).get(d) for s in src_list if s != d]
        vals = [v for v in vals if v is not None]
        if vals:
            col_sums[d] = sum(vals)
    # Mbps -> GB/s (decimal): Mbps / 8000. So 8000 Mbps = 1 GB/s.
    def _gbs(mbps): return mbps / 8000.0
    # Those sums are bandwidth only when their cells were measured at the
    # same time: in parallel, and in an all-to-one (--single-server) run,
    # recorded as sequential-host but with one target column. In
    # sequential-host, sequential-pair and rolling the cells come from
    # different rounds (or are means of probes), so the incoming totals and
    # the fleet aggregate are left out, with a line saying why. An unknown
    # mode (no .run_mode) keeps them.
    _one_target = len({d for s in attempts for d in attempts[s] if d != s}) == 1
    sums_are_bandwidth = (meta_mode not in ("sequential-host", "sequential-pair", "rolling")
                          or _one_target)
    if col_sums and not sums_are_bandwidth:
        f.write(f"\nPer-host incoming totals and the fleet aggregate are left out: in "
                f"{meta_mode} mode\n  the cells were measured at different times, so "
                f"sums of them are not bandwidth.\n")
        col_sums = {}
    if col_sums:
        f.write("\nPer-host incoming bandwidth "
                "(total Mbps received, sorted high to low):\n")
        max_in = max(col_sums.values()) or 1.0
        for h, v in sorted(col_sums.items(), key=lambda kv: kv[1], reverse=True):
            bar = "#" * int(v / max_in * 40)
            f.write(f"  {h.ljust(host_w)} {v:10.2f} Mbps "
                    f"({_gbs(v):6.3f} GB/s)  {bar}\n")

    # Fleet-wide aggregate = sum of every successful (source -> target)
    # cell = sum of per-host incoming totals. This is the total
    # bytes/s moving across the mesh, each byte counted exactly once.
    all_flows = [mat.get(s, {}).get(d)
                 for s in src_list for d in dst_list if s != d]
    all_flows = [v for v in all_flows if v is not None]
    if all_flows and sums_are_bandwidth:
        sys_total = sum(all_flows)
        n_hosts = len(all_hosts)
        per_host = sys_total / n_hosts if n_hosts else 0.0
        f.write(f"\nFleet aggregate bandwidth (sum of all directional flows): "
                f"{sys_total:.2f} Mbps  ({_gbs(sys_total):.3f} GB/s)\n")
        f.write(f"  mean per-host throughput: {per_host:.2f} Mbps "
                f"({_gbs(per_host):.3f} GB/s)   "
                f"[{len(all_flows)} flow(s) measured across {n_hosts} host(s)]\n")

    # Source bindings: only present when --bind was used.
    if bindings_per_src:
        f.write("\nSource bindings (--bind resolved per host at iperf-launch):\n")
        for src in sorted(bindings_per_src):
            iface, ip = bindings_per_src[src]
            f.write(f"  {src.ljust(host_w)} iface={iface or '?'} ip={ip or '?'}\n")

    # If any cell has more than one row (--host-flows, rolling), count
    # them; how they were combined (added or averaged) is the header's rule.
    counts = [c for d in samples_per.values() for c in d.values()]
    if counts and max(counts) > 1:
        f.write(f"\nSamples per cell: min={min(counts)} max={max(counts)} "
                f"mean={sum(counts)/len(counts):.1f} (rows with a number behind each "
                f"cell, combined as the header says)\n")

print(f"Wrote {out_txt}")
PYEOF
    local rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
}

#------------------------------------------------------------------------------
cmd_make_heatmap() {
    _resolve_existing_run
    local csv="$RESULTS_DIR/iperf_results.csv"
    local cpu_csv="$RESULTS_DIR/cpu_summary.csv"
    local png="$RESULTS_DIR/iperf_heatmap.png"
    [ -f "$csv" ] || die "No CSV; run: $PROG parse-csv"
    log "Rendering heatmap + bar chart -> $png"

    # The duration in the title comes from the CSV, as in make-pivot's
    # header, not from the --duration in force now.
    local meta_run_at meta_mode
    meta_run_at="$(date '+%F %T %z')"
    meta_mode="(unknown)"
    [ -f "$RESULTS_DIR/.run_mode" ] && meta_mode=$(cat "$RESULTS_DIR/.run_mode")

    "$PYTHON_BIN" - "$csv" "$png" "$cpu_csv" \
        "$meta_run_at" "$meta_mode" <<'PYEOF'
import sys; sys.path[:] = [p for p in sys.path if p not in ("", ".")]  # PY_NO_CWD (IO-010)
import csv, sys, os
from collections import Counter, defaultdict

in_csv, out_png = sys.argv[1], sys.argv[2]
cpu_csv = sys.argv[3] if len(sys.argv) > 3 else ""
meta_run_at = sys.argv[4] if len(sys.argv) > 4 else ""
meta_mode   = sys.argv[5] if len(sys.argv) > 5 else ""

# Load CPU peaks per host if cpu_summary.csv is available. Used to overlay
# "peak X%" annotations on the bar chart.
cpu_peaks = {}
if cpu_csv and os.path.exists(cpu_csv):
    try:
        with open(cpu_csv) as f:
            for row in csv.DictReader(f):
                v = row.get("peak_total_pct", "")
                if v == "" or v is None:
                    continue
                try:
                    cpu_peaks[row["host"]] = float(v)
                except ValueError:
                    pass
    except Exception:
        pass

try:
    import numpy as np
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.gridspec import GridSpec
    from matplotlib.colors import LinearSegmentedColormap
except ImportError as e:
    print(f"Missing Python package: {e}. Install with: pip install matplotlib numpy", file=sys.stderr)
    sys.exit(1)

mat = defaultdict(dict)
sources, targets = set(), set()
acc = defaultdict(lambda: defaultdict(list))   # (start_epoch|None, duration, mbps)
attempts = defaultdict(lambda: defaultdict(int))  # rows per cell, with a number or not
_dur_vals = []   # duration_s of every row; the title gives the most common

def _ts(s):
    # iperf2 -y C emits "YYYYMMDDHHMMSS" with an optional ".fff"
    # millisecond suffix. Keep the fractional part -- losing it can
    # underestimate `span` by up to a second per row and inflate the
    # directional-throughput cell on tightly-clustered samples.
    if not s or len(s) < 14:
        return None
    try:
        from datetime import datetime
        secs = datetime.strptime(s[:14], "%Y%m%d%H%M%S").timestamp()
        if len(s) > 15 and s[14] == ".":
            try:
                secs += float("0." + s[15:].strip())
            except ValueError:
                pass
        return secs
    except Exception:
        return None

# Same aggregation rule as make-pivot: cluster a cell's rows by
# overlapping test windows, sum within a cluster (those flows really did
# run at once), average across clusters (those are repeated probes).
def _row_start(row):
    raw = (row.get("test_start") or "").strip()
    if raw:
        try:
            return float(raw)
        except ValueError:
            pass
    return _ts(row.get("timestamp", ""))

def _cell_value(samples):
    timed = [x for x in samples if x[0] is not None and x[1] > 0]
    if not timed:
        return sum(x[2] for x in samples) / float(len(samples))
    timed.sort(key=lambda x: x[0])
    clusters, cur, cur_end = [], [], None
    for start, dur, mbps in timed:
        if cur and cur_end is not None and start >= cur_end:
            clusters.append(cur)
            cur, cur_end = [], None
        cur.append(mbps)
        end = start + dur
        cur_end = end if cur_end is None else max(cur_end, end)
    if cur:
        clusters.append(cur)
    return sum(sum(c) for c in clusters) / float(len(clusters))

with open(in_csv) as f:
    for row in csv.DictReader(f):
        s, t = row["source"], row["target"]
        # A row that names no host has no cell (IO-048).
        if not s or not t:
            continue
        sources.add(s); targets.add(t)
        attempts[s][t] += 1
        _dur_vals.append(row.get("duration_s", ""))
        v = row.get("mbps") or ""
        try:
            f_v = float(v) if v != "" else None
        except ValueError:
            f_v = None
        if f_v is not None:
            try:
                d = float(row.get("duration_s") or "0")
            except ValueError:
                d = 0.0
            acc[s][t].append((_row_start(row), d, f_v))

for s in acc:
    for t in acc[s]:
        vs = acc[s][t]
        if not vs:
            mat[s][t] = None
            continue
        # Concurrent flows sum; repeated probes of the same pair average.
        mat[s][t] = _cell_value(vs)

# The run's duration, as make-pivot's header gives it: the value most rows
# have in duration_s, or "?" when none has one.
_durs = [v for v in _dur_vals if v not in (None, "", "0")]
meta_dur = Counter(_durs).most_common(1)[0][0] if _durs else "?"

hosts = sorted(sources | targets)
n = len(hosts)
if n == 0:
    print("No data to plot", file=sys.stderr); sys.exit(1)

# Build numeric matrix; diagonal = NaN (no self-test)
M = np.full((n, n), np.nan)
for i, s in enumerate(hosts):
    for j, t in enumerate(hosts):
        if i == j:
            continue
        v = mat.get(s, {}).get(t)
        if v is not None:
            M[i, j] = v

# A cell with no number is one of three kinds, each drawn in its own
# colour with a key (and, with cell labels, the pivot's own mark): the
# diagonal, a pair with no row in the CSV (not tested), and a pair whose
# rows all lack a number (the pivot's -(N)).
NO_NUMBER = [("diag", "#dddddd", "diagonal (no self-test)"),
             ("untested", "#ffffff", "not tested (no row in the CSV)"),
             ("failed", "#404040", "-(N) = N attempts, none successful")]
def _kind(i, j):
    if i == j:
        return "diag"
    if not np.isnan(M[i, j]):
        return None
    return "failed" if attempts.get(hosts[i], {}).get(hosts[j], 0) > 0 else "untested"

# "full-mesh" only when every directed pair has a row, as in make-pivot.
n_dirs = n * (n - 1)
n_tested = sum(1 for i in range(n) for j in range(n)
               if i != j and attempts.get(hosts[i], {}).get(hosts[j], 0) > 0)

# Per-source mean (ignoring NaN). Used both for sorting the bar chart
# and for coloring the bars on the same scale as the heatmap.
import warnings
with warnings.catch_warnings():
    warnings.simplefilter("ignore", category=RuntimeWarning)
    src_means = np.nanmean(M, axis=1)

# Red -> Yellow -> Green, low to high
cmap = LinearSegmentedColormap.from_list(
    "ryg", ["#c0392b", "#f1c40f", "#27ae60"]
)
cmap.set_bad(color="#dddddd")  # diagonals / missing

vmin = float(np.nanmin(M))
vmax = float(np.nanmax(M))
if vmin == vmax:
    vmax = vmin + 1.0   # avoid degenerate scale

# Layout/style adapts to mesh size. The heatmap is rendered at any N, but
# we degrade visual elements that stop being useful past certain thresholds:
#   - cell value annotations: drop above N=30 (too small to read)
#   - axis tick labels: thin out above N=60 (too crammed)
#   - figure size: capped so the PNG stays a sane size at huge N
annotate_cells   = n <= 30
heat_label_every = 1 if n <= 60 else max(1, n // 30)
heat_fontsize    = 10 if n <= 30 else (8 if n <= 60 else 6)
bar_label_every  = 1 if n <= 60 else max(1, n // 30)
bar_value_labels = n <= 50

fig_w = min(36, max(8, 0.55 * n + 4))
fig_h = min(32, max(8, 0.5  * n + 5))
hspace = 0.65 if n <= 30 else (0.4 if n <= 60 else 0.25)

fig = plt.figure(figsize=(fig_w, fig_h))
gs = GridSpec(2, 2, height_ratios=[3, 2], width_ratios=[40, 1],
              hspace=hspace, wspace=0.05)

ax_heat = fig.add_subplot(gs[0, 0])
ax_cbar = fig.add_subplot(gs[0, 1])
ax_bar  = fig.add_subplot(gs[1, 0])

# --- Heatmap ---
im = ax_heat.imshow(M, cmap=cmap, vmin=vmin, vmax=vmax, aspect="auto")
from matplotlib.colors import to_rgba
from matplotlib.patches import Patch
_kind_rgba = {k: to_rgba(c) for k, c, _ in NO_NUMBER}
overlay = np.zeros((n, n, 4))   # transparent where a cell has a number
for i in range(n):
    for j in range(n):
        k = _kind(i, j)
        if k:
            overlay[i, j] = _kind_rgba[k]
ax_heat.imshow(overlay, aspect="auto", interpolation="nearest")
# The key sits on the heatmap's top edge, under its title (padded for it).
ax_heat.legend(handles=[Patch(facecolor=c, edgecolor="#999999", label=lab)
                        for _, c, lab in NO_NUMBER],
               loc="lower center", bbox_to_anchor=(0.5, 1.0), borderaxespad=0.1,
               ncol=3, fontsize=8, frameon=False)

if heat_label_every == 1:
    tick_pos = list(range(n))
    tick_lab = hosts
else:
    tick_pos = list(range(0, n, heat_label_every))
    tick_lab = [hosts[i] for i in tick_pos]
ax_heat.set_xticks(tick_pos)
ax_heat.set_yticks(tick_pos)
ax_heat.set_xticklabels(tick_lab, rotation=45, ha="right", fontsize=heat_fontsize)
ax_heat.set_yticklabels(tick_lab, fontsize=heat_fontsize)
ax_heat.set_xlabel("Target (receiver direction)")
ax_heat.set_ylabel("Source (sender direction)")
sub = "" if annotate_cells else f"  (cell labels suppressed for readability at N={n})"
if n_dirs and n_tested == n_dirs:
    mesh = "iperf2 full-mesh throughput (Mbps)"
else:
    mesh = f"iperf2 throughput (Mbps), partial mesh: {n_tested} of {n_dirs} directions"
title_main = f"{mesh}  —  {n}×{n} hosts{sub}"
if meta_run_at or meta_mode or meta_dur:
    meta_bits = []
    if meta_run_at: meta_bits.append(meta_run_at)
    if meta_mode:   meta_bits.append(f"mode={meta_mode}")
    if meta_dur:    meta_bits.append(f"duration={meta_dur}s" if meta_dur != "?" else "duration=?")
    title_main = title_main + "\n" + " | ".join(meta_bits)
ax_heat.set_title(title_main, pad=22)

if annotate_cells:
    for i in range(n):
        for j in range(n):
            k = _kind(i, j)
            if k == "diag":
                ax_heat.text(j, i, "—", ha="center", va="center",
                             color="#666", fontsize=8)
            elif k == "untested":
                ax_heat.text(j, i, "n/t", ha="center", va="center",
                             color="#666", fontsize=8)
            elif k == "failed":
                ax_heat.text(j, i, f"-({attempts[hosts[i]][hosts[j]]})",
                             ha="center", va="center", color="white", fontsize=8)
            else:
                v = M[i, j]
                norm = (v - vmin) / (vmax - vmin)
                txt_color = "white" if (norm < 0.25 or norm > 0.75) else "black"
                ax_heat.text(j, i, f"{v:.0f}", ha="center", va="center",
                             color=txt_color, fontsize=8)

fig.colorbar(im, cax=ax_cbar, label="Mbps")

# --- Bar chart, sorted high to low, same colormap ---
order = np.argsort(-np.nan_to_num(src_means, nan=-np.inf))
ordered_hosts  = [hosts[i] for i in order]
ordered_means  = src_means[order]

# Drop hosts with no data (all-NaN sources)
keep = ~np.isnan(ordered_means)
ordered_hosts = [h for h, k in zip(ordered_hosts, keep) if k]
ordered_means = ordered_means[keep]

bar_colors = cmap((ordered_means - vmin) / (vmax - vmin))
xs = np.arange(len(ordered_hosts))
ax_bar.bar(xs, ordered_means, color=bar_colors, edgecolor="black", linewidth=0.5)

if bar_label_every == 1:
    ax_bar.set_xticks(xs)
    ax_bar.set_xticklabels(ordered_hosts, rotation=45, ha="right",
                           fontsize=heat_fontsize)
else:
    bar_tick_pos = list(range(0, len(ordered_hosts), bar_label_every))
    bar_tick_lab = [ordered_hosts[i] for i in bar_tick_pos]
    ax_bar.set_xticks(bar_tick_pos)
    ax_bar.set_xticklabels(bar_tick_lab, rotation=45, ha="right",
                           fontsize=heat_fontsize)

ax_bar.set_ylabel("Mean outgoing Mbps")
ax_bar.grid(axis="y", linestyle=":", alpha=0.5)

# Add headroom above the tallest bar so the value labels (and CPU annotation
# when present) don't collide with the chart title.
if bar_value_labels and len(ordered_means) > 0:
    headroom = 1.18 if cpu_peaks else 1.10
    ax_bar.set_ylim(0, max(ordered_means) * headroom)

if bar_value_labels:
    for x, v, h in zip(xs, ordered_means, ordered_hosts):
        cpu = cpu_peaks.get(h)
        if cpu is not None:
            label = f"{v:.0f}\n{cpu:.0f}% CPU"
        else:
            label = f"{v:.0f}"
        ax_bar.text(x, v, label, ha="center", va="bottom", fontsize=8)

# Bar chart subtitle hint when CPU data is present
if cpu_peaks:
    ax_bar.set_title("Hosts ranked by mean outgoing throughput "
                     "(high → low; second number = peak %CPU during test)",
                     pad=10)
else:
    ax_bar.set_title("Hosts ranked by mean outgoing throughput (high → low)",
                     pad=10)

# Empty axis below the colorbar to keep alignment clean
ax_bar_cbar = fig.add_subplot(gs[1, 1])
ax_bar_cbar.axis("off")

# The title also goes into the PNG's metadata, so it can be read without
# looking at the picture.
plt.savefig(out_png, dpi=150, bbox_inches="tight", metadata={"Title": title_main})
print(f"Wrote {out_png}")
PYEOF
    local rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
}

#------------------------------------------------------------------------------
# doctor: probe orchestrator-host prerequisites (ssh tools, python +
# matplotlib stack) up front so a missing dep fails fast instead of
# crashing 90s into `all`. Returns non-zero if anything is missing.
_doctor_check_tool() {
    local tool="$1" hint="$2"
    if command -v "$tool" >/dev/null 2>&1; then
        local ver
        ver=$("$tool" --version 2>&1 | head -n1 | tr -d '\r')
        # Doctor is explicitly a diagnostic; show its findings at the
        # default verbosity even though similar per-thing OK lines
        # elsewhere are demoted to -v.
        log "  OK  $tool   ${ver:-(no --version output)}"
        return 0
    fi
    warn "  MISSING $tool   ($hint)"
    return 1
}

_doctor_check_python_module() {
    local mod="$1"
    if ! command -v "$PYTHON_BIN" >/dev/null 2>&1; then
        return 1
    fi
    if "$PYTHON_BIN" -c "$PY_NO_CWD; import $mod" 2>/dev/null; then
        local pyver
        pyver=$("$PYTHON_BIN" -c "$PY_NO_CWD; import $mod; print(getattr($mod, '__version__', '?'))" 2>/dev/null)
        log "  OK  python -m $mod   $pyver"
        return 0
    fi
    warn "  MISSING python module '$mod'   (pip install $mod)"
    return 1
}

# results-summary: print P50/P95/min/max throughput and the slowest 5
# (host, target) pairs without opening the heatmap PNG. Reads
# results/iperf_results.csv produced by parse-csv.
cmd_results_summary() {
    _resolve_existing_run
    local csv="$RESULTS_DIR/iperf_results.csv"
    local cpu_csv="$RESULTS_DIR/cpu_summary.csv"
    [ -f "$csv" ] || die "No CSV at $csv; run: $PROG parse-csv"
    command -v "$PYTHON_BIN" >/dev/null || die "$PYTHON_BIN not found"

    "$PYTHON_BIN" - "$csv" "$cpu_csv" "$PROG" <<'PYEOF'
import sys; sys.path[:] = [p for p in sys.path if p not in ("", ".")]  # PY_NO_CWD (IO-010)
import csv, sys, os, statistics, textwrap
from collections import defaultdict

in_csv = sys.argv[1]
cpu_csv = sys.argv[2] if len(sys.argv) > 2 else ""
prog = sys.argv[3] if len(sys.argv) > 3 else "iperf-orchestrator"

# One value per directed path, by make-pivot's rule (the same _row_start
# and _cell_value as make-pivot and make-heatmap): rows whose test windows
# overlap are added (--host-flows), groups at different times averaged
# (rolling). So the count, centiles and "Slowest 5" are over the pivot's
# cells, not over CSV rows.
def _ts(s):
    if not s or len(s) < 14:
        return None
    try:
        from datetime import datetime
        secs = datetime.strptime(s[:14], "%Y%m%d%H%M%S").timestamp()
        if len(s) > 15 and s[14] == ".":
            try:
                secs += float("0." + s[15:].strip())
            except ValueError:
                pass
        return secs
    except Exception:
        return None

def _row_start(row):
    raw = (row.get("test_start") or "").strip()
    if raw:
        try:
            return float(raw)
        except ValueError:
            pass
    return _ts(row.get("timestamp", ""))

def _cell_value(samples):
    timed = [x for x in samples if x[0] is not None and x[1] > 0]
    if not timed:
        return sum(x[2] for x in samples) / float(len(samples))
    timed.sort(key=lambda x: x[0])
    clusters, cur, cur_end = [], [], None
    for start, dur, mbps in timed:
        if cur and cur_end is not None and start >= cur_end:
            clusters.append(cur)
            cur, cur_end = [], None
        cur.append(mbps)
        end = start + dur
        cur_end = end if cur_end is None else max(cur_end, end)
    if cur:
        clusters.append(cur)
    return sum(sum(c) for c in clusters) / float(len(clusters))

paths = set()                 # every (source, target) with a row
acc = defaultdict(list)       # (source, target) -> [(start, duration, mbps)]
unnamed = 0                   # rows naming no host (NO_HEADER, READ_ERROR)
with open(in_csv) as f:
    for row in csv.DictReader(f):
        s, t = row.get("source", ""), row.get("target", "")
        if not s or not t:
            unnamed += 1
            continue
        paths.add((s, t))
        try:
            v = float(row.get("mbps") or "")
        except ValueError:
            continue
        try:
            d = float(row.get("duration_s") or "0")
        except ValueError:
            d = 0.0
        acc[(s, t)].append((_row_start(row), d, v))

vals = [(_cell_value(acc[p]), p[0], p[1]) for p in acc]   # (mbps, source, target)
# A path with rows but no number counts once, as its one -(N) pivot cell.
errors = len(paths) - len(acc) + unnamed

if not vals:
    print("No measured throughput rows in", in_csv)
    sys.exit(1)

mbps = sorted(v for v,_,_ in vals)
n = len(mbps)
def pct(p):
    # nearest-rank percentile, fine for summary stats.
    k = max(0, min(n - 1, int(round(p/100 * (n - 1)))))
    return mbps[k]

print(f"Throughput summary across {n} measured directions ({errors} errored/missing)")
print(f"  min:    {mbps[0]:>10.2f} Mbps")
print(f"  P50:    {pct(50):>10.2f} Mbps")
print(f"  mean:   {statistics.mean(mbps):>10.2f} Mbps")
print(f"  P95:    {pct(95):>10.2f} Mbps")
print(f"  max:    {mbps[-1]:>10.2f} Mbps")

print()
print("Slowest 5 (source -> target):")
slowest = sorted(vals)[:5]
for v, s, t in slowest:
    print(f"  {v:>10.2f}  {s} -> {t}")

# ---- What next -------------------------------------------------------------
# mx-style guidance: turn what the numbers say into the next command to
# run. Only patterns the data actually supports; nothing speculative.
hints = []
p50 = pct(50)

if errors:
    where = "they show as -(N) cells in the pivot"
    if unnamed:
        where = (f"{unnamed} of them from a log that names no host (its status is "
                 f"in iperf_results.csv), any others as -(N) cells in the pivot")
    hints.append(
        f"{errors} direction(s) produced no measurement -- {where}. "
        f"`{prog} status` probes daemons, iperf2 and live "
        f"progress on every host; `{prog} check-iperf` verifies the installs.")

# "Slow" is against the median; with fewer than three directions the
# nearest-rank median is the slowest itself, so against the fastest.
ref, ref_name = (p50, "the median") if n >= 3 else (mbps[-1], "the fastest")
if ref > 0 and mbps[0] < 0.5 * ref:
    w_v, w_s, w_t = slowest[0]
    hints.append(
        f"the slowest direction ({w_s} -> {w_t} at {w_v:.0f} Mbps) runs below "
        f"half {ref_name} ({ref:.0f} Mbps) -- typically a bad link, duplex "
        f"mismatch, or negotiated speed. Isolate it: put just those two hosts "
        f"in the list and `{prog} run sequential-pair`.")
# Uniform needs two directions to compare, and is no clean bill of health
# while any direction produced no measurement.
elif n >= 2 and not errors and p50 > 0 and (pct(95) - mbps[0]) < 0.15 * p50:
    hints.append(
        f"throughput is uniform across the mesh (spread under 15% of the "
        f"median) -- the fabric is clean at this load. Raise the load: "
        f"`{prog} run --host-flows 4` (concurrent flows per link) or "
        f"`--streams 4` (TCP streams inside each test).")

# Peak-CPU join: a host pinned near 100% during the test is measuring its
# own CPU, not the network. cpu_summary.csv is written by parse-cpu; when
# it is absent (parse-cpu skipped) this section just stays quiet.
# A host whose busiest single CPU was saturated (softirq at 85% or more,
# or never more than 15% idle) can cap its numbers while the host as a
# whole looks idle: on 16 CPUs one full CPU is a sixteenth of the total.
# Those columns come from mpstat only; a /proc/stat host has them blank,
# and is judged on peak_total_pct alone.
def _pct(row, key):
    try:
        return float(row.get(key) or "")
    except ValueError:
        return None

hot = []
core_hot = []    # (busiest CPU %, host, softirq %, softirq CPU, idle floor %, peak %)
if cpu_csv and os.path.exists(cpu_csv):
    try:
        with open(cpu_csv) as f:
            for row in csv.DictReader(f):
                peak = _pct(row, "peak_total_pct")
                if peak is None:
                    continue
                if peak >= 85.0:
                    hot.append((peak, row.get("host", "?")))
                    continue
                soft = _pct(row, "peak_softirq_pct")
                floor = _pct(row, "peak_idle_floor_pct")
                if (soft is not None and soft >= 85.0) or (floor is not None and floor <= 15.0):
                    busiest = max(soft or 0.0, 100.0 - floor if floor is not None else 0.0)
                    core_hot.append((busiest, row.get("host", "?"), soft,
                                     (row.get("peak_softirq_cpu") or "").strip(), floor, peak))
    except OSError:
        pass
if hot:
    hot.sort(reverse=True)
    peak, host = hot[0]
    more = f" (and {len(hot) - 1} more host(s) over 85%)" if len(hot) > 1 else ""
    hints.append(
        f"{host} peaked at {peak:.0f}% CPU during the test{more} -- its numbers "
        f"may be CPU-bound, not network-bound. Check cpu_summary.csv for "
        f"per-core softirq peaks (single-core saturation from unspread NIC "
        f"IRQs is the usual culprit).")
if core_hot:
    core_hot.sort(key=lambda x: x[0], reverse=True)
    _, host, soft, cpu, floor, peak = core_hot[0]
    if soft is not None and soft >= 85.0:
        one = f"CPU {cpu}" if cpu else "one CPU"
        what = f"{one} of {host} reached {soft:.0f}% softirq"
    else:
        what = f"one CPU of {host} was never more than {floor:.0f}% idle"
    more = (f" (and {len(core_hot) - 1} more host(s) with one CPU over 85%)"
            if len(core_hot) > 1 else "")
    hints.append(
        f"{what} while the host as a whole peaked at {peak:.0f}%{more} -- its "
        f"numbers may be capped by that one CPU, not the network. NIC "
        f"interrupts that all land on one core (RSS or IRQ affinity) are the "
        f"usual cause; cpu_summary.csv has the per-core peaks.")

if hints:
    print()
    print("What next:")
    for h in hints:
        print(textwrap.fill(h, width=78, initial_indent="  - ",
                            subsequent_indent="    "))
PYEOF
}

cmd_version() {
    # GNU convention: "<program> <version>" alone on the first line, so
    # anything parsing the version keeps working, followed by the
    # copyright and warranty notice.
    echo "iperf-orchestrator $ORCH_VERSION"
    echo "$ORCH_COPYRIGHT"
    echo "License: $ORCH_LICENSE <https://www.gnu.org/licenses/gpl-3.0.html>"
    echo "This is free software: you are free to change and redistribute it."
    echo "There is no warranty, to the extent permitted by law."
}

cmd_doctor() {
    log "=== doctor: orchestrator-host prerequisites ==="
    local missing=0

    _doctor_check_tool ssh          "install openssh-client" || missing=$((missing + 1))
    _doctor_check_tool scp          "install openssh-client" || missing=$((missing + 1))

    _doctor_check_tool "$PYTHON_BIN" "install python3" || missing=$((missing + 1))

    local mod
    for mod in numpy matplotlib; do
        _doctor_check_python_module "$mod" || missing=$((missing + 1))
    done

    if [ "$missing" -eq 0 ]; then
        log "doctor: all prerequisites OK"
        return 0
    fi
    warn "doctor: $missing issue(s) above"
    return 1
}

#------------------------------------------------------------------------------
# export-overlay: render this run as overlay samples for the datacenter layout
# viewer (a .dc floor plan plus a results file it paints over the racks). The
# format is one sample per line -- `<test> <target> <value> [key=value ...]`,
# with `!test` lines carrying units, palette direction and display ranges --
# and it is append-only by design, so a nightly `--overlay-append` into one
# file accumulates runs rather than replacing them.
#
# This is the authoritative rendering of a run: everything the orchestrator
# actually measured, named and scaled so the first render is already readable.
# Three of the overlays answer questions the raw numbers cannot on their own:
#
#   iperf_rel_median  each direction against the run's own median, so a bad
#                     link stands out whatever the fabric's absolute speed is
#                     (credited to the sender; iperf_rel_median_in credits
#                     the receiver, so a host slow to receive shows too)
#   iperf_asymmetry   the gap between a pair's two directions -- the shape a
#                     duplex mismatch or one-way congestion makes
#   iperf_ok_pct      how much of a host's mesh actually measured, so a host
#                     that mostly failed cannot hide behind its one good link
#
# Targets are the host names this orchestrator tested with, which is what makes
# the layout match without a mapping step: generate the server list from the .dc
# file and the names already agree. When they don't (an IP list against a
# hostname layout), --overlay-map renames them.
#
# A direction that produced no number is never exported as 0 Mb/s -- that would
# paint a dead link as merely slow. It lands as iperf_status=FAIL, carrying the
# status that explains it, and is counted against its host's iperf_ok_pct.
cmd_export_overlay() {
    _resolve_existing_run
    local csv="$RESULTS_DIR/iperf_results.csv"
    local cpu_csv="$RESULTS_DIR/cpu_summary.csv"
    [ -f "$csv" ] || die "No CSV at $csv; run: $PROG parse-csv"
    command -v "$PYTHON_BIN" >/dev/null || die "$PYTHON_BIN not found"

    local out="$IPERF_OVERLAY_OUT"
    [ -n "$out" ] || out="$RESULTS_DIR/iperf_overlay.tsv"

    # Format follows the destination's extension unless pinned, so
    # `--overlay-out nightly.ndjson` needs no second flag.
    local fmt="$IPERF_OVERLAY_FORMAT"
    if [ -z "$fmt" ]; then
        case "$out" in
            *.ndjson|*.json) fmt="ndjson" ;;
            *)               fmt="tsv" ;;
        esac
    fi
    case "$fmt" in
        tsv|ndjson) ;;
        *) die "--overlay-format: expected 'tsv' or 'ndjson', got '$fmt'" ;;
    esac

    if [ -n "$IPERF_OVERLAY_MAP" ] && [ ! -f "$IPERF_OVERLAY_MAP" ]; then
        die "--overlay-map: no such file: $IPERF_OVERLAY_MAP"
    fi

    # Progress lines would corrupt the samples when the destination is
    # stdout, so they only go out when it isn't; the python half reports
    # its counts on stderr either way.
    [ "$out" = "-" ] || log "Exporting overlay samples -> $out"

    # The mode is the first thing to know when reading these numbers: a
    # parallel run is every host under load at once, a sequential-pair run is
    # one link's uncontended maximum. They are not comparable, and the file
    # says which it was.
    local mode="(unknown)"
    [ -f "$RESULTS_DIR/.run_mode" ] && mode=$(cat "$RESULTS_DIR/.run_mode")

    if [ -n "$IPERF_OVERLAY_LINE_RATE" ]; then
        _validate_uint "--overlay-line-rate" "$IPERF_OVERLAY_LINE_RATE" 1
    fi

    # Hosts the run was supposed to cover. A host that produced no row at
    # all is the silent hole in every results file: with nothing to paint,
    # the viewer draws it exactly like a host that was never part of the
    # test. Reading the list lets those hosts say so instead.
    local expected="" peer_counts=""
    if [ -n "$SERVER_LIST_FILE" ] && [ -f "$SERVER_LIST_FILE" ]; then
        expected=$(read_servers | tr '\n' ',')
        # How many peers each host was *meant* to exchange with, which is
        # what turns a peer count into a coverage percentage. A pair grid
        # says so exactly; a plain list means full mesh.
        local -a _hosts=()
        while IFS= read -r _h; do [ -n "$_h" ] && _hosts+=("$_h"); done < <(read_servers)
        _load_pair_grid "$SERVER_LIST_FILE"
        local _a _b _n
        for _a in ${_hosts[@]+"${_hosts[@]}"}; do
            _n=0
            for _b in ${_hosts[@]+"${_hosts[@]}"}; do
                [ "$_a" = "$_b" ] && continue
                if [ "$_GRID_PRESENT" = "1" ]; then
                    if [ -n "${PAIR_OK["$_a|$_b"]:-}" ] || [ -n "${PAIR_OK["$_b|$_a"]:-}" ]; then
                        _n=$((_n + 1))
                    fi
                else
                    _n=$((_n + 1))
                fi
            done
            peer_counts="${peer_counts}${_a}:${_n},"
        done
    fi

    "$PYTHON_BIN" - "$csv" "$cpu_csv" "$out" "$fmt" \
        "$IPERF_OVERLAY_APPEND" "$IPERF_OVERLAY_META" "$IPERF_OVERLAY_REDUCE" \
        "$IPERF_OVERLAY_PREFIX" "$IPERF_OVERLAY_MAP" "$RUN_ID" \
        "$ORCH_VERSION" "$mode" "$expected" "$IPERF_OVERLAY_LINE_RATE" \
        "$IPERF_OVERLAY_TEST_PREFIX" "$IPERF_OVERLAY_RUN" "$IPERF_OVERLAY_WINDOW" \
        "$peer_counts" "$IPERF_BANDWIDTH" <<'PYEOF'
import sys; sys.path[:] = [p for p in sys.path if p not in ("", ".")]  # PY_NO_CWD (IO-010)
import csv, io, json, os, sys
from collections import Counter

results_csv = sys.argv[1]
cpu_csv     = sys.argv[2]
out_path    = sys.argv[3]
fmt         = sys.argv[4]
append      = sys.argv[5] == "1"
want_meta   = sys.argv[6] == "1"
want_reduce = sys.argv[7] == "1"
prefix      = sys.argv[8]
map_path    = sys.argv[9]
run_id      = sys.argv[10]
version     = sys.argv[11]
run_mode    = sys.argv[12]
expected    = [h for h in sys.argv[13].split(",") if h.strip()]
line_rate   = float(sys.argv[14]) if len(sys.argv) > 14 and sys.argv[14].strip() else None
test_prefix = sys.argv[15]
run_label   = sys.argv[16].strip()
window      = int(sys.argv[17]) if sys.argv[17].strip() else 0
peer_counts = sys.argv[18]
bandwidth   = sys.argv[19].strip()

# Every overlay this run can produce, in the order they are declared.
#
# The metadata is what makes the first render readable rather than a puzzle:
# `higher=` picks the ramp direction, `min`/`max` pin percentages to their real
# 0-100 scale (auto-scaling makes a 30% CPU peak look alarming just for being
# the highest), `agg=` presets the reduction that answers the overlay's own
# question when a rack or room is collapsed, and `short=` is what gets printed
# on an element's slice when several overlays are shown at once.
ORDER = [
    "mbps_out", "mbps_in", "mbps_duplex", "gbytes",
    "line_util", "rel_median", "rel_median_in", "asymmetry",
    "achieved", "state", "status", "fail_kind", "ok_pct", "peers",
    "coverage", "tests",
    "cpu_peak", "cpu_mean", "cpu_softirq",
    "cpu_sys", "cpu_user", "cpu_idle_floor",
    "bind_iface",
]
TESTS = {
    "mbps_out": [
        ("unit", "Mb/s"), ("higher", "good"), ("decimals", "0"),
        ("short", "OUT"), ("label", "Outbound Mb/s per direction")],
    "mbps_in": [
        ("unit", "Mb/s"), ("higher", "good"), ("decimals", "0"),
        ("short", "IN"), ("label", "Inbound Mb/s per direction")],
    "mbps_duplex": [
        ("unit", "Mb/s"), ("higher", "good"), ("decimals", "0"),
        ("short", "DUP"), ("label", "Total duplex Mb/s carried")],
    # Bytes are additive over time in a way rates are not, so this total is
    # exact in every mode -- the honest answer to "how much did this rack
    # actually move", and the number a burn-in report quotes.
    "gbytes": [
        ("unit", "GB"), ("higher", "good"), ("decimals", "1"),
        ("short", "DATA"), ("label", "Total data carried")],
    # Only with --overlay-line-rate. This is the overlay that catches the
    # failure iperf_rel_median cannot see: when the *whole* fabric is at half
    # speed, every direction sits at 100% of a median that is itself wrong,
    # and only an absolute reference shows it.
    "line_util": [
        ("unit", "%"), ("higher", "good"), ("min", "0"), ("max", "100"),
        ("agg", "median"), ("decimals", "0"),
        ("short", "UTIL"), ("label", "Throughput vs line rate")],
    # Diverging palette around 100%: blue is faster than the run's median,
    # red is slower, and the midpoint is "normal for this fabric".
    #
    # agg=median, and the choice matters more than it looks. On a full mesh
    # every host talks to the slow host, so every host's *worst* direction is
    # the one to it -- aggregating with min paints the whole floor red and
    # leaves the sick host indistinguishable from its neighbours. A host that
    # is itself slow to send has all of its directions slow, so its median
    # drops while a healthy host with one bad peer stays near 100%. That is the
    # difference between "I am slow" and "I have a slow peer", which is the
    # question this overlay exists to answer. (Switch it to min in the viewer
    # when you do want the worst link anywhere.)
    #
    # Credited to the sender only. A host that is slow to *receive* sends at
    # full speed, so it reads ~100% here and its slow directions land on its
    # peers, one each, where the median hides them -- rel_median_in is the
    # same score credited to the receiver, which is where that host shows.
    "rel_median": [
        ("unit", "%"), ("higher", "good"), ("palette", "rdbu"),
        ("min", "0"), ("max", "200"), ("agg", "median"), ("decimals", "0"),
        ("short", "REL"), ("label", "Sent throughput vs run median")],
    "rel_median_in": [
        ("unit", "%"), ("higher", "good"), ("palette", "rdbu"),
        ("min", "0"), ("max", "200"), ("agg", "median"), ("decimals", "0"),
        ("short", "RELIN"), ("label", "Received throughput vs run median")],
    # agg=median, for the reason rel_median gives against min: on a full
    # mesh every host shares a pair with a lopsided host, so max paints every
    # host with that pair's gap and the host at fault looks like the rest.
    # Its own pairs are all lopsided, so its median stands out. (Switch it to
    # max in the viewer for the most lopsided pair on each host.)
    "asymmetry": [
        ("unit", "%"), ("higher", "bad"), ("min", "0"), ("max", "100"),
        ("agg", "median"), ("decimals", "0"),
        ("short", "ASYM"), ("label", "Direction asymmetry within a pair")],
    # What was asked for versus what arrived: with --bandwidth, iperf2 was
    # told to aim at a rate, and falling short of it is a finding whatever
    # the NIC could have done. The rate is the run's own, as each test's log
    # recorded it, not whatever --bandwidth says at export time.
    # (matrix_orchestrator exports the same idea as mx_achieved, against its
    # target pps.)
    "achieved": [
        ("unit", "%"), ("higher", "good"), ("min", "0"), ("max", "100"),
        ("agg", "median"), ("decimals", "0"),
        ("short", "ACHV"), ("label", "Rate achieved vs the -b target")],
    # The roll call, one sample per host, kept apart from the per-direction
    # verdict so the two granularities can never reduce into each other.
    "state": [
        ("agg", "last"), ("short", "STATE"), ("label", "Did this host test?")],
    "status": [
        ("short", "STAT"), ("label", "Directed test outcome")],
    # Only the failures, coloured by *why*: the viewer gives each distinct
    # word its own stable colour, so a rack full of DIRECTION_MISSING reads
    # differently from one full of READ_ERROR, which is the difference
    # between a host that never ran and a host whose logs did not come back.
    "fail_kind": [
        ("short", "WHY"), ("label", "How a direction failed")],
    # The worse of the two directions, not their average: a host that receives
    # fine and cannot send anything is broken, and averaging the two halves
    # would report it as half-well. The sent=/recv= metadata says which side
    # failed.
    "ok_pct": [
        ("unit", "%"), ("higher", "good"), ("min", "0"), ("max", "100"),
        ("agg", "min"), ("decimals", "0"),
        ("short", "OK%"), ("label", "Success rate, worst of send and receive")],
    # How wide a host's mesh actually got. A partial-mesh grid and a rolling
    # run both leave hosts with far fewer peers than the fleet has, and that
    # is invisible in a throughput number that looks fine.
    "peers": [
        ("higher", "good"), ("agg", "min"), ("decimals", "0"),
        ("short", "PEER"), ("label", "Distinct peers measured")],
    # The same count against the peers this host was *meant* to reach, which
    # is the readable form: a rolling run cut short leaves hosts at 40% here
    # while `peers` just says 8. A pair grid narrows what "meant to" means,
    # so a partial mesh still reads 100% when it is complete.
    "coverage": [
        ("unit", "%"), ("higher", "good"), ("min", "0"), ("max", "100"),
        ("agg", "min"), ("decimals", "0"),
        ("short", "COV"), ("label", "Peers measured, of those planned")],
    # How many directed tests this host took part in: sample count is
    # confidence, and in rolling mode it is wildly uneven between hosts.
    "tests": [
        ("higher", "good"), ("agg", "min"), ("decimals", "0"),
        ("short", "N"), ("label", "Directed tests this host was in")],
    "cpu_peak": [
        ("unit", "%"), ("higher", "bad"), ("min", "0"), ("max", "100"),
        ("decimals", "0"), ("short", "CPU"), ("label", "Peak host CPU")],
    "cpu_mean": [
        ("unit", "%"), ("higher", "bad"), ("min", "0"), ("max", "100"),
        ("decimals", "0"), ("short", "AVG"), ("label", "Mean host CPU")],
    "cpu_softirq": [
        ("unit", "%"), ("higher", "bad"), ("min", "0"), ("max", "100"),
        ("decimals", "0"), ("short", "SIRQ"),
        ("label", "Peak softirq on one core")],
    "cpu_sys": [
        ("unit", "%"), ("higher", "bad"), ("min", "0"), ("max", "100"),
        ("decimals", "0"), ("short", "SYS"), ("label", "Peak system CPU")],
    "cpu_user": [
        ("unit", "%"), ("higher", "bad"), ("min", "0"), ("max", "100"),
        ("decimals", "0"), ("short", "USR"), ("label", "Peak user CPU")],
    # The floor, not the average: one saturated core caps a flow even while
    # the box looks idle.
    "cpu_idle_floor": [
        ("unit", "%"), ("higher", "good"), ("min", "0"), ("max", "100"),
        ("agg", "min"), ("decimals", "1"), ("short", "IDLE"),
        ("label", "Lowest idle on one core")],
    # Only present when --bind was used: which NIC the traffic actually rode.
    # Half a floor testing over a different interface than the other half is
    # the explanation for an asymmetry you would otherwise chase in the
    # fabric.
    "bind_iface": [
        ("short", "NIC"), ("label", "Interface the test bound to")],
}
# A known line rate turns the throughput overlays from relative shading into
# absolute readings: without it the viewer fits the colour ramp to whatever
# the run happened to produce, so a floor running uniformly at half speed
# still paints a comfortable green.
if line_rate:
    for name, top in (("mbps_out", line_rate), ("mbps_in", line_rate),
                      ("mbps_duplex", line_rate * 2)):
        TESTS[name] = TESTS[name] + [("min", "0"), ("max", "%g" % top)]

CPU_COLUMNS = [
    ("cpu_peak", "peak_total_pct"),
    ("cpu_mean", "mean_total_pct"),
    ("cpu_softirq", "peak_softirq_pct"),
    ("cpu_sys", "peak_sys_pct"),
    ("cpu_user", "peak_user_pct"),
    ("cpu_idle_floor", "peak_idle_floor_pct"),
]

# A results line is whitespace separated and quote aware, so a field can hold
# neither: a quote would swallow the rest of the line into one token.
WHITESPACE = set(" \t\r\n")
BAD_IN_FIELD = set(' \t\r\n"')


def fail(message):
    sys.exit("export-overlay: " + message)


def number(cell):
    """A finite float, or None for a blank/absent/unparseable cell.

    Blank means "not measured" everywhere in these CSVs, and is deliberately
    not zero: a zero here would be averaged in by the viewer and flatter the
    result.
    """
    if cell is None:
        return None
    text = str(cell).strip()
    if not text:
        return None
    try:
        value = float(text)
    except ValueError:
        return None
    if value != value or value in (float("inf"), float("-inf")):
        return None
    return value


def trim(value):
    """A number for a results file: four significant digits, fixed notation.

    %g would write a host's aggregate throughput as 1.163e+06 -- correct, and
    unreadable in a file people grep. matrix_orchestrator's export settled on
    this rule; the two tools write into the same results file, so they format
    numbers the same way.
    """
    text = "%.4g" % value
    if "e" in text or "E" in text:
        text = "%.0f" % value
    return text


def median(values):
    ordered = sorted(values)
    n = len(ordered)
    if not n:
        return None
    mid = n // 2
    if n % 2:
        return ordered[mid]
    return (ordered[mid - 1] + ordered[mid]) / 2.0


def load_map(path):
    """host -> layout element, from '<host> <element>' lines."""
    mapping = {}
    if not path:
        return mapping
    with io.open(path, "r", encoding="utf-8") as handle:
        for lineno, raw in enumerate(handle, 1):
            line = raw.split("#", 1)[0].strip()
            if not line:
                continue
            parts = line.replace(",", " ").split()
            if len(parts) != 2:
                fail("%s:%d: expected '<host> <element>', got: %s"
                     % (path, lineno, line))
            mapping[parts[0]] = parts[1]
    return mapping


if run_label and any(c in BAD_IN_FIELD for c in run_label):
    fail("--overlay-run %r: the label is written onto every sample line, so "
         "it can hold no whitespace or quotes" % run_label)
run_tag = run_label or run_id


# iperf2 reads a rate suffix by its case, for -b as for every size it takes
# ("1k = 1000, 1K = 1024, 1m = 1,000,000 and 1M = 1,048,576", iperf --help):
# lowercase is decimal, UPPERCASE is binary. So `-b 1000M` sends 1048.576
# Mb/s, not 1000 -- and scoring the run against 1000 would read every
# direction ~105% of what was asked for.
RATE_SCALE = {"k": 1e3, "m": 1e6, "g": 1e9,
              "K": 2.0 ** 10, "M": 2.0 ** 20, "G": 2.0 ** 30}


def target_mbps(spec):
    """iperf2's -b rate as decimal Mb/s, read the way iperf2 reads it:
    1000m -> 1000, 1g -> 1000, but 1000M -> 1048.576 and 1G -> 1073.74;
    a bare number is bits/s. None for anything that is not a plain rate
    (a pps rate, a mean,stddev pair), which leaves iperf_achieved out."""
    text = spec.strip()
    if not text:
        return None
    scale = RATE_SCALE.get(text[-1:])
    if scale is not None:
        text = text[:-1]
    else:
        scale = 1.0
    try:
        return float(text) * scale / 1e6
    except ValueError:
        return None


target_rate = target_mbps(bandwidth)    # the export's --bandwidth, not the run's

EXPECTED_PEERS = {}
for item in peer_counts.split(","):
    if ":" in item:
        host, _, count = item.partition(":")
        try:
            EXPECTED_PEERS[host] = int(count)
        except ValueError:
            pass

HOST_MAP = load_map(map_path)
unmapped = set()
samples = []        # (test, target, value, [key=value, ...])
_seen = set()       # tests that actually got a sample


def declared():
    """The overlays this run produced, in ORDER: the viewer lists them in the
    order it meets them, and throughput-then-verdict-then-CPU is the order an
    operator reads them in, whatever order the emitting code ran."""
    return [test for test in ORDER if test in _seen]


def declared_names():
    return [(test_prefix + test, TESTS[test]) for test in declared()]


def target_for(host):
    name = HOST_MAP.get(host)
    if name is None:
        name = host
        if HOST_MAP:
            unmapped.add(host)
    name = prefix + name
    if not name or any(c in BAD_IN_FIELD for c in name):
        fail("target %r: a results file is whitespace separated and quote "
             "aware, so a target can hold neither (host %r)" % (name, host))
    return name


def meta_value(text):
    """Metadata rides on the same whitespace-separated line as the sample, so
    a value carrying whitespace would split off into a stray token."""
    return "_".join(str(text).replace('"', "'").split()) or "?"


def emit(test, host, value, extras=()):
    """File one sample. The test name is prefixed on the way out, so a second
    run exported with a different --overlay-test-prefix lands as its own set
    of overlays and the two can be compared side by side on one floor plan
    instead of averaging into each other."""
    _seen.add(test)
    samples.append((test_prefix + test, target_for(host), value, list(extras)))


# ---- iperf_results.csv: one row per direction ------------------------------
#
# Read once into memory first: the derived overlays each need the whole run
# (the median to compare against, both directions of a pair, every one of a
# host's directions) before a single sample can be written.
rows = []
with io.open(results_csv, "r", encoding="utf-8-sig", newline="") as handle:
    reader = csv.DictReader(handle)
    fields = reader.fieldnames or []
    if "source" not in fields or "target" not in fields:
        fail("%s has no source/target columns; is it an iperf_results.csv?"
             % results_csv)
    # Pre-2.0 CSVs (and hand-made ones) have no status column; there, a row
    # that carries a number is a row that succeeded.
    has_status = "status" in fields
    # The -b rate each test asked for is the run's own record (parse-csv's
    # bandwidth column, from the test log). A CSV from before it has no such
    # column, and there --bandwidth at export time is all there is to go on.
    has_rate = "bandwidth" in fields
    for row in reader:
        source = (row.get("source") or "").strip()
        target = (row.get("target") or "").strip()
        if not source or not target:
            continue
        status = (row.get("status") or "").strip()
        mbps = number(row.get("mbps"))
        ok = (status == "OK") if has_status else (mbps is not None)
        rate_spec = (row.get("bandwidth") or "").strip() if has_rate else bandwidth
        rows.append({
            "source": source, "target": target, "status": status,
            "mbps": mbps if ok else None,
            "ok": ok and mbps is not None,
            "duration": (row.get("duration_s") or "").strip(),
            "streams": (row.get("parallel_streams") or "").strip(),
            "proto": (row.get("protocol") or "").strip(),
            "at": (row.get("timestamp") or "").strip(),
            # test_start is the epoch the generated run script stamped just
            # before invoking iperf, which is what tells concurrent flows
            # apart from repeated probes below.
            "start": number(row.get("test_start")),
            "bytes": number(row.get("bytes_transferred")),
            "iface": (row.get("bind_iface") or "").strip(),
            "ip": (row.get("bind_ip") or "").strip(),
            "error": (row.get("error") or "").strip(),
            "log": (row.get("filename") or "").strip(),
            "rate_spec": rate_spec,
            "rate": target_mbps(rate_spec),
        })

# --overlay-window: the last N seconds of the run only. A long rolling run
# spends its first minutes ramping, and the steady state is what you want on
# the wall. Rows without a start time cannot be placed in time, so a window
# keeps them rather than dropping what it cannot judge.
windowed = 0
if window > 0:
    starts = [r["start"] for r in rows if r["start"] is not None]
    if starts:
        cutoff = max(starts) - window
        kept = [r for r in rows if r["start"] is None or r["start"] >= cutoff]
        windowed = len(rows) - len(kept)
        rows = kept

measured = [r for r in rows if r["ok"]]
failed = len(rows) - len(measured)
run_median = median([r["mbps"] for r in measured])


def specs_of(some_rows, scored=True):
    """The -b rates these rows asked for, each once, in first-seen order:
    only the plain rates iperf_achieved can be scored against, unless
    scored=False."""
    specs = []
    for r in some_rows:
        if r["rate_spec"] and (r["rate"] or not scored) \
                and r["rate_spec"] not in specs:
            specs.append(r["rate_spec"])
    return specs


achieved_specs = specs_of(measured)     # what iperf_achieved is scored against


def modal(key):
    counted = Counter(r[key] for r in measured if r[key])
    return counted.most_common(1)[0][0] if counted else ""


# The run's shape goes in the header once; a row that departs from it says so
# on its own samples, so a mixed-duration file stays honest without paying for
# four repeated tokens on every line.
mode_duration, mode_streams, mode_proto = modal("duration"), modal("streams"), modal("proto")


def direction_meta(row):
    extras = ["peer=" + target_for(row["target"])]
    if row["at"]:
        extras.append("at=" + meta_value(row["at"]))
    for key, common, label in (("duration", mode_duration, "dur"),
                               ("streams", mode_streams, "streams"),
                               ("proto", mode_proto, "proto")):
        if row[key] and row[key] != common:
            extras.append("%s=%s" % (label, meta_value(row[key])))
    return extras


hosts = []          # every host seen, in first-seen order
host_seen = set()
untimed = 0         # hosts whose rows carry no usable test window
sent_ok = {}
sent_total = {}
recv_ok = {}
recv_total = {}
peers = {}
byte_total = {}
carried = {}        # rows this host was either end of


def note_host(host):
    if host not in host_seen:
        host_seen.add(host)
        hosts.append(host)
        sent_ok[host] = 0
        sent_total[host] = 0
        recv_ok[host] = 0
        recv_total[host] = 0
        peers[host] = set()
        carried[host] = []
        byte_total[host] = 0.0


# A direction is a fact about both of its ends, tallied separately: counting
# only what a host sent leaves a receive-only host (a partial-mesh grid
# column) with no coverage reading at all, and merging the two hides the
# host that receives fine but cannot send.
for row in rows:
    note_host(row["source"])
    note_host(row["target"])
    sent_total[row["source"]] += 1
    recv_total[row["target"]] += 1
    if row["ok"]:
        sent_ok[row["source"]] += 1
        recv_ok[row["target"]] += 1
    if row["ok"]:
        peers[row["source"]].add(row["target"])
        peers[row["target"]].add(row["source"])
        carried[row["source"]].append(row)
        carried[row["target"]].append(row)
        if row["bytes"]:
            # Both ends carried these bytes: out of one NIC and into the other.
            byte_total[row["source"]] += row["bytes"]
            byte_total[row["target"]] += row["bytes"]


def concurrent_load(host_rows):
    """Mb/s this host was carrying at once, averaged over the run.

    Rows are either CONCURRENT -- parallel and sequential modes fire a
    round's flows together, and those rates genuinely add on the wire -- or
    REPEATED, which is what rolling mode does to the same pair all run long.
    Summing repeated samples reports more than the NIC can carry, so cluster
    rows by overlapping test window, sum inside a cluster and average across
    clusters. (make-pivot decides its cells the same way, and for the same
    reason.)

    Returns None when no row carries a usable test window: what a host had in
    flight at once is exactly the thing that cannot be known without them,
    and a mean of unrelated flows dressed up as a duplex total would be a
    made-up number on a floor plan.
    """
    timed = []
    for row in host_rows:
        duration = number(row["duration"])
        if row["start"] is not None and duration and duration > 0:
            timed.append((row["start"], duration, row["mbps"]))
    if not timed:
        return None
    timed.sort()
    clusters = []
    current = []
    current_end = None
    for start, duration, mbps in timed:
        if current and current_end is not None and start >= current_end:
            clusters.append(current)
            current, current_end = [], None
        current.append(mbps)
        end = start + duration
        current_end = end if current_end is None else max(current_end, end)
    if current:
        clusters.append(current)
    return sum(sum(c) for c in clusters) / float(len(clusters))

# Per-direction overlays, in row order so `last` means "the most recent test".
for row in rows:
    if not row["ok"]:
        continue
    extras = direction_meta(row)
    emit("mbps_out", row["source"], trim(row["mbps"]), extras)
    emit("mbps_in", row["target"], trim(row["mbps"]),
         ["peer=" + target_for(row["source"])] + extras[1:])
    if run_median:
        emit("rel_median", row["source"],
             trim(row["mbps"] / run_median * 100.0), extras[:1])
        emit("rel_median_in", row["target"],
             trim(row["mbps"] / run_median * 100.0),
             ["peer=" + target_for(row["source"])])
    if line_rate:
        emit("line_util", row["source"],
             trim(row["mbps"] / line_rate * 100.0), extras[:1])
    if row["rate"]:
        # -b caps each of a test's -P streams, and a row is the test's SUM,
        # so what iperf2 was asked to send is the rate times the streams.
        try:
            streams = max(int(row["streams"]), 1)
        except ValueError:
            streams = 1
        emit("achieved", row["source"],
             trim(row["mbps"] / (row["rate"] * streams) * 100.0), extras[:1])

# Asymmetry: how far apart a pair's two directions are, as a percentage of the
# faster one. A clean link is a few percent; a duplex mismatch or a congested
# one-way path is tens. Credited to both ends, since either NIC can be the
# cause and the floor plan is where you notice which rack they share.
# Rolling mode probes a pair over and over, so each direction is reduced to
# its median first: comparing one arbitrary probe against another would make
# ordinary run-to-run variance look like a duplex fault.
pair_samples = {}
for row in measured:
    pair_samples.setdefault((row["source"], row["target"]), []).append(row["mbps"])
pair_mbps = dict((key, median(values)) for key, values in pair_samples.items())
for (a, b), forward in sorted(pair_mbps.items()):
    if a >= b:
        continue
    back = pair_mbps.get((b, a))
    if back is None:
        continue
    top = max(forward, back)
    if top <= 0:
        continue
    gap = trim(abs(forward - back) / top * 100.0)
    emit("asymmetry", a, gap, ["peer=" + target_for(b)])
    emit("asymmetry", b, gap, ["peer=" + target_for(a)])

# Verdicts. A failed direction is a fact about the sender's mesh, so it is
# credited there; the status that explains it rides along for the inspector.
for row in rows:
    extras = ["peer=" + target_for(row["target"])]
    if row["ok"]:
        emit("status", row["source"], "OK", extras)
    else:
        if row["status"]:
            extras.append("status=" + meta_value(row["status"]))
        # What went wrong and which log says so, because the next question
        # after "which rack is red" is always "what happened there".
        if row["error"]:
            extras.append("err=" + meta_value(row["error"])[:80])
        if row["log"]:
            extras.append("log=" + meta_value(row["log"]))
        emit("status", row["source"], "FAIL", extras)
        # A second overlay carrying only the failures, coloured by kind.
        emit("fail_kind", row["source"],
             meta_value(row["status"]) if row["status"] else "UNKNOWN",
             extras[:1])

# Which interface the traffic actually rode, when --bind was used. One sample
# per direction, so a host that tested over two NICs shows both in the
# inspector and the viewer picks the one it saw most.
for row in measured:
    if row["iface"]:
        extras = ["peer=" + target_for(row["target"])]
        if row["ip"]:
            extras.append("ip=" + meta_value(row["ip"]))
        emit("bind_iface", row["source"], meta_value(row["iface"]), extras)

# What fraction of a host's own directions produced a number. A host whose
# mesh half failed reads 50% here even when its one good link is fast.
unanswered = []     # hosts named only by failed tests aimed at them
for host in hosts:
    halves = []
    if sent_total[host]:
        halves.append(sent_ok[host] * 100.0 / sent_total[host])
    if recv_total[host]:
        halves.append(recv_ok[host] * 100.0 / recv_total[host])
    if halves:
        emit("ok_pct", host, trim(min(halves)),
             ["sent=%d/%d" % (sent_ok[host], sent_total[host]),
              "recv=%d/%d" % (recv_ok[host], recv_total[host])])
    if peers[host]:
        emit("peers", host, "%d" % len(peers[host]))
    # Coverage is emitted whenever the host was planned to reach anyone, even
    # when it reached nobody: a host that answered nothing reads 0% here
    # rather than dropping off the overlay, for the same reason it gets a
    # NO-DATA state instead of no sample at all.
    planned = EXPECTED_PEERS.get(host)
    if planned:
        emit("coverage", host, trim(len(peers[host]) * 100.0 / planned),
             ["of=%d" % planned])
    if sent_total[host] or recv_total[host]:
        emit("tests", host, "%d" % (sent_total[host] + recv_total[host]))
        # In a mesh a host that was down still has rows -- every peer's
        # failed test to it names it -- but it sent no test and nothing sent
        # to it measured: it never answered, so it is NO-DATA, not TESTED.
        # A host that ran its own tests stays TESTED even if all failed.
        if sent_total[host] or recv_ok[host]:
            emit("state", host, "TESTED")
        else:
            unanswered.append(host)
            emit("state", host, "NO-DATA")
    if byte_total[host]:
        emit("gbytes", host, trim(byte_total[host] / 1e9),
             ["flows=%d" % len(carried[host])])
    if carried[host]:
        load = concurrent_load(carried[host])
        if load is None:
            untimed += 1
        else:
            emit("mbps_duplex", host, trim(load),
                 ["flows=%d" % len(carried[host])])

# Hosts the run was meant to cover that produced no row at all. Without this
# they are simply absent from the results file, and an absent element on a
# floor plan reads as "not part of this test" -- the one reading that is
# certainly wrong. iperf_state=NO-DATA says the host was asked and never
# answered (as for an `unanswered` host above), and 0% success puts it on the
# same numeric overlay as every other broken host.
silent = []
for host in expected:
    if host not in host_seen:
        silent.append(host)
        note_host(host)
        emit("state", host, "NO-DATA")
        emit("ok_pct", host, "0", ["sent=0/0", "recv=0/0"])
        planned = EXPECTED_PEERS.get(host)
        if planned:
            emit("coverage", host, "0", ["of=%d" % planned])

# ---- cpu_summary.csv: one row per host ------------------------------------
cpu_hosts = 0
if cpu_csv and os.path.isfile(cpu_csv):
    with io.open(cpu_csv, "r", encoding="utf-8-sig", newline="") as handle:
        for row in csv.DictReader(handle):
            host = (row.get("host") or "").strip()
            if not host:
                continue
            cpu_hosts += 1
            # Which parser produced these numbers, and how many cores they
            # cover: a /proc/stat host has no per-core columns at all, and
            # that is worth seeing in the inspector rather than guessing.
            shared = []
            source = (row.get("source") or "").strip()
            if source:
                shared.append("src=" + meta_value(source))
            cores = (row.get("n_cpus") or "").strip()
            if cores:
                shared.append("cores=" + meta_value(cores))
            for test, column in CPU_COLUMNS:
                value = number(row.get(column))
                if value is None:
                    continue
                extras = list(shared)
                if test == "cpu_softirq":
                    core = (row.get("peak_softirq_cpu") or "").strip()
                    if core:
                        extras.append("core=" + meta_value(core))
                emit(test, host, trim(value), extras)


# ---- optional reduction ----------------------------------------------------
def reduce_samples(sample_rows):
    """One sample per (test, target): median of the numbers.

    Median rather than mean so a single blackholed peer does not drag a
    host's whole row down, which is the failure this data is usually
    hunting. Verdicts reduce to their worst value instead -- one failed
    direction is what you want to see on the rack.
    """
    groups = {}
    order = []
    for test, target, value, _extras in sample_rows:
        key = (test, target)
        if key not in groups:
            groups[key] = []
            order.append(key)
        groups[key].append(value)
    out = []
    for key in order:
        values = groups[key]
        numbers = [number(v) for v in values]
        numbers = [n for n in numbers if n is not None]
        if len(numbers) == len(values) and numbers:
            out.append((key[0], key[1], trim(median(numbers)), []))
        elif "FAIL" in values:
            out.append((key[0], key[1], "FAIL", []))
        else:
            out.append((key[0], key[1], values[-1], []))
    return out


if want_reduce:
    samples = reduce_samples(samples)

# Every sample carries its run, so appending run after run into one results
# file keeps them distinguishable in the viewer's inspector.
if run_tag and not any(c in BAD_IN_FIELD for c in run_tag):
    for _test, _target, _value, extras in samples:
        extras.append("run=" + run_tag)


# ---- rendering -------------------------------------------------------------
def readable_stamp(text):
    """iperf2's YYYYMMDDHHMMSS, spelled for a person reading the header."""
    digits = text.split(".")[0]
    if len(digits) == 14 and digits.isdigit():
        return "%s-%s-%s %s:%s:%s" % (digits[0:4], digits[4:6], digits[6:8],
                                      digits[8:10], digits[10:12], digits[12:14])
    return text


def meta_token(key, value):
    return '%s="%s"' % (key, value) if " " in value else "%s=%s" % (key, value)


def header_lines():
    shape = []
    if mode_duration:
        shape.append("duration=%ss" % mode_duration)
    if mode_streams:
        shape.append("streams=%s" % mode_streams)
    if mode_proto:
        shape.append("proto=%s" % mode_proto)
    lines = [
        "# iperf-orchestrator %s -- overlay samples for the datacenter layout "
        "viewer" % version,
        # The mode decides what these numbers even mean: 'parallel' is the
        # whole fleet under load at once, 'sequential-pair' is one link's
        # uncontended maximum, 'rolling' is repeated sampling over time.
        "# run %s, mode %s: %d host(s), %d direction(s) measured, %d with no "
        "measurement, %d host(s) with CPU data"
        % (run_id or "?", run_mode or "?", len(hosts), len(measured), failed,
           cpu_hosts),
    ]
    if shape:
        lines.append("# run shape: %s (samples say so when they differ)"
                     % "  ".join(shape))
    stamps = [r["at"] for r in rows if r["at"]]
    if stamps:
        lines.append("# tests ran %s .. %s"
                     % (readable_stamp(min(stamps)), readable_stamp(max(stamps))))
    if window > 0:
        lines.append("# window: the last %ds of the run (%d earlier test(s) "
                     "left out)" % (window, windowed))
    if achieved_specs:
        lines.append("# -b target %s per stream (iperf2 reads "
                     "k/m/g as 10^3/10^6/10^9 and K/M/G as 2^10/2^20/2^30): "
                     "iperf_achieved is measured against it times each "
                     "test's streams"
                     % ", ".join("%s = %g Mb/s" % (spec, target_mbps(spec))
                                 for spec in achieved_specs))
    if line_rate:
        lines.append("# line rate %g Mb/s: throughput overlays are scaled "
                     "absolutely and iperf_line_util is included"
                     % line_rate)
    if silent:
        lines.append("# %d host(s) in the server list produced no rows at "
                     "all: %s" % (len(silent), " ".join(sorted(silent)[:8])))
    return lines


def tsv_lines():
    lines = []
    if want_meta:
        for name, meta in declared_names():
            tokens = [meta_token(k, v) for k, v in meta]
            lines.append("\t".join(["!test", name] + tokens))
    for test, target, value, extras in samples:
        lines.append("\t".join([test, target, value] + extras))
    return lines


def ndjson_lines():
    lines = []
    if want_meta:
        for name, meta in declared_names():
            record = [("!test", name)] + meta
            lines.append(json.dumps(dict(record), sort_keys=True))
    for test, target, value, extras in samples:
        number_value = number(value)
        record = {"test": test, "target": target,
                  "value": value if number_value is None else number_value}
        if extras:
            record["meta"] = dict(e.split("=", 1) for e in extras)
        lines.append(json.dumps(record, sort_keys=True))
    return lines


lines = ndjson_lines() if fmt == "ndjson" else tsv_lines()

# The text format opens with its '#' header, which the viewer skips. NDJSON is
# JSON on every line, and a reader of it would choke on a '#' one, so there
# the header goes to stderr, ahead of the counts below, wherever the samples go.
head = header_lines()
if fmt == "ndjson":
    for line in head:
        sys.stderr.write(line + "\n")
    head = []

if out_path == "-":
    for line in head + lines:
        sys.stdout.write(line + "\n")
else:
    existing = os.path.exists(out_path) and os.path.getsize(out_path) > 0
    # A file that does not end in a newline would otherwise glue its last
    # line to our first one.
    needs_newline = False
    if append and existing:
        with open(out_path, "rb") as handle:
            handle.seek(-1, os.SEEK_END)
            needs_newline = handle.read(1) != b"\n"
    with io.open(out_path, "a" if append else "w", encoding="utf-8") as handle:
        if needs_newline:
            handle.write(u"\n")
        for line in head:
            handle.write(line + u"\n")
        for line in lines:
            handle.write(line + u"\n")

targets = len(set(target for _t, target, _v, _e in samples))
sys.stderr.write("export-overlay: %d sample(s) across %d overlay(s) on %d "
                 "target(s), from %d measured direction(s)\n"
                 % (len(samples), len(declared()), targets, len(measured)))
if failed:
    sys.stderr.write("export-overlay: %d direction(s) had no measurement; "
                     "exported as iperf_status=FAIL and counted against "
                     "iperf_ok_pct, never as 0 Mb/s\n" % failed)
if silent:
    sys.stderr.write("export-overlay: %d host(s) in the server list produced "
                     "no rows at all; exported as iperf_state=NO-DATA with 0%% "
                     "coverage so they are visible rather than absent: %s\n"
                     % (len(silent), " ".join(sorted(silent)[:8])))


# The rate a run asked for is the run's, not the export's: say so when the
# export's own --bandwidth would have told a different story.
def same_rate(spec):
    if spec == bandwidth:
        return True
    rate = target_mbps(spec)
    return (rate is not None and target_rate is not None
            and abs(rate - target_rate) <= 1e-9 * target_rate)


recorded_specs = specs_of(rows, scored=False)
if has_rate and bandwidth and not recorded_specs:
    sys.stderr.write("export-overlay: the run recorded no -b rate, so there "
                     "is no iperf_achieved; --bandwidth %s is not what its "
                     "tests asked for\n" % bandwidth)
elif has_rate and bandwidth and not all(same_rate(spec)
                                        for spec in recorded_specs):
    sys.stderr.write("export-overlay: --bandwidth %s is not the -b this run "
                     "asked iperf2 for (%s); iperf_achieved is measured "
                     "against the run's own rate\n"
                     % (bandwidth, ", ".join(recorded_specs)))
if unanswered:
    sys.stderr.write("export-overlay: %d host(s) sent no test and had none "
                     "measured into them (unreachable, down, no daemon); "
                     "exported as iperf_state=NO-DATA: %s\n"
                     % (len(unanswered), " ".join(sorted(unanswered)[:8])))
if untimed:
    sys.stderr.write("export-overlay: %d host(s) have no test_start/duration "
                     "in the csv, so iperf_mbps_duplex is left out for them "
                     "rather than guessed at (re-run parse-csv on a newer "
                     "results set to get it)\n" % untimed)
if unmapped:
    listed = ", ".join(sorted(unmapped)[:5])
    more = " (+%d more)" % (len(unmapped) - 5) if len(unmapped) > 5 else ""
    sys.stderr.write("export-overlay: %d host(s) not in the map file, left "
                     "as-is: %s%s\n" % (len(unmapped), listed, more))
PYEOF
    local rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
}

#------------------------------------------------------------------------------
# process: pull results from the fleet and render the analysis artifacts.
#   collect-results -> parse-csv -> parse-cpu -> make-pivot -> make-heatmap
# Every step runs whatever an earlier one did, so that as much as possible
# is written; process then exits 1 if any failed, naming each in its last
# line (IO-077). A step that cannot go on at all (make-pivot with no CSV)
# still stops it there.
cmd_process() {
    local n0=${#_STEP_FAILURES[@]}
    cmd_collect_results || _step_failed collect-results ${PARALLEL_FAILED[@]+"${PARALLEL_FAILED[@]}"}
    cmd_parse_csv       || _step_failed parse-csv
    cmd_parse_cpu       || _step_failed parse-cpu
    cmd_make_pivot      || _step_failed make-pivot
    # make-heatmap's failure (a missing numpy or matplotlib, IO-060) is
    # process's too.
    cmd_make_heatmap    || _step_failed make-heatmap
    # Opt-in: only when --overlay (or one of the --overlay-* flags, or
    # $IPERF_OVERLAY) asked for it. `export-overlay` writes it on demand.
    if [ "$IPERF_OVERLAY" = "1" ]; then
        cmd_export_overlay || _step_failed export-overlay
    fi
    _steps_failed_since "$n0" process
}

#------------------------------------------------------------------------------
cmd_all() {
    local mode="${IPERF_MODE:-parallel}"
    local keep_going=0
    local arg
    for arg in "$@"; do
        case "$arg" in
            --keep-going)                              keep_going=1 ;;
            parallel|sequential-host|sequential-pair|rolling)  mode="$arg" ;;
            *) die "${_IPERF_ORCH_VERB:-all}: unknown argument: $arg (expected mode and/or --keep-going)" ;;
        esac
    done
    _check_mode "${_IPERF_ORCH_VERB:-all}" "$mode"

    # The pipeline ends by deleting REMOTE_DIR on every host: refuse one
    # that can never be the tool's own before anything starts (IO-004).
    _require_removable_remote_dir "${_IPERF_ORCH_VERB:-all}"
    _check_single_server "$mode"

    # Stop iperf daemons across the fleet on Ctrl-C / SIGTERM.
    trap '_orchestrator_signal_cleanup' INT TERM

    # Run doctor up front so missing local prereqs fail fast (before we
    # touch any host or even check the server list).
    if ! cmd_doctor; then
        if [ "$keep_going" = "1" ]; then
            _step_failed doctor
            warn "doctor reported issues; continuing because --keep-going was passed"
        else
            die "doctor reported issues; install missing tools or pass --keep-going"
        fi
    fi

    _ensure_run_id
    _validate_server_list

    # keep_going is 0 or 1, never empty, so test it (IO-032): the banner
    # and the run's orchestrator.log say --keep-going only when it was given.
    local kg_note=""
    [ "$keep_going" = "1" ] && kg_note=", --keep-going"
    log "=== Running full pipeline (run-tests mode: $mode$kg_note)  ==="
    log "Run ID: $RUN_ID"
    log "Results dir: $RESULTS_DIR"
    log "At the end: delete REMOTE_DIR $(_cmt "$REMOTE_DIR") on every host$(_plan_origin) -- only the files this tool writes there, then the directory; anything else in it stops the delete."

    # Each failed step is recorded, for the run's last line and its exit
    # status (IO-045). Up to the analysis one stops the run, unless
    # --keep-going; from the analysis on (process, stop-servers, cleanup)
    # the run goes on to its report either way, and exits 1 after it.
    local analysed=0
    _all_gate() {
        local step="$1"
        if [ "${#PARALLEL_FAILED[@]}" -gt 0 ]; then
            _step_failed "$step" "${PARALLEL_FAILED[@]}"
            if [ "$keep_going" = "1" ]; then
                warn "$step had ${#PARALLEL_FAILED[@]} failure(s); continuing (--keep-going)"
            elif [ "$analysed" = "1" ]; then
                warn "$step had ${#PARALLEL_FAILED[@]} failure(s); continuing to the report (the run exits 1 at its end)"
            else
                die "$step had ${#PARALLEL_FAILED[@]} failure(s); aborting (use --keep-going to continue, or re-run the failing step)"
            fi
        fi
    }

    cmd_check_iperf;         _all_gate check-iperf
    cmd_check_servers;       _all_gate check-servers
    # From here until stop-servers has run, an error that ends the run
    # stops this run and the daemons on its way out (IO-024).
    trap '_orchestrator_exit_cleanup' EXIT
    cmd_start_servers;       _all_gate start-servers
    cmd_run_tests "$mode"   # also runs create-scripts + distribute-scripts internally
    analysed=1
    if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
        # No test ran, so there is nothing to collect or analyse (IO-036).
        log "--dry-run: no test ran, so the analysis (collect-results, parse-csv, parse-cpu, make-pivot, make-heatmap) is skipped"
    else
        cmd_process          # collect + parse-csv + parse-cpu + make-pivot + make-heatmap
    fi
    cmd_stop_servers;        _all_gate stop-servers
    trap - EXIT
    _IPERF_ORCH_INTERNAL=1 cmd_cleanup
    _all_gate cleanup
    if [ "${#_COLLECT_FAILED[@]}" -gt 0 ]; then
        warn "results not collected from ${#_COLLECT_FAILED[@]} host(s); what they hold is kept there. Once the cause is fixed, with the same settings: '$PROG --run-id $RUN_ID process' fetches them and analyses the run again, then '$PROG clean --yes' removes them"
    fi
    if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
        log "=== Dry run complete: nothing ran on any host; the run scripts it wrote are in $SCRIPTS_DIR ==="
        trap - INT TERM
        return 0
    fi
    log "=== Pipeline complete ==="
    echo

    local pivot="$RESULTS_DIR/iperf_pivot.txt"
    if [ -f "$pivot" ]; then
        echo "================================ Pivot table ================================"
        cat "$pivot"
        echo "============================================================================="
        echo
    else
        warn "no pivot table found at $pivot (make-pivot may have been skipped or failed)"
    fi

    echo "Results in: $RESULTS_DIR"
    ls -1 "$RESULTS_DIR" | sed 's/^/  /'

    local png="$RESULTS_DIR/iperf_heatmap.png"
    if [ -f "$png" ]; then
        echo
        # Mac: `open`. Linux desktop: `xdg-open`. Headless: scp it back.
        if command -v xdg-open >/dev/null 2>&1; then
            echo "View the heatmap: xdg-open $png"
        elif command -v open >/dev/null 2>&1; then
            echo "View the heatmap: open $png"
        else
            echo "Heatmap rendered to: $png  (scp it to a desktop to view)"
        fi
    fi

    trap - INT TERM
    # run names the failed steps after its own summary; all does it here.
    [ "${_IPERF_ORCH_VERB:-all}" = "run" ] || _steps_failed_since 0 all
}

#==============================================================================
# Plan-driven verbs (the mx-style surface)
#
# gen -> start -> status -> summarize -> stop -> clean, plus run/hints.
# Thin orchestration over the step commands above: the plan file carries
# the configuration, each verb prints what to do next.
#==============================================================================

# The parts of a plan gen writes. _gen_header: the comment block at the
# top of a new plan.
_gen_header() {
    echo "# iperf-orchestrator plan v1 -- one file drives every command"
    echo "#"
    echo "# Hosts live below: one per line, or a src\\dst pair grid ('#'"
    echo "# comments OK). Settings ride in the key=value tokens; edit either"
    echo "# and just re-run. Every command reads this file (./iperf_plan.conf,"
    echo "# or --plan FILE / \$IPERF_PLAN), so no flag needs repeating. CLI"
    echo "# flags and env vars still win over the plan."
    echo "#"
}

# _gen_settings MODE EXTRA: the settings lines; EXTRA (' key=value ...') is
# a last line of the keys gen writes only when someone set them.
_gen_settings() {
    echo "# mode=$1"
    echo "# port=$IPERF_PORT duration=$IPERF_DURATION streams=$IPERF_STREAMS host_flows=$IPERF_HOST_FLOWS total_time=$IPERF_TOTAL_TIME"
    echo "# bandwidth=$IPERF_BANDWIDTH length=$IPERF_LENGTH window=$IPERF_WINDOW mss=$IPERF_MSS no_nagle=$IPERF_NO_NAGLE"
    # server_bind= as given, empty when it only follows --bind, so the
    # daemons follow a later --bind or bind= too (shared_tools IO-040).
    echo "# bind=$IPERF_BIND server_bind=$_SERVER_BIND_GIVEN"
    echo "# ssh_user=$SSH_USER remote_dir=$REMOTE_DIR"
    [ -z "$2" ] || echo "#$2"
}

# _gen_grid HOSTS: the hosts (one per line) as a src\dst pair grid, keeping
# the blanked cells of the grid _load_pair_grid read, if any.
_gen_grid() {
    # mx matrix.csv shape: rows send, columns receive, a non-empty
    # cell enables that directed pair. Blank a cell to skip it.
    echo "#"
    echo "# Rows send, columns receive; 'x' tests that directed pair."
    echo "# Blank a cell to skip a direction; blank both to drop the pair."
    local hosts_arr=() gh s d
    while IFS= read -r gh; do [ -n "$gh" ] && hosts_arr+=("$gh"); done <<< "$1"
    printf 'src\\dst'
    for d in "${hosts_arr[@]}"; do printf ',%s' "$d"; done
    printf '\n'
    for s in "${hosts_arr[@]}"; do
        printf '%s' "$s"
        for d in "${hosts_arr[@]}"; do
            if [ "$s" = "$d" ]; then
                printf ','
            elif [ "$_GRID_PRESENT" = "1" ] && [ -z "${PAIR_OK["$s|$d"]:-}" ]; then
                printf ','
            else
                printf ',x'
            fi
        done
        printf '\n'
    done
}

# _gen_keep OLD MODE EXTRA GRID HOSTS: re-running gen on the plan that is
# its own server list. Only the settings lines change: the new ones go
# where the first one was (at the top, after a new header, when it had
# none) and the rest are dropped. Every other line -- comments,
# commented-out hosts, the hosts in their order, a grid's blanked cells --
# stays as it was, except that GRID=1 on a plain plan puts the grid where
# its first host line was, in place of its host lines (shared_tools IO-026).
_gen_keep() {
    local old="$1" line l put=0 conv=0 gput=0
    local -a w=()
    [ "$4" = 1 ] && [ "$_GRID_PRESENT" != 1 ] && conv=1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            '#'*)
                read -r -a w <<< "${line#\#}"
                if _plan_settings_words ${w[@]+"${w[@]}"}; then
                    if [ "$put" = 0 ]; then _gen_settings "$2" "$3"; put=1; fi
                    continue
                fi ;;
        esac
        if [ "$conv" = 1 ]; then
            l="${line#"${line%%[![:space:]]*}"}"
            case "$l" in
                ''|'#'*) ;;
                *) if [ "$gput" = 0 ]; then _gen_grid "$5"; gput=1; fi; continue ;;
            esac
        fi
        printf '%s\n' "$line"
    done < "$old"
    [ "$put" = 1 ] || return 3
}

# _gen_not_kept OLD NEW KEEP: say which lines of the old plan OLD the new
# one NEW does not carry over, so gen drops none without a word: its
# comments (with --servers), the words of its settings lines whose key the
# tool does not know, and (with --servers) its host lines.
_gen_not_kept() {
    local old="$1" new="$2" line l n=0 hostn=0 key
    local -a w=() gone=()
    local -A have=()
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] && have["$line"]=1
    done < "$new"
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        l="${line#"${line%%[![:space:]]*}"}"
        [ -n "$l" ] || continue
        case "$line" in
            '#'*)
                read -r -a w <<< "${line#\#}"
                if _plan_settings_words ${w[@]+"${w[@]}"}; then
                    for l in "${w[@]}"; do
                        key="${l%%=*}"
                        _plan_key_var "$key" || gone+=("line $n: $key= (a key the plan does not know)")
                    done
                    continue
                fi ;;
        esac
        [ -n "${have["$line"]+x}" ] && continue
        case "$l" in
            '#'*) gone+=("line $n: $(_cmt "$line")") ;;
            *)    hostn=$((hostn + 1)) ;;
        esac
    done < "$old"
    if [ "$3" != 1 ] && [ "$hostn" -gt 0 ]; then
        gone+=("$hostn host line(s), replaced by the hosts in $(_cmt "$SERVER_LIST_FILE")")
    fi
    [ "${#gone[@]}" -gt 0 ] || return 0
    local list="${gone[0]}" i
    for ((i = 1; i < ${#gone[@]}; i++)); do list+="; ${gone[$i]}"; done
    warn "gen: not carried over from the old plan $(_cmt "$old"): $list"
}

#------------------------------------------------------------------------------
# gen: write the plan file -- the single artifact that drives every other
# command. Hosts one per line, settings in '# key=value' header tokens.
# Later invocations load it automatically (./iperf_plan.conf or --plan
# FILE), so flags never need repeating and a run is reproducible from the
# one file. Because an existing plan was already loaded as defaults before
# this runs, re-running gen preserves settings you don't override; and
# re-run on the plan that holds its hosts, it keeps the plan's other lines.
cmd_gen() {
    local mode="${IPERF_MODE:-parallel}" grid=0 a
    for a in "$@"; do
        case "$a" in
            --grid) grid=1 ;;
            parallel|sequential-host|sequential-pair|rolling) mode="$a" ;;
            *) die "gen: unknown argument: $a (expected a mode and/or --grid)" ;;
        esac
    done
    _check_mode gen "$mode"
    _validate_server_list

    # If the input is already a grid (re-gen from a hand-edited plan),
    # stay a grid and keep its blanked cells; --servers with a plain list
    # resets to full mesh unless --grid asks for an explicit grid.
    _load_pair_grid "$SERVER_LIST_FILE"
    [ "$_GRID_PRESENT" = "1" ] && grid=1

    # The plan's settings tokens are whitespace-split at load time, so a
    # value containing whitespace can't round-trip. Catch it at write time.
    case "$SSH_USER$REMOTE_DIR$IPERF_BANDWIDTH$IPERF_LENGTH$IPERF_WINDOW$IPERF_MSS$IPERF_BIND$IPERF_SERVER_BIND" in
        *[[:space:]]*) die "gen: plan values cannot contain whitespace; keep using the flag/env var for that setting" ;;
    esac
    # ssh_jobs=, start_delay=, output= and allow_shared_remote_dir= are
    # written only when the plan, a variable or a flag set them, not for
    # their built-in defaults.
    local extra="" k
    for k in ssh_jobs start_delay output allow_shared_remote_dir; do
        _plan_key_var "$k"
        _given "$_PKV" || continue
        case "${!_PKV}" in
            *[[:space:]]*) die "gen: plan values cannot contain whitespace; keep using the flag/env var for that setting" ;;
        esac
        extra+=" $k=${!_PKV}"
    done

    local out="${PLAN_FILE:-$PLAN_FILE_DEFAULT}"
    local hosts
    hosts=$(read_servers)
    [ -n "$hosts" ] || die "gen: server list $SERVER_LIST_FILE has no hosts"
    local n; n=$(printf '%s\n' "$hosts" | wc -l)
    if [ "$grid" = "1" ]; then
        # Grid rows are comma-separated, so a comma inside a hostname
        # would corrupt the format.
        case "$hosts" in
            *,*) die "gen: --grid needs comma-free hostnames" ;;
        esac
    fi

    local tmp keep=0
    tmp=$(mktemp "${TMPDIR:-/tmp}/iperf-plan-XXXXXX") || die "mktemp failed"
    # Re-run on the plan that is its own server list (no --servers): keep
    # its other lines. Otherwise the plan is written afresh.
    [ -f "$out" ] && [ "$SERVER_LIST_FILE" -ef "$out" ] && keep=1
    if [ "$keep" = 1 ] && ! _gen_keep "$out" "$mode" "$extra" "$grid" "$hosts" > "$tmp"; then
        # The plan had no settings line: a header and the settings first.
        { _gen_header; _gen_settings "$mode" "$extra"; cat "$tmp"; } > "$tmp.new" \
            && mv "$tmp.new" "$tmp" || { rm -f "$tmp" "$tmp.new"; die "gen: could not write $out"; }
    elif [ "$keep" != 1 ]; then
        {
            _gen_header
            _gen_settings "$mode" "$extra"
            if [ "$grid" = "1" ]; then
                _gen_grid "$hosts"
            else
                printf '%s\n' "$hosts"
            fi
        } > "$tmp"
    fi
    if [ "$keep" = 1 ]; then
        log "gen: rewriting the settings lines of $out (its settings were this invocation's defaults; its other lines are kept)"
    elif [ -f "$out" ]; then
        log "gen: overwriting existing plan $out (its settings were this invocation's defaults)"
    fi
    [ -f "$out" ] && _gen_not_kept "$out" "$tmp" "$keep"
    mv "$tmp" "$out" || die "gen: could not write $out"
    local shape="full mesh"
    if [ "$grid" = "1" ]; then
        local edges=$(( n * (n - 1) )) gh2
        if [ "$_GRID_PRESENT" = "1" ]; then
            edges=0
            for gh2 in "${!GRID_TX_COUNT[@]}"; do
                # ${...} first: bash before 5.2 expands an associative
                # subscript again inside $((...)), running a host name's $(...).
                edges=$(( edges + ${GRID_TX_COUNT[$gh2]:-0} ))
            done
        fi
        shape="grid, $edges enabled pair(s)"
    fi
    log "gen: wrote $out ($n hosts, $shape, mode=$mode, port=$IPERF_PORT, duration=${IPERF_DURATION}s)"
    log "Next: $PROG start          # daemons up + run the tests"
    log "      (or '$PROG run' for the whole pipeline in one shot)"
}

#------------------------------------------------------------------------------
# start: daemons up, then run the tests -- one verb for the whole launch,
# mirroring `mx start`. MODE defaults to the plan's mode= line.
cmd_start() {
    local mode="" keep_going=0 a
    for a in "$@"; do
        case "$a" in
            --keep-going) keep_going=1 ;;
            parallel|sequential-host|sequential-pair|rolling) mode="$a" ;;
            *) die "start: unknown argument: $a (expected a mode and/or --keep-going)" ;;
        esac
    done
    [ -n "$mode" ] || mode="${IPERF_MODE:-parallel}"
    _check_mode start "$mode"
    _check_single_server "$mode"
    # Ctrl-C or SIGTERM from here on stops the daemons as well (IO-041),
    # not only once run-tests has begun. Cleared at the end only if set
    # here: start leaves its daemons running when it finishes.
    local start_trap=1
    [ -n "$(trap -p INT)" ] && start_trap=0
    trap '_orchestrator_signal_cleanup' INT TERM   # before start-servers
    cmd_start_servers
    # start leaves its daemons up for the next verb, and so does a start
    # that stops here: a second start uses the ones already listening.
    if [ ${#PARALLEL_FAILED[@]} -gt 0 ] && [ "$keep_going" != "1" ]; then
        die "start-servers had ${#PARALLEL_FAILED[@]} failure(s); fix the hosts or pass --keep-going (the daemons that did start are still running; '$PROG stop' stops them)"
    fi
    cmd_run_tests "$mode"
    [ "$start_trap" = 1 ] && trap - INT TERM
    log "Tests done. The iperf2 daemons are still running."
    log "Next: $PROG summarize      # collect + parse + pivot + heatmap + hints"
    log "      $PROG stop           # stop the daemons ('$PROG clean' removes every trace)"
}

#------------------------------------------------------------------------------
# summarize: everything between "the tests ran" and "here is what it
# means": collect + parse + pivot + heatmap, then the pivot itself, the
# throughput summary, and what to do next.
cmd_summarize() {
    # process's steps and results-summary: every one runs, and summarize
    # exits 1 if any failed, naming each in its last line (IO-077).
    local n0=${#_STEP_FAILURES[@]}
    cmd_process
    local pivot="$RESULTS_DIR/iperf_pivot.txt"
    if [ -f "$pivot" ]; then
        echo
        cat "$pivot"
        echo
    fi
    cmd_results_summary || _step_failed results-summary
    _steps_failed_since "$n0" summarize
}

#------------------------------------------------------------------------------
# stop: stop-servers under its mx name, with the next steps spelled out.
cmd_stop() {
    local rc=0
    cmd_stop_servers || rc=1
    log "Test logs are still on the hosts:"
    log "  $PROG summarize   # collect + analyze them"
    log "  $PROG clean       # stop + delete every trace"
    return "$rc"
}

#------------------------------------------------------------------------------
# clean: stop the daemons, remove $REMOTE_DIR on every host, and VERIFY
# the directory is actually gone -- like `mx clean`, it refuses to report
# success unless nothing is left.
_worker_clean_verify() {
    local host="$1"
    if ssh_run "$host" "$(_remote_dir_remove "$host")[ ! -e \"\$_iod\" ]"; then
        [ "${IPERF_DRY_RUN:-0}" = "1" ] && { _dry_run_row "$host"; return 0; }
        printf '%-30s CLEAN\n' "$host"
    else
        printf '%-30s LEFTOVER (%s still exists or could not be removed)\n' "$host" "$REMOTE_DIR"
        return 1
    fi
}

# Like cleanup it asks first (IO-004): --yes, or a y at the prompt when
# run on a terminal. It refuses a REMOTE_DIR that cannot be the tool's own
# before it contacts any host (see _remote_dir_removal_problem).
cmd_clean() {
    local seen_yes=0 a ans
    for a in "$@"; do
        case "$a" in
            --yes) seen_yes=1 ;;
            *) die "clean: unknown argument: $a (expected --yes)" ;;
        esac
    done
    _require_removable_remote_dir clean
    _validate_server_list
    if [ "$seen_yes" -ne 1 ]; then
        local what
        what="stop the iperf daemons and delete REMOTE_DIR $(_cmt "$REMOTE_DIR") on every host in $SERVER_LIST_FILE (only if it holds nothing but the files this tool writes)$(_plan_origin)"
        if [ -t 0 ] && [ -t 2 ]; then
            printf 'clean will %s. Continue? [y/N] ' "$what" >&2
            IFS= read -r ans || ans=""
            case "$ans" in
                y|Y|yes|YES|Yes) ;;
                *) die "clean: not confirmed; nothing was stopped or removed" ;;
            esac
        else
            die "clean will $what. Pass --yes to confirm (on a terminal it asks instead)."
        fi
    fi
    log "Stopping daemons and removing $REMOTE_DIR on every host$(_plan_origin)..."
    cmd_stop_servers
    parallel_hosts _worker_clean_verify
    if [ ${#PARALLEL_FAILED[@]} -gt 0 ]; then
        die "clean: ${#PARALLEL_FAILED[@]} host(s) still have leftovers; see the lines above"
    fi
    if [ "${IPERF_DRY_RUN:-0}" = "1" ]; then
        log "clean: --dry-run: no host was asked, so nothing was stopped or removed"
        return 0
    fi
    log "clean: no trace left on any host"
}

#------------------------------------------------------------------------------
# run: the whole pipeline in one shot -- `all` under its mx name, plus the
# post-run summary and hints. --for N pins the run's wall-time knob:
# total-time in rolling mode, per-test duration in the other modes.
cmd_run() {
    local pass=() mode="${IPERF_MODE:-parallel}" for_secs=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --for)   _flag_need "$1" "${2:-}"; for_secs="$2"; shift 2 ;;
            --for=*) for_secs="${1#*=}"; shift ;;
            --keep-going) pass+=("$1"); shift ;;
            parallel|sequential-host|sequential-pair|rolling) mode="$1"; shift ;;
            *) die "run: unknown argument: $1 (expected a mode, --for SECONDS, and/or --keep-going)" ;;
        esac
    done
    if [ -n "$for_secs" ]; then
        _validate_uint "--for" "$for_secs" 1
        if [ "$mode" = "rolling" ]; then
            IPERF_TOTAL_TIME="$for_secs"
        else
            IPERF_DURATION="$for_secs"
        fi
    fi
    # The test timeout against the duration this run will use (IO-066).
    if [ -n "$for_secs" ] && [ "$mode" != "rolling" ]; then
        _check_test_timeout "run --for"
    else
        _check_test_timeout
    fi
    _check_mode run "$mode"
    _IPERF_ORCH_VERB=run cmd_all "$mode" ${pass[@]+"${pass[@]}"}
    # A dry run has no results to summarise (IO-036), and ends with status
    # 0 once it has shown its commands, as all's does.
    [ "${IPERF_DRY_RUN:-0}" = "1" ] && return 0
    cmd_results_summary || _step_failed results-summary
    # Exit 1, naming each step that failed and its hosts (IO-045).
    _steps_failed_since 0 run
}

#------------------------------------------------------------------------------
# hints: what you want to know -> the command that gets you there, sized
# to the fleet when a server list (or plan) is at hand.
cmd_hints() {
    cat <<EOF
What do you want to know?            ->  run this

  Is the network healthy? (fastest full survey)
      $PROG gen --servers servers.txt
      $PROG run                          # parallel: every host pairs up at once

  What is each link's true maximum? (nothing else on the wire)
      $PROG run sequential-pair          # one connection at a time; slow but clean

  Does the fabric degrade under sustained load, or on a big fleet?
      $PROG run rolling --for 600        # random rolling probes; scales to any N
      $PROG run --host-flows 4           # 4 concurrent flows per link: stress it

  Can one link carry more than one stream?
      $PROG run --streams 4              # 4 TCP streams inside each test

  Is a slow host CPU-bound or network-bound?
      $PROG summarize                    # bar chart annotates peak %CPU per host;
                                         # cpu_summary.csv has per-core softirq peaks

  What is happening right now?
      $PROG status                       # probes + one live progress line per host

  Done, or need to bail out mid-run?
      $PROG stop                         # stop the daemons (logs stay)
      $PROG clean                        # stop + delete every trace, verified
EOF

    local n=0
    if [ -n "$SERVER_LIST_FILE" ] && [ -f "$SERVER_LIST_FILE" ]; then
        n=$(read_servers | wc -l)
    fi
    if [ "$n" -ge 2 ]; then
        local edges=$(( n * (n - 1) ))
        # A pair grid tests only the enabled directed edges.
        _load_pair_grid "$SERVER_LIST_FILE"
        if [ "$_GRID_PRESENT" = "1" ]; then
            edges=0
            local gh
            for gh in "${!GRID_TX_COUNT[@]}"; do
                # ${...} first; see cmd_gen.
                edges=$(( edges + ${GRID_TX_COUNT[$gh]:-0} ))
            done
        fi
        # A round lasts --duration plus the CPU sampler's tail; parallel
        # rounds also wait --start-delay, sequential ones start at once.
        local round=$(( IPERF_DURATION + CPU_SAMPLE_TAIL ))
        local seq_secs=$(( edges * round ))
        local par_secs=$(( START_DELAY + round ))
        echo
        echo "Sized for your fleet ($n hosts from ${SERVER_LIST_FILE##*/}):"
        echo "  parallel:        $edges directed tests at once; about ${par_secs}s wall"
        echo "                   (start-delay $START_DELAY + duration $IPERF_DURATION + CPU sampler ${CPU_SAMPLE_TAIL}s)"
        echo "  sequential-pair: $edges tests one at a time, $edges rounds of ${round}s; about $(( seq_secs / 60 ))m$(( seq_secs % 60 ))s wall"
        echo "                   (duration $IPERF_DURATION + CPU sampler ${CPU_SAMPLE_TAIL}s per round)"
        echo "  rolling:         runs for total-time=${IPERF_TOTAL_TIME}s; each host keeps"
        echo "                   <= host-flows=$IPERF_HOST_FLOWS probe(s) in flight"
        echo "  (These leave out the time to open each round's SSH sessions.)"
    fi
}

#==============================================================================
# Dispatcher
#==============================================================================
cmd="${1:-}"
shift || true

# -h/--help, --help-advanced or --version after the command (IO-031): run
# that instead of the command, so asking for help never acts on a host.
if [ -n "$_HELP_REQ" ]; then
    case "$cmd" in
        help|help-advanced|version) ;;
        *) cmd="$_HELP_REQ"; set -- ;;
    esac
fi

# A number that fails its check stops every command but help, help-advanced,
# version and the bare banner, which run whatever is set (IO-034). Checked
# first, as when these checks ran before the dispatcher.
case "$cmd" in
    ""|help|-h|--help|help-advanced|--help-advanced|version|--version) ;;
    # run checks the test timeout itself, against the duration run --for
    # gives it (IO-066).
    run) _validate_numbers ;;
    *) _validate_numbers; _check_test_timeout ;;
esac

# A plan named explicitly (--plan / $IPERF_PLAN) that doesn't exist is an
# error for every command except `gen`, which is how the file gets created,
# and help, help-advanced, version and the banner (IO-034).
if [ -n "${_PLAN_MISSING:-}" ]; then
    case "$cmd" in
        gen|""|help|-h|--help|help-advanced|--help-advanced|version|--version) ;;
        *) die "plan file not found: $_PLAN_MISSING (run '$PROG gen' to create it)" ;;
    esac
fi

# A plan nobody named, picked up because ./iperf_plan.conf exists, is said
# out loud (shared_tools IO-005): it sets every setting, remote_dir= and
# ssh_user= included, and a directory can hold someone else's plan. On
# stderr, so output piped elsewhere is unchanged; --quiet hides it. (For
# help and version IPERF_VERBOSITY is unchecked, hence the 2>/dev/null.)
if [ "$_PLAN_EXPLICIT" = 0 ] && [ -n "$PLAN_FILE" ] && [ -f "$PLAN_FILE" ] \
   && [ "${IPERF_VERBOSITY:-1}" -ge 1 ] 2>/dev/null; then
    case "$cmd" in
        ""|help|-h|--help|help-advanced|--help-advanced|version|--version) ;;
        *) echo "[$(ts)] Using plan $(_plan_name) from the current directory (--plan FILE or IPERF_PLAN picks another)" >&2 ;;
    esac
fi

# Values that can never be valid are refused before any command runs
# (shared_tools IO-002); help and version still show what is set.
case "$cmd" in
    ""|help|-h|--help|help-advanced|--help-advanced|version|--version) ;;
    *) _validate_values ;;
esac
case "$cmd" in
    ""|help|-h|--help|help-advanced|--help-advanced|version|--version) ;;
    *) _validate_overlay "$cmd" ;;
esac

# A command that takes no arguments refuses any it is given (IO-035), before
# it contacts a host or writes a file: `stop-servers node03` stopped the
# daemon on every host, and a global flag misspelt after the command was
# dropped unseen. help, help-advanced and version run whatever follows them.
case "$cmd" in
    summarize|stop|hints|check-iperf|check-servers|start-servers|\
    create-scripts|distribute-scripts|collect-results|stop-servers|\
    parse-csv|parse-cpu|make-pivot|make-heatmap|process|doctor|\
    results-summary|export-overlay)
        [ $# -eq 0 ] || die "$cmd: unknown argument: $1 ($cmd takes no arguments)" ;;
esac

case "$cmd" in
    "")                 first_run_banner ;;
    gen)                cmd_gen "$@" ;;
    start)              cmd_start "$@" ;;
    summarize)          cmd_summarize ;;
    stop)               cmd_stop ;;
    clean)              cmd_clean "$@" ;;
    run)                cmd_run "$@" ;;
    hints)              cmd_hints ;;
    status)             cmd_status "$@" ;;
    check-iperf)        cmd_check_iperf ;;
    check-servers)      cmd_check_servers ;;
    start-servers)      cmd_start_servers ;;
    create-scripts)     cmd_create_scripts ;;
    distribute-scripts) cmd_distribute_scripts ;;
    run-tests)          cmd_run_tests "$@" ;;
    collect-results)    cmd_collect_results ;;
    stop-servers)       cmd_stop_servers ;;
    cleanup)            cmd_cleanup "$@" ;;
    parse-csv)          cmd_parse_csv ;;
    parse-cpu)          cmd_parse_cpu ;;
    make-pivot)         cmd_make_pivot ;;
    make-heatmap)       cmd_make_heatmap ;;
    process)            cmd_process ;;
    doctor)             cmd_doctor ;;
    results-summary)    cmd_results_summary ;;
    export-overlay)     cmd_export_overlay ;;
    all)                cmd_all "$@" ;;
    help|-h|--help)     usage ;;
    help-advanced|--help-advanced) usage_advanced ;;
    version|--version)  cmd_version ;;
    *)                  err "Unknown command: $cmd"; usage; exit 2 ;;
esac
