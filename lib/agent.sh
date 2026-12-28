#!/usr/bin/env bash
# Hermit-style minimal agent loop: LLM -> tool_calls -> tool results -> repeat.
set -euo pipefail

AGENT_LAST_REPLY=''
AGENT_ABORTED=0

_tool_brief() {
    local name=$1 args=$2 brief=''
    if [[ $name == run_shell ]]; then
        if _jq_raw_str '.cmd // ""' "$args"; then brief=$REPLY; fi
    else
        if _jq_raw_str '.path // empty' "$args"; then brief=$REPLY; fi
        if [[ -z $brief ]]; then brief=$(jq -c . <<<"$args" 2>/dev/null || true); fi
    fi
    brief=${brief//$'\n'/ }
    if (( ${#brief} > 140 )); then brief="${brief:0:140}..."; fi
    REPLY=$brief
}

# Run one user turn. Final model text is stored in AGENT_LAST_REPLY.
# Tool traces and progress go to stderr; nothing is printed to stdout here.
run_turn() {
    local user_text=$1
    AGENT_LAST_REPLY=''
    AGENT_ABORTED=0
    trap 'AGENT_ABORTED=1' INT

    build_system_prompt
    undo_reset_turn
    session_add_user "$user_text"

    local step max_steps=$SHERMIT_MAX_STEPS tools_ran=0 empty_retries=0
    local tool_choice extra_sys resp msg tc_json tc_count
    local content_txt tc tc_id fn_name fn_args brief

    for (( step=1; step<=max_steps; step=step+1 )); do
        tool_choice='auto'
        extra_sys=''
        if (( step == max_steps && tools_ran == 1 )); then
            tool_choice='none'
            extra_sys='[shermit] The step budget for this turn is exhausted. Do NOT call any tools. Answer now in plain text.'
        fi

        if ! llm_chat "$tool_choice" "$extra_sys"; then
            trap - INT
            return 1
        fi
        if (( AGENT_ABORTED == 1 )); then
            trap - INT
            warn "turn interrupted"
            return 1
        fi
        resp=$LLM_RESP
        msg=$(jq -c '.choices[0].message // empty' <<<"$resp" 2>/dev/null || true)
        if [[ -z $msg ]]; then
            error "malformed model response (missing choices[0].message)"
            trap - INT
            return 1
        fi

        tc_json=$(jq -c '(.tool_calls // []) | if type == "array" then . else [] end' <<<"$msg")
        tc_count=$(jq 'length' <<<"$tc_json")

        if (( tc_count > 0 )) && [[ $tool_choice == auto ]]; then
            session_add_assistant "$msg"
            tools_ran=1
            while IFS= read -r tc; do
                if (( AGENT_ABORTED == 1 )); then break; fi
                tc_id=$(jq -r '.id // ""' <<<"$tc")
                fn_name=$(jq -r '.function.name // ""' <<<"$tc")
                fn_args=$(jq -r 'if (.function.arguments | type) == "string" then .function.arguments else (.function.arguments | tojson) end' <<<"$tc")
                [[ -n $fn_args ]] || fn_args='{}'
                if [[ -z $tc_id ]]; then tc_id="call_missing_$step"; fi

                _tool_brief "$fn_name" "$fn_args"; brief=$REPLY
                msg2 "$fn_name $brief"

                if approval_check "$fn_name" "$fn_args"; then
                    execute_tool "$fn_name" "$fn_args"
                else
                    EXEC_RESULT="[denied] $APPROVAL_MSG"
                    warn "$APPROVAL_MSG"
                fi
                session_add_tool "$tc_id" "$EXEC_RESULT"
            done < <(jq -c '.[]' <<<"$tc_json")
            if (( AGENT_ABORTED == 1 )); then
                trap - INT
                warn "turn interrupted"
                return 1
            fi
            continue
        fi

        content_txt=''
        _jq_raw_str '.content // ""' "$msg" && content_txt=$REPLY || content_txt=''
        if [[ -n ${content_txt//[[:space:]]/} ]]; then
            # Persist final text without tool_calls so history stays paired.
            session_add_assistant "$(jq -c 'del(.tool_calls)' <<<"$msg")"
            AGENT_LAST_REPLY=$content_txt
            trap - INT
            return 0
        fi

        empty_retries=$((empty_retries + 1))
        if (( empty_retries >= 3 )); then
            error "empty model response"
            trap - INT
            return 1
        fi
        warn "empty model response, retrying"
    done

    trap - INT
    error "step limit ($max_steps) reached"
    return 1
}
