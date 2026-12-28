#!/usr/bin/env bash
# CLI flag parser (hand-written case loop, miaur style).
set -euo pipefail

print_help() {
    cat <<'EOF'
Usage: shermit [options] [prompt ...]

A tiny pure-Bash coding agent for DeepSeek, modeled on hermit's agent loop.
With no prompt it starts an interactive REPL; with -p or prompt words it runs
one turn and prints the final answer to stdout.

Options:
  -p, --headless TEXT   Run one prompt non-interactively and print to stdout
  -m, --model NAME      DeepSeek model (default: deepseek-flash)
  -w, --workspace DIR   Workspace root directory (default: current directory)
  -A, --approval MODE   Approval mode: ask | auto | yolo (default: yolo)
  -y, --yolo            Same as --approval yolo
  -c, --continue        Continue the last session in the workspace
  -N, --new             Start a new session (default)
  -n, --max-steps N     Max model steps per user turn (default: 30)
  -b, --api-base URL    API base URL (default: https://api.deepseek.com/v1)
  -k, --api-key KEY     API key for this run (prefer DEEPSEEK_API_KEY)
      --no-md           Disable Markdown ANSI rendering of replies in REPL
  -h, --help            Show this help
  -V, --version         Print version

Environment:
  DEEPSEEK_API_KEY           API key (recommended)
  SHERMIT_MODEL         Default model override
  SHERMIT_API_BASE      Default API base override
  SHERMIT_APPROVAL      Default approval mode override
  SHERMIT_MAX_STEPS     Default max steps override

Configuration file: ~/.config/shermit/shermit.conf
EOF
}

parse_args() {
    PROMPT_TEXT=""
    OPT_CONTINUE=0
    OPT_NEW=0
    OPT_NO_MD=0
    local -a positional=()
    local arg opt val j shift_count
    local -a raw=("$@")
    local i=0 n=${#raw[@]}
    while (( i < n )); do
        arg=${raw[i]}
        if [[ $arg == --*=* ]]; then
            opt=${arg%%=*}
            val=${arg#*=}
            case $opt in
                --headless) PROMPT_TEXT=$val ;;
                --model) SHERMIT_MODEL=$val ;;
                --workspace) SHERMIT_WORKSPACE=$val ;;
                --approval) SHERMIT_APPROVAL=$val ;;
                --max-steps) SHERMIT_MAX_STEPS=$val ;;
                --api-base) SHERMIT_API_BASE=$val ;;
                --api-key) SHERMIT_API_KEY=$val ;;
                *) die "unknown option: $opt" ;;
            esac
            i=$((i + 1))
            continue
        fi
        case $arg in
            -p|--headless)
                (( i + 1 < n )) || die "$arg requires a value"
                PROMPT_TEXT=${raw[i+1]}; i=$((i + 2)) ;;
            -m|--model)
                (( i + 1 < n )) || die "$arg requires a value"
                SHERMIT_MODEL=${raw[i+1]}; i=$((i + 2)) ;;
            -w|--workspace)
                (( i + 1 < n )) || die "$arg requires a value"
                SHERMIT_WORKSPACE=${raw[i+1]}; i=$((i + 2)) ;;
            -A|--approval)
                (( i + 1 < n )) || die "$arg requires a value"
                SHERMIT_APPROVAL=${raw[i+1]}; i=$((i + 2)) ;;
            -n|--max-steps)
                (( i + 1 < n )) || die "$arg requires a value"
                SHERMIT_MAX_STEPS=${raw[i+1]}; i=$((i + 2)) ;;
            -b|--api-base)
                (( i + 1 < n )) || die "$arg requires a value"
                SHERMIT_API_BASE=${raw[i+1]}; i=$((i + 2)) ;;
            -k|--api-key)
                (( i + 1 < n )) || die "$arg requires a value"
                SHERMIT_API_KEY=${raw[i+1]}; i=$((i + 2)) ;;
            -y|--yolo) SHERMIT_APPROVAL=yolo; i=$((i + 1)) ;;
            -c|--continue) OPT_CONTINUE=1; i=$((i + 1)) ;;
            -N|--new) OPT_NEW=1; i=$((i + 1)) ;;
            --no-md) OPT_NO_MD=1; i=$((i + 1)) ;;
            -h|--help) print_help; exit 0 ;;
            -V|--version) printf 'shermit v%s\n' "$SHERMIT_VERSION"; exit 0 ;;
            --) shift_count=$((n - i - 1)); for (( j=1; j<=shift_count; j++ )); do positional+=("${raw[i+j]}"); done; i=$n ;;
            -*) die "unknown option: $arg" ;;
            *) positional+=("$arg"); i=$((i + 1)) ;;
        esac
    done
    if (( ${#positional[@]} > 0 )); then
        local joined=${positional[*]}
        if [[ -n $PROMPT_TEXT ]]; then PROMPT_TEXT="$PROMPT_TEXT $joined"; else PROMPT_TEXT=$joined; fi
    fi
    SHERMIT_API_BASE=${SHERMIT_API_BASE%/}
}
