#!/usr/bin/env bash
# DeepSeek Chat Completions transport (OpenAI-compatible, non-streaming).
set -euo pipefail

# Sends session.jsonl + system prompt + TOOLS_JSON to DeepSeek.
# Args: <tool_choice ("auto"|"none")> [extra_system_text (not persisted)]
# Sets global LLM_RESP to full response JSON on success (return 0).
llm_chat() {
    local tool_choice=${1:-auto} extra_sys=${2:-}
    local sys_content=$SYSTEM_PROMPT
    if [[ -n $extra_sys ]]; then sys_content+=$'\n'"$extra_sys"; fi

    local tmp_dir curl_bin
    tmp_dir=$(mktemp -d)
    curl_bin=$(resolve_curl)

    if ! jq -s \
        --arg model "$SHERMIT_MODEL" \
        --arg sys "$sys_content" \
        --arg tc "$tool_choice" \
        --arg th "$SHERMIT_THINKING" \
        --argjson tools "$TOOLS_JSON" \
        '{
            model: $model,
            messages: ([{role: "system", content: $sys}] + .),
            tools: $tools,
            tool_choice: $tc,
            stream: false,
            thinking: {type: (if $th == "1" then "enabled" else "disabled" end)}
        }' "$SESSION_FILE" > "$tmp_dir/req.json"; then
        error "failed to build LLM request from session file"
        rm -rf -- "$tmp_dir"
        return 1
    fi

    local max_time=${SHERMIT_TIMEOUT:-120}
    [[ $max_time =~ ^[1-9][0-9]*$ ]] || max_time=120

    local attempt=0 max_retries=2 delay=1 http_code='' curl_rc=0
    local start_s elapsed spin_frames='|/-\' sf idx
    while true; do
        start_s=$SECONDS
        rm -f -- "$tmp_dir/resp.json" "$tmp_dir/code" "$tmp_dir/curl.err"
        msg2 "waiting for $SHERMIT_MODEL (non-streaming)..."

        # Run curl in background so we can render a live timer and allow Ctrl-C abort.
        "$curl_bin" -sS --connect-timeout 15 --max-time "$max_time" \
            -o "$tmp_dir/resp.json" -w '%{http_code}' \
            -H 'Content-Type: application/json' \
            -H "Authorization: Bearer $SHERMIT_API_KEY" \
            --data-binary @"$tmp_dir/req.json" \
            "${SHERMIT_API_BASE}/chat/completions" >"$tmp_dir/code" 2>"$tmp_dir/curl.err" &
        local curl_pid=$! aborted=0
        sf=0
        while kill -0 "$curl_pid" 2>/dev/null; do
            if (( ${AGENT_ABORTED:-0} == 1 )); then
                aborted=1
                kill "$curl_pid" 2>/dev/null || true
                break
            fi
            if [[ -t 2 ]]; then
                idx=$((sf % 4))
                printf '\r -> model thinking %ds %s ' "$((SECONDS - start_s))" "${spin_frames:idx:1}" >&2
            fi
            sf=$((sf + 1))
            sleep 1
        done
        curl_rc=0
        wait "$curl_pid" 2>/dev/null || curl_rc=$?
        if [[ -t 2 ]]; then printf '\r\033[K' >&2; fi
        elapsed=$((SECONDS - start_s))

        if (( aborted == 1 )) || (( ${AGENT_ABORTED:-0} == 1 )); then
            warn "request cancelled"
            rm -rf -- "$tmp_dir"
            return 1
        fi

        http_code=$(cat "$tmp_dir/code" 2>/dev/null || true)
        [[ $http_code =~ ^[0-9]{3}$ ]] || http_code=000

        if [[ $http_code == 2?? ]] && [[ -s $tmp_dir/resp.json ]] && jq -e '.choices' >/dev/null 2>&1 < "$tmp_dir/resp.json"; then
            LLM_RESP=$(cat "$tmp_dir/resp.json")
            msg2 "model responded in ${elapsed}s"
            rm -rf -- "$tmp_dir"
            return 0
        fi

        # Non-streaming timeouts are not retried blindly (avoids minutes of repeated waiting).
        if [[ $http_code == 000 && $curl_rc -eq 28 ]]; then
            error "DeepSeek timed out after ${max_time}s (no response yet). Non-streaming can be slow; retry or set SHERMIT_TIMEOUT=240."
            rm -rf -- "$tmp_dir"
            return 1
        fi

        # Retry transient 5xx or immediate connection errors with short backoff.
        if { [[ $http_code == 5?? ]] || [[ $http_code == 000 ]]; } && (( attempt < max_retries )); then
            warn "DeepSeek request failed (HTTP $http_code), retrying in ${delay}s ($((attempt + 1))/$max_retries)"
            sleep "$delay"
            delay=$((delay * 2))
            attempt=$((attempt + 1))
            continue
        fi

        local err_msg=''
        if [[ -s $tmp_dir/resp.json ]]; then
            err_msg=$(jq -r '.error.message // empty' "$tmp_dir/resp.json" 2>/dev/null || true)
            if [[ -z $err_msg ]]; then err_msg=$(head -c 500 "$tmp_dir/resp.json"); fi
        fi
        if [[ -z $err_msg && -s $tmp_dir/curl.err ]]; then err_msg=$(cat "$tmp_dir/curl.err"); fi
        error "DeepSeek API request failed (HTTP $http_code, curl exit $curl_rc): ${err_msg:-no response body}"
        rm -rf -- "$tmp_dir"
        return 1
    done
}
