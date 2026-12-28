#!/usr/bin/env bash
# shellcheck disable=SC2034
# miaur-style shared helpers for shermit and bashidown.
set -euo pipefail

SHERMIT_VERSION="0.1.0"

_miaur_color_enabled() {
    [[ -z ${NO_COLOR:-} && -t 1 ]]
}

if _miaur_color_enabled; then
    C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'
    C_CYAN=$'\033[36m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RESET=$'\033[0m'
else
    C_RED=''
    C_GREEN=''
    C_YELLOW=''
    C_BLUE=''
    C_CYAN=''
    C_BOLD=''
    C_DIM=''
    C_RESET=''
fi

msg()   { printf '%s::%s %s\n'      "${C_BOLD}${C_BLUE}"   "${C_RESET}" "$*" >&2; }
msg2()  { printf '%s ->%s %s\n'     "${C_BOLD}${C_BLUE}"   "${C_RESET}" "$*" >&2; }
warn()  { printf '%s==>%s WARNING: %s\n' "${C_BOLD}${C_YELLOW}" "${C_RESET}" "$*" >&2; }
error() { printf '%s==>%s ERROR: %s\n'   "${C_BOLD}${C_RED}"    "${C_RESET}" "$*" >&2; }
die()   { error "$*"; exit 1; }

need_cmd() {
    local c
    for c in "$@"; do
        command -v "$c" >/dev/null 2>&1 || die "required command not found: $c"
    done
}

resolve_curl() {
    printf '%s\n' "${SHERMIT_CURL:-curl}"
}

# Prompt [y/N] (default No). Always reads from stdin so redirections such as
# </dev/null or pipes are respected (never opens /dev/tty behind the caller).
# Non-tty stdin gets a bounded timeout (SHERMIT_CONFIRM_TIMEOUT seconds, default
# 5; 0 disables) so an open-but-silent pipe cannot hang a headless run forever.
# EOF, timeout, or non-yes input returns 1.
confirm_ask() {
    local prompt=${1:-Continue?} ans=''
    local -a t_args=()
    if [[ ! -t 0 ]]; then
        local t=${SHERMIT_CONFIRM_TIMEOUT:-5}
        [[ $t =~ ^[0-9]+$ ]] || t=5
        if (( t > 0 )); then t_args=(-t "$t"); fi
    fi
    if ! read -r "${t_args[@]}" -p "$prompt [y/N] " ans; then
        return 1
    fi
    case ${ans,,} in
        y|yes) return 0 ;;
        *) return 1 ;;
    esac
}

# Extract a string from JSON via jq into REPLY without losing trailing newlines
# (command substitution strips trailing newlines unless sentinel-terminated).
# Usage: _jq_raw_str '<jq filter>' "$json" ; value in $REPLY
_jq_raw_str() {
    local filter=$1 json=$2 raw
    # jq -j emits the raw string with NO trailing newline of its own; the sentinel
    # keeps command substitution from stripping newlines belonging to the value.
    if ! raw=$(jq -j "$filter" <<<"$json" 2>/dev/null; printf '\001'); then
        return 1
    fi
    REPLY=${raw%$'\001'}
}

_trim() {
    local s=$1
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}
