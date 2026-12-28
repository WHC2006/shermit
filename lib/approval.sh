#!/usr/bin/env bash
# Approval policy: ask | auto | yolo over permission classes READ / WRITE / SHELL.
set -euo pipefail

tool_perm_class() {
    case $1 in
        read_file|list_dir) printf 'READ' ;;
        write_file|edit_file) printf 'WRITE' ;;
        run_shell) printf 'SHELL' ;;
        *) printf 'OTHER' ;;
    esac
}

# Conservative read-only shell whitelist: rejects any shell metacharacters.
is_safe_readonly_shell() {
    local cmd=$1 ch
    cmd=$(_trim "$cmd")
    [[ -n $cmd ]] || return 1
    for ch in ';' '&' '|' '>' '<' '`' '$' '(' ')' '\' $'\n' $'\r'; do
        if [[ $cmd == *"$ch"* ]]; then return 1; fi
    done
    local first=${cmd%%[[:space:]]*}
    case $first in
        ls|pwd|cat|head|tail|grep|rg|find|which|wc|file|uname|date|stat|du|df|echo)
            return 0 ;;
        git)
            local rest=${cmd#git}
            rest=$(_trim "$rest")
            local sub=${rest%%[[:space:]]*}
            case $sub in
                status|diff|log|show|branch|rev-parse) return 0 ;;
                *) return 1 ;;
            esac
            ;;
        *) return 1 ;;
    esac
}

# Returns 0 if approved, 1 if denied. Sets APPROVAL_MSG on denial.
approval_check() {
    local name=$1 args=$2
    APPROVAL_MSG=''
    local cls
    cls=$(tool_perm_class "$name")
    if [[ $cls == READ ]]; then return 0; fi
    case $SHERMIT_APPROVAL in
        yolo) return 0 ;;
    esac

    if [[ $SHERMIT_APPROVAL == auto ]]; then
        if [[ $cls == WRITE ]]; then return 0; fi
        if [[ $cls == SHELL ]]; then
            local cmd=''
            _jq_raw_str '.cmd // empty' "$args" 2>/dev/null && cmd=$REPLY
            if is_safe_readonly_shell "$cmd"; then return 0; fi
        fi
    fi

    # Need interactive confirmation.
    local summary
    case $cls in
        SHELL)
            _jq_raw_str '.cmd // empty' "$args" 2>/dev/null && summary=$REPLY || summary=$args
            ;;
        *)
            summary=$(jq -r '.path // ""' <<<"$args" 2>/dev/null || printf '%s' "$args")
            ;;
    esac
    summary=${summary//$'\n'/ }
    if (( ${#summary} > 120 )); then summary="${summary:0:120}..."; fi

    # confirm_ask returns 1 immediately on EOF (non-interactive stdin).
    if confirm_ask "Allow $name ($summary)?"; then
        return 0
    fi
    APPROVAL_MSG="user denied $name"
    return 1
}
