#!/usr/bin/env bash
# Session JSONL persistence and per-turn file-edit undo snapshots.
set -euo pipefail

session_init() {
    local root="$SHERMIT_WORKSPACE/.agent"
    SESSION_ROOT="$root/sessions"
    mkdir -p "$SESSION_ROOT"
    if [[ ! -f $root/.gitignore ]]; then
        printf '*\n' > "$root/.gitignore"
    fi
    UNDO_ROOT="$root/undo"
    mkdir -p "$UNDO_ROOT"
    UNDO_CURRENT_DIR=""
    UNDO_SEQ=0

    local current_file="$SESSION_ROOT/CURRENT"
    if (( ${OPT_CONTINUE:-0} == 1 )) && [[ -f $current_file ]]; then
        local sid
        sid=$(cat "$current_file")
        if [[ -n $sid && -f "$SESSION_ROOT/$sid/session.jsonl" ]]; then
            SESSION_ID=$sid
            SESSION_DIR="$SESSION_ROOT/$sid"
            SESSION_FILE="$SESSION_DIR/session.jsonl"
            return 0
        fi
    fi
    session_new
}

session_new() {
    local base sid n=0
    base=$(date +%Y%m%d-%H%M%S)-$$
    sid=$base
    while [[ -e $SESSION_ROOT/$sid ]]; do
        n=$((n + 1))
        sid="${base}-$n"
    done
    SESSION_ID=$sid
    SESSION_DIR="$SESSION_ROOT/$sid"
    mkdir -p "$SESSION_DIR"
    : > "$SESSION_DIR/session.jsonl"
    SESSION_FILE="$SESSION_DIR/session.jsonl"
    printf '%s\n' "$sid" > "$SESSION_ROOT/CURRENT"
    UNDO_CURRENT_DIR=""
    UNDO_SEQ=0
}

session_add_user() {
    jq -cn --arg c "$1" '{role:"user", content:$c}' >> "$SESSION_FILE"
}

# Append an assistant message from a full API message object, keeping only
# fields needed for replay and tool pairing.
session_add_assistant() {
    local msg=$1
    jq -c '
        {role:"assistant", content: (if (.content | type) == "string" then .content else "" end)}
        + (if ((.tool_calls | type) == "array" and (.tool_calls | length) > 0) then {tool_calls: .tool_calls} else {} end)
        + (if ((.reasoning_content // "") != "") then {reasoning_content: .reasoning_content} else {} end)
    ' <<<"$msg" >> "$SESSION_FILE"
}

session_add_tool() {
    local tc_id=$1 content=$2
    jq -cn --arg id "$tc_id" --arg c "$content" '{role:"tool", tool_call_id:$id, content:$c}' >> "$SESSION_FILE"
}

# Reset lazy undo tracking for a new user turn.
undo_reset_turn() {
    UNDO_CURRENT_DIR=""
    UNDO_SEQ=0
}

# Back up a file before write/edit (if it already exists) into the current turn.
undo_snapshot() {
    local abs_path=$1
    local root=${UNDO_ROOT:-"$SHERMIT_WORKSPACE/.agent/undo"}
    mkdir -p "$root"
    if [[ -z ${UNDO_CURRENT_DIR:-} ]]; then
        UNDO_CURRENT_DIR=$(mktemp -d "$root/turn-XXXXXX")
    fi
    UNDO_SEQ=$((UNDO_SEQ + 1))
    local existed=0
    if [[ -f $abs_path ]]; then
        cp -p -- "$abs_path" "$UNDO_CURRENT_DIR/$UNDO_SEQ"
        existed=1
    fi
    printf '%s\t%s\t%s\n' "$UNDO_SEQ" "$existed" "$abs_path" >> "$UNDO_CURRENT_DIR/manifest"
}

# Restore the most recent turn snapshot. Prints human-readable summary.
undo_restore() {
    local root=${UNDO_ROOT:-"$SHERMIT_WORKSPACE/.agent/undo"}
    local latest=''
    if [[ -d $root ]]; then
        latest=$(find "$root" -maxdepth 1 -mindepth 1 -type d -name 'turn-*' -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 1 | cut -d' ' -f2-)
    fi
    if [[ -z $latest || ! -f $latest/manifest ]]; then
        printf 'Nothing to undo.\n'
        return 0
    fi
    local -a lines=()
    mapfile -t lines < "$latest/manifest"
    local idx existed p k restored=0
    for (( k=${#lines[@]} - 1; k>=0; k=k-1 )); do
        idx=''; existed=''; p=''
        IFS=$'\t' read -r idx existed p <<<"${lines[k]}"
        [[ -n $p ]] || continue
        if [[ $existed == 1 ]]; then
            cp -p -- "$latest/$idx" "$p"
        else
            rm -f -- "$p"
        fi
        restored=$((restored + 1))
    done
    rm -rf -- "$latest"
    printf 'Restored %d file change(s).\n' "$restored"
}
