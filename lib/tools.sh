#!/usr/bin/env bash
# Built-in tool schemas and implementations (workspace-confined, non-fatal errors).
set -euo pipefail

TOOLS_JSON=$(cat <<'EOF'
[
  {
    "type": "function",
    "function": {
      "name": "read_file",
      "description": "Read a text file relative to the workspace root. Output has 'N|' line prefixes.",
      "parameters": {
        "type": "object",
        "properties": {
          "path": {"type": "string", "description": "file path"},
          "offset": {"type": "integer", "description": "1-based first line (default 1)"},
          "limit": {"type": "integer", "description": "max lines to read (default 2000, max 2000)"}
        },
        "required": ["path"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "list_dir",
      "description": "List files and directories under a workspace path (skips .git).",
      "parameters": {
        "type": "object",
        "properties": {
          "path": {"type": "string", "description": "directory path (default '.')"},
          "depth": {"type": "integer", "description": "max depth (default 2, max 6)"}
        },
        "required": []
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "write_file",
      "description": "Create or overwrite a whole text file; creates parent directories.",
      "parameters": {
        "type": "object",
        "properties": {
          "path": {"type": "string", "description": "file path"},
          "content": {"type": "string", "description": "complete file content"}
        },
        "required": ["path", "content"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "edit_file",
      "description": "Exact literal string replacement in a file. old_string must be unique unless replace_all is true.",
      "parameters": {
        "type": "object",
        "properties": {
          "path": {"type": "string", "description": "file path"},
          "old_string": {"type": "string", "description": "exact text to find"},
          "new_string": {"type": "string", "description": "replacement text"},
          "replace_all": {"type": "boolean", "description": "replace all occurrences (default false)"}
        },
        "required": ["path", "old_string", "new_string"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "run_shell",
      "description": "Run a non-interactive shell command in the workspace root. Merges stdout and stderr.",
      "parameters": {
        "type": "object",
        "properties": {
          "cmd": {"type": "string", "description": "shell command to run with bash -c"},
          "timeout_s": {"type": "integer", "description": "timeout in seconds (default 60, max 600)"}
        },
        "required": ["cmd"]
      }
    }
  }
]
EOF
)

# Resolve a workspace-relative path safely. Sets WS_RESOLVED and WS_ERR.
_ws_resolve() {
    local rel=$1 base target
    WS_ERR=''
    if [[ -z $rel ]]; then
        WS_ERR="empty path"
        return 1
    fi
    base=$(realpath -m -- "$SHERMIT_WORKSPACE")
    if [[ $rel == /* ]]; then
        target=$(realpath -m -- "$rel")
    else
        target=$(realpath -m -- "$base/$rel")
    fi
    if [[ $target != "$base" && $target != "$base/"* ]]; then
        WS_ERR="path escapes workspace: $rel"
        return 1
    fi
    if [[ $target == "$base/.agent" || $target == "$base/.agent/"* ]]; then
        WS_ERR="refusing to touch internal .agent directory"
        return 1
    fi
    WS_RESOLVED=$target
    return 0
}

# Truncate tool output to ~16 KiB (head 4 KiB + marker + tail 8 KiB). Sets TRUNC_OUT.
truncate_tool_output() {
    local LC_ALL=C
    local s=$1
    local n=${#s}
    if (( n <= 16384 )); then
        TRUNC_OUT=$s
        return 0
    fi
    local omitted=$((n - 4096 - 8192))
    TRUNC_OUT="${s:0:4096}"$'\n...[truncated '"$omitted"$' bytes]...\n'"${s: -8192}"
}

tool_read_file() {
    local args=$1 path offset limit
    _jq_raw_str '.path // empty' "$args" || return 1
    path=$REPLY
    offset=$(jq -r '.offset // 1' <<<"$args")
    limit=$(jq -r '.limit // 2000' <<<"$args")
    [[ $offset =~ ^[0-9]+$ ]] || offset=1
    [[ $limit =~ ^[0-9]+$ ]] || limit=2000
    if (( offset < 1 )); then offset=1; fi
    if (( limit < 1 )); then limit=1; fi
    if (( limit > 2000 )); then limit=2000; fi

    if ! _ws_resolve "$path"; then printf '%s\n' "$WS_ERR"; return 1; fi
    local abs=$WS_RESOLVED
    if [[ ! -f $abs ]]; then printf 'file not found: %s\n' "$path"; return 1; fi

    local -a lines=()
    mapfile -t lines < "$abs"
    local total=${#lines[@]}
    local from=$((offset - 1)) end last
    if (( from >= total )); then
        printf '%s · lines 0-0 of %d (offset past end of file)\n' "$path" "$total"
        return 0
    fi
    end=$((from + limit))
    if (( end > total )); then end=$total; fi
    last=$end
    printf '%s · lines %d-%d of %d\n' "$path" "$offset" "$last" "$total"
    local k
    for (( k=from; k<end; k=k+1 )); do
        printf '%d|%s\n' "$((k + 1))" "${lines[k]}"
    done
    return 0
}

tool_list_dir() {
    local args=$1 path depth
    path='.'
    if _jq_raw_str '.path // "."' "$args" && [[ -n $REPLY ]]; then path=$REPLY; fi
    depth=$(jq -r '.depth // 2' <<<"$args")
    [[ $depth =~ ^[0-9]+$ ]] || depth=2
    if (( depth < 1 )); then depth=1; fi
    if (( depth > 6 )); then depth=6; fi

    if ! _ws_resolve "$path"; then printf '%s\n' "$WS_ERR"; return 1; fi
    if [[ ! -d $WS_RESOLVED ]]; then printf 'directory not found: %s\n' "$path"; return 1; fi

    printf '%s (depth %d):\n' "$path" "$depth"
    (
        cd "$WS_RESOLVED" && find . -maxdepth "$depth" -mindepth 1 -name .git -prune -o -name .agent -prune -o -print 2>/dev/null | sort | head -n 200 | while IFS= read -r p; do
            if [[ -d $p ]]; then printf '%s/\n' "${p#./}"; else printf '%s\n' "${p#./}"; fi
        done
    )
    return 0
}

tool_write_file() {
    local args=$1 path content
    _jq_raw_str '.path // empty' "$args" || return 1; path=$REPLY
    _jq_raw_str '.content // ""' "$args" || return 1; content=$REPLY
    if ! _ws_resolve "$path"; then printf '%s\n' "$WS_ERR"; return 1; fi
    local abs=$WS_RESOLVED
    if declare -F undo_snapshot >/dev/null 2>&1; then undo_snapshot "$abs"; fi
    mkdir -p -- "$(dirname -- "$abs")"
    printf '%s' "$content" > "$abs" || { printf 'failed to write %s\n' "$path"; return 1; }
    printf 'wrote %s (%d bytes)\n' "$path" "$(wc -c < "$abs")"
    return 0
}

tool_edit_file() {
    local args=$1 path old new replace_all
    _jq_raw_str '.path // empty' "$args" || return 1; path=$REPLY
    _jq_raw_str '.old_string // ""' "$args" || return 1; old=$REPLY
    _jq_raw_str '.new_string // ""' "$args" || return 1; new=$REPLY
    replace_all=$(jq -r '.replace_all // false' <<<"$args")
    if ! _ws_resolve "$path"; then printf '%s\n' "$WS_ERR"; return 1; fi
    local abs=$WS_RESOLVED
    if [[ ! -f $abs ]]; then printf 'file not found: %s\n' "$path"; return 1; fi
    if [[ -z $old ]]; then printf 'old_string must not be empty\n'; return 1; fi

    # Preserve exact bytes including trailing newlines (sentinel prevents $() stripping).
    local content raw
    raw=$(cat -- "$abs"; printf '\001')
    content=${raw%$'\001'}

    # Count literal occurrences (no glob or regex interpretation of old_string).
    local count=0 rest=$content before out='' replaced=0
    while [[ $rest == *"$old"* ]]; do
        before=${rest%%"$old"*}
        rest=${rest#*"$old"}
        count=$((count + 1))
    done
    if (( count == 0 )); then
        printf 'old_string not found in %s\n' "$path"
        return 1
    fi
    if (( count > 1 )) && [[ $replace_all != true ]]; then
        printf 'old_string matches %d times in %s; provide more context or set replace_all=true\n' "$count" "$path"
        return 1
    fi

    rest=$content
    while [[ $rest == *"$old"* ]]; do
        before=${rest%%"$old"*}
        out+="${before}${new}"
        rest=${rest#*"$old"}
        replaced=$((replaced + 1))
        if [[ $replace_all != true ]]; then break; fi
    done
    out+=$rest

    if declare -F undo_snapshot >/dev/null 2>&1; then undo_snapshot "$abs"; fi
    printf '%s' "$out" > "$abs"
    printf 'edited %s (replaced %d occurrence(s))\n' "$path" "$replaced"
    return 0
}

tool_run_shell() {
    local args=$1 cmd timeout_s
    _jq_raw_str '.cmd // empty' "$args" || return 1; cmd=$REPLY
    timeout_s=$(jq -r '.timeout_s // 60' <<<"$args")
    [[ $timeout_s =~ ^[0-9]+$ ]] || timeout_s=60
    if (( timeout_s < 1 )); then timeout_s=1; fi
    if (( timeout_s > 600 )); then timeout_s=600; fi
    if [[ -z $cmd ]]; then printf 'empty command\n'; return 1; fi

    local out rc=0
    if out=$( (cd "$SHERMIT_WORKSPACE" && timeout -k 5 "$timeout_s" bash -c "$cmd" </dev/null 2>&1) ); then
        rc=0
    else
        rc=$?
    fi
    # Strip CR and ANSI SGR/control sequences; truncate uniformly below.
    out=$(sed $'s/\r//g; s/\033\\[[0-9;]*[a-zA-Z]//g' <<<"$out")
    printf '%s' "$out"
    if [[ $rc -eq 124 ]]; then
        printf '\n(timed out after %ss)' "$timeout_s"
    fi
    return "$rc"
}

# Execute a tool by name and args JSON. Result string is placed in EXEC_RESULT.
# Never fails the agent loop: tool errors become tool result text with [exit=N].
execute_tool() {
    local name=$1 args=$2
    local out='' rc=0
    EXEC_RESULT=''
    if ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$args"; then
        EXEC_RESULT='[invalid tool arguments: expected a JSON object]'
        return 0
    fi
    case $name in
        read_file)
            if out=$(tool_read_file "$args"); then rc=0; else rc=$?; fi ;;
        list_dir)
            if out=$(tool_list_dir "$args"); then rc=0; else rc=$?; fi ;;
        write_file)
            if out=$(tool_write_file "$args"); then rc=0; else rc=$?; fi ;;
        edit_file)
            if out=$(tool_edit_file "$args"); then rc=0; else rc=$?; fi ;;
        run_shell)
            if out=$(tool_run_shell "$args"); then rc=0; else rc=$?; fi ;;
        *)
            EXEC_RESULT="[unknown tool: $name]"
            return 0
            ;;
    esac
    truncate_tool_output "$out"
    out=$TRUNC_OUT
    if (( rc != 0 )); then
        EXEC_RESULT="[exit=$rc]"$'\n'"$out"
    else
        EXEC_RESULT=$out
    fi
    return 0
}
