#!/usr/bin/env bash
# Interactive REPL and slash commands.
set -euo pipefail

print_repl_help() {
    cat <<'EOF'
Slash commands:
  /help, /?              Show this help
  /clear, /new           Start a fresh session (clears context)
  /model [name]          Show or switch model
  /approval [mode]       Show or switch approval (ask | auto | yolo)
  /undo                  Revert file changes from the last turn
  /status                Show model, API base, workspace, session info
  /exit, /quit, /q       Quit

Any other input is sent to the agent. Ctrl-D also quits.
EOF
}

# Handle a slash command. Returns 2 to request REPL exit, 0 otherwise.
handle_slash() {
    local line=$1 cmd arg
    cmd=${line%%[[:space:]]*}
    arg=''
    if [[ $line == *[[:space:]]* ]]; then arg=$(_trim "${line#*[[:space:]]}"); fi
    case $cmd in
        /help|/?)
            print_repl_help
            ;;
        /exit|/quit|/q)
            return 2
            ;;
        /clear|/new)
            session_new
            msg "new session: $SESSION_ID"
            ;;
        /model)
            if [[ -z $arg ]]; then
                printf '%s\n' "$SHERMIT_MODEL"
            else
                SHERMIT_MODEL=$arg
                msg "model = $SHERMIT_MODEL"
            fi
            ;;
        /approval)
            if [[ -z $arg ]]; then
                printf '%s\n' "$SHERMIT_APPROVAL"
            else
                case $arg in
                    ask|auto|yolo) SHERMIT_APPROVAL=$arg; msg "approval = $SHERMIT_APPROVAL" ;;
                    *) warn "invalid approval mode: $arg (expected ask|auto|yolo)" ;;
                esac
            fi
            ;;
        /undo)
            undo_restore
            ;;
        /status)
            printf 'model:     %s\napi_base:  %s\napproval:  %s\nmax_steps: %s\nworkspace: %s\nsession:   %s\nmarkdown:  %s\n' \
                "$SHERMIT_MODEL" "$SHERMIT_API_BASE" "$SHERMIT_APPROVAL" \
                "$SHERMIT_MAX_STEPS" "$SHERMIT_WORKSPACE" "$SESSION_ID" "$SHERMIT_MARKDOWN"
            ;;
        *)
            warn "unknown command: $cmd (try /help)"
            ;;
    esac
    return 0
}

run_repl() {
    local prompt_str="${C_BOLD}${C_CYAN}shermit${C_RESET} › "
    printf 'shermit v%s (DeepSeek: %s) — type /help for commands\n' "$SHERMIT_VERSION" "$SHERMIT_MODEL" >&2
    local line rc
    while true; do
        line=''
        rc=0
        IFS= read -e -r -p "$prompt_str" line || rc=$?
        if (( rc != 0 )); then
            # Exit status > 128 means SIGINT interrupted read; otherwise EOF.
            if (( rc > 128 )); then
                printf '\n' >&2
                continue
            fi
            printf '\n' >&2
            break
        fi
        line=$(_trim "$line")
        [[ -n $line ]] || continue
        if [[ $line == /* ]]; then
            if handle_slash "$line"; then :; else
                rc=$?
                if (( rc == 2 )); then break; fi
            fi
            continue
        fi
        if run_turn "$line"; then
            if (( SHERMIT_MARKDOWN == 1 )) && (( OPT_NO_MD == 0 )); then
                markdown_render_ansi "$AGENT_LAST_REPLY"
            else
                printf '%s\n' "$AGENT_LAST_REPLY"
            fi
        else
            warn "turn failed or was interrupted"
        fi
    done
}
