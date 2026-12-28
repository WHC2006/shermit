#!/usr/bin/env bash
# Configuration loading: defaults < config file < environment < CLI.
set -euo pipefail

_bool_val() {
    case ${1,,} in
        1|true|yes|on) printf '1' ;;
        *) printf '0' ;;
    esac
}

config_defaults() {
    # Snapshot environment overrides before config file values are applied.
    ENV_DEEPSEEK_API_KEY=${DEEPSEEK_API_KEY:-}
    ENV_SH_API_KEY=${SHERMIT_API_KEY:-}
    ENV_SH_API_BASE=${SHERMIT_API_BASE:-}
    ENV_SH_MODEL=${SHERMIT_MODEL:-}
    ENV_SH_APPROVAL=${SHERMIT_APPROVAL:-}
    ENV_SH_MAX_STEPS=${SHERMIT_MAX_STEPS:-}
    SHERMIT_API_KEY=""
    SHERMIT_API_BASE="https://api.deepseek.com/v1"
    SHERMIT_MODEL="deepseek-flash"
    SHERMIT_APPROVAL="yolo"
    SHERMIT_MAX_STEPS=30
    SHERMIT_THINKING=0
    SHERMIT_MARKDOWN=1
    SHERMIT_WORKSPACE=""
}

config_file_path() {
    printf '%s\n' "${SHERMIT_CONFIG_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/shermit/shermit.conf}"
}

# Parse Key = Value lines without sourcing the file (no code execution).
config_load_file() {
    local conf=${1:-$(config_file_path)}
    config_defaults
    [[ -f $conf ]] || return 0
    local line key val
    while IFS= read -r line || [[ -n $line ]]; do
        line=$(_trim "${line%$'\r'}")
        # Full-line comments and blank lines skipped; '#' inside values preserved.
        [[ -n $line && $line != \#* && $line == *=* ]] || continue
        key=$(_trim "${line%%=*}")
        val=$(_trim "${line#*=}")
        local rest
        if [[ $val == \"* ]]; then
            rest=${val#\"}
            val=${rest%%\"*}
        elif [[ $val == \'* ]]; then
            rest=${val#\'}
            val=${rest%%\'*}
        else
            # Unquoted value: inline comment only when '#' follows whitespace.
            val=$(_trim "${val%%[[:space:]]#*}")
        fi
        case $key in
            ApiKey)   SHERMIT_API_KEY=$val ;;
            ApiBase)  SHERMIT_API_BASE=$val ;;
            Model)    SHERMIT_MODEL=$val ;;
            Approval) SHERMIT_APPROVAL=$val ;;
            MaxSteps) SHERMIT_MAX_STEPS=$val ;;
            Thinking) SHERMIT_THINKING=$(_bool_val "$val") ;;
            Markdown) SHERMIT_MARKDOWN=$(_bool_val "$val") ;;
        esac
    done < "$conf"
    # Keep trailing slash off ApiBase so we never emit //chat/completions.
    SHERMIT_API_BASE=${SHERMIT_API_BASE%/}
}

# Apply captured environment overrides on top of config file values.
config_apply_env() {
    if [[ -n ${ENV_DEEPSEEK_API_KEY:-} ]]; then SHERMIT_API_KEY=$ENV_DEEPSEEK_API_KEY; fi
    if [[ -n ${ENV_SH_API_KEY:-} ]]; then SHERMIT_API_KEY=$ENV_SH_API_KEY; fi
    if [[ -n ${ENV_SH_API_BASE:-} ]]; then SHERMIT_API_BASE=$ENV_SH_API_BASE; fi
    if [[ -n ${ENV_SH_MODEL:-} ]]; then SHERMIT_MODEL=$ENV_SH_MODEL; fi
    if [[ -n ${ENV_SH_APPROVAL:-} ]]; then SHERMIT_APPROVAL=$ENV_SH_APPROVAL; fi
    if [[ -n ${ENV_SH_MAX_STEPS:-} ]]; then SHERMIT_MAX_STEPS=$ENV_SH_MAX_STEPS; fi
    SHERMIT_API_BASE=${SHERMIT_API_BASE%/}
}
