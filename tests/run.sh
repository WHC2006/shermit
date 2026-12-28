#!/usr/bin/env bash
# Self-tests for shermit (no real DeepSeek API key required; curl is faked).
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# Isolated environment for unit tests.
export SHERMIT_CONFIG_FILE="$TMP/no-such.conf"
export HOME="$TMP/home"
mkdir -p "$HOME"
unset DEEPSEEK_API_KEY

source "$ROOT/lib/common.sh"
source "$ROOT/lib/config.sh"
source "$ROOT/lib/cli.sh"
source "$ROOT/lib/prompt.sh"
source "$ROOT/lib/tools.sh"
source "$ROOT/lib/approval.sh"
source "$ROOT/lib/session.sh"
source "$ROOT/lib/llm.sh"
source "$ROOT/lib/markdown.sh"
source "$ROOT/lib/agent.sh"
source "$ROOT/lib/repl.sh"

# --- 1. Config parsing & precedence ---
cat > "$TMP/conf" <<'EOF'
# comment
Model = "deepseek-v4-pro"   # inline comment
ApiBase = https://api.deepseek.com/v1/
Approval = ask
MaxSteps = 12
Thinking = yes
Markdown = false
UnknownKey = ignored
EOF
SHERMIT_MODEL=
config_load_file "$TMP/conf"
[[ $SHERMIT_MODEL == deepseek-v4-pro ]] || fail "config quoted model"
[[ $SHERMIT_API_BASE == https://api.deepseek.com/v1 ]] || fail "config trailing slash trim"
[[ $SHERMIT_THINKING == 1 && $SHERMIT_MARKDOWN == 0 ]] || fail "config bool conversion"
pass "config parser"

# Malicious config must not be executed (not sourced).
cat > "$TMP/evil.conf" <<EOF
ApiKey = x\`touch $TMP/pwned.conf\`
EOF
config_load_file "$TMP/evil.conf"
[[ ! -e $TMP/pwned.conf ]] || fail "config file was executed!"
pass "config not executed"

# '#' inside keys/values is preserved unless separated by whitespace (inline comment).
cat > "$TMP/hash.conf" <<'EOF'
ApiKey = abc#def
ApiBase = "https://example.com/#frag" # comment after quoted value
Model = foo-model # trailing inline comment
EOF
config_load_file "$TMP/hash.conf"
[[ $SHERMIT_API_KEY == 'abc#def' ]] || fail "unquoted # in ApiKey was truncated: $SHERMIT_API_KEY"
[[ $SHERMIT_API_BASE == 'https://example.com/#frag' ]] || fail "quoted # in ApiBase lost: $SHERMIT_API_BASE"
[[ $SHERMIT_MODEL == foo-model ]] || fail "unquoted inline comment not stripped: $SHERMIT_MODEL"
pass "config '#' value handling"

# Precedence: defaults < file < env < CLI.
DEEPSEEK_API_KEY=env-key SHERMIT_MODEL=env-model bash -c '
    set -euo pipefail
    export SHERMIT_CONFIG_FILE="'$TMP'/conf"
    source "'$ROOT'/lib/common.sh"
    source "'$ROOT'/lib/config.sh"
    source "'$ROOT'/lib/cli.sh"
    config_load_file
    config_apply_env
    [[ $SHERMIT_MODEL == env-model ]] || { echo "env should override file" >&2; exit 1; }
    [[ $SHERMIT_API_KEY == env-key ]] || { echo "DEEPSEEK_API_KEY should apply" >&2; exit 1; }
    parse_args -m cli-model -p "hello world"
    [[ $SHERMIT_MODEL == cli-model ]] || { echo "CLI should override env" >&2; exit 1; }
' || fail "config precedence"
pass "config precedence"

# --- 2. CLI parsing ---
config_defaults
parse_args -p "do task" -A yolo -c -n 5 --model=custom-model extra words
[[ $PROMPT_TEXT == "do task extra words" ]] || fail "prompt join: $PROMPT_TEXT"
[[ $SHERMIT_APPROVAL == yolo && $OPT_CONTINUE == 1 && $SHERMIT_MAX_STEPS == 5 ]] || fail "parse_args flags"
[[ $SHERMIT_MODEL == custom-model ]] || fail "parse_args --opt=value"
config_defaults
parse_args -- --not-a-flag hi
[[ $PROMPT_TEXT == "--not-a-flag hi" ]] || fail "-- separator"
if ( parse_args --bogus >/dev/null 2>&1 ); then fail "unknown flag should die"; fi
if ( parse_args -m >/dev/null 2>&1 ); then fail "missing value should die"; fi
pass "parse_args"

# --- 3. Workspace tools ---
WS="$TMP/ws"
mkdir -p "$WS"
SHERMIT_WORKSPACE=$WS
OPT_CONTINUE=0
session_init

out=$(tool_write_file '{"path":"a.txt","content":"line1\nline2\n"}')
[[ $(cat "$WS/a.txt") == $'line1\nline2' ]] || fail "write_file content"
[[ $(tail -c 1 "$WS/a.txt" | wc -l) == 1 ]] || fail "write_file trailing newline lost"

rd=$(tool_read_file '{"path":"a.txt","offset":2,"limit":1}')
[[ $rd == *'a.txt · lines 2-2 of 2'* && $rd == *'2|line2'* ]] || fail "read_file offset/limit: $rd"
pass "write_file & read_file"

# Path escape guard.
if tool_read_file '{"path":"../outside"}' >/dev/null 2>&1; then fail "path escape allowed"; fi
if tool_write_file '{"path":".agent/sessions/evil","content":"x"}' >/dev/null 2>&1; then fail ".agent write allowed"; fi
pass "workspace path guard"

# edit_file literal matching, trailing newlines, '&' safety, uniqueness.
printf 'a & b\na & b\nc & d\n' > "$WS/b.txt"
if tool_edit_file '{"path":"b.txt","old_string":"a & b","new_string":"x"}' >/dev/null; then
    fail "non-unique edit_file should fail"
fi
tool_edit_file '{"path":"b.txt","old_string":"c & d","new_string":"& replaced"}' >/dev/null || fail "unique edit failed"
[[ $(cat "$WS/b.txt") == $'a & b\na & b\n& replaced' ]] || fail "literal & replacement wrong: $(cat "$WS/b.txt")"
# multi-match replace_all with literal '&' in new_string
printf 'foo foo' > "$WS/c.txt"
tool_edit_file '{"path":"c.txt","old_string":"foo","new_string":"a&b","replace_all":true}' >/dev/null
[[ $(cat "$WS/c.txt") == 'a&b a&b' ]] || fail "replace_all literal &: $(cat "$WS/c.txt")"
# trailing newline preserved after edit
[[ $(tail -c 1 "$WS/b.txt" | wc -l) == 1 ]] || fail "edit_file lost trailing newline"
pass "edit_file exact literal replace"

# list_dir skips .git
mkdir -p "$WS/.git" "$WS/sub"
: > "$WS/.git/config"
: > "$WS/sub/f.txt"
ld=$(tool_list_dir '{"path":".","depth":3}')
[[ $ld != *'.git'* ]] || fail "list_dir included .git"
[[ $ld == *'sub/'* && $ld == *'sub/f.txt'* ]] || fail "list_dir entries"
pass "list_dir"

# run_shell exit code and stderr merge via execute_tool
execute_tool run_shell '{"cmd":"echo out; echo err >&2; exit 3"}'
[[ $EXEC_RESULT == '[exit=3]'*'out'*'err' ]] || fail "run_shell result: $EXEC_RESULT"
pass "run_shell exit code and stderr"

# Output truncation budget.
big=$(printf 'x%.0s' {1..30000})
truncate_tool_output "$big"
[[ $TRUNC_OUT == *'[truncated '* && ${#TRUNC_OUT} -lt 20000 ]] || fail "truncate_tool_output"
pass "output truncation"

# --- 4. Approval modes ---
SHERMIT_APPROVAL=auto
is_safe_readonly_shell 'git status' || fail "git status should be safe"
is_safe_readonly_shell 'ls -la' || fail "ls should be safe"
is_safe_readonly_shell 'ls; touch bad' && fail "metachar ; should be unsafe"
is_safe_readonly_shell 'cat a | sh' && fail "pipe should be unsafe"
is_safe_readonly_shell 'git push' && fail "git push should be unsafe"

# auto mode blocks non-whitelisted shell with EOF stdin.
SHERMIT_APPROVAL=auto
if approval_check run_shell '{"cmd":"touch nope.txt"}' < /dev/null; then
    fail "auto should deny non-whitelisted command on EOF stdin"
fi
[[ ! -e $WS/nope.txt ]] || fail "denied command executed"
# yolo approves everything
SHERMIT_APPROVAL=yolo
approval_check run_shell '{"cmd":"touch nope.txt"}' || fail "yolo should approve"
# READ never asks
SHERMIT_APPROVAL=ask
approval_check read_file '{"path":"a.txt"}' || fail "READ should never ask"
pass "approval rules"
# Non-tty confirm_ask with < /dev/null must return immediately without touching /dev/tty.
if timeout 2 bash -c 'source "'"$ROOT"'/lib/common.sh"; confirm_ask test < /dev/null'; then
    fail "confirm_ask with </dev/null should deny"
fi
# Silent pipe (writer open but silent) times out via SHERMIT_CONFIRM_TIMEOUT instead of hanging.
if SHERMIT_CONFIRM_TIMEOUT=1 timeout 3 bash -c 'source "'"$ROOT"'/lib/common.sh"; { sleep 2; } | confirm_ask pipe-test'; then
    fail "confirm_ask on silent pipe should time out with deny"
fi
pass "confirm_ask non-tty EOF and pipe timeout"

# --- 5. Session & undo ---
session_new
undo_reset_turn
printf 'original\n' > "$WS/keep.txt"
# Simulate an agent turn editing keep.txt and creating new.txt
tool_write_file '{"path":"keep.txt","content":"changed"}' >/dev/null
tool_write_file '{"path":"new.txt","content":"new"}' >/dev/null
[[ $(cat "$WS/keep.txt") == changed && -f $WS/new.txt ]] || fail "pre-undo state"
res=$(undo_restore)
[[ $(cat "$WS/keep.txt") == original && ! -e $WS/new.txt ]] || fail "undo_restore failed"
[[ $res == 'Restored 2 file change(s).' ]] || fail "undo message: $res"
pass "undo snapshot & restore"

# --- 6. End-to-end subprocess tests with fake curl ---
FAKE_BIN="$TMP/bin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/fake-curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
state=${FAKE_STATE_DIR:?}
mkdir -p "$state"
out='' req=''
args=("$@")
for ((i=0; i<${#args[@]}; i++)); do
    case "${args[i]}" in
        -o) out=${args[i+1]} ;;
        --data-binary) v=${args[i+1]}; [[ $v == @* ]] && req=${v#@} ;;
    esac
done
n=$(cat "$state/count" 2>/dev/null || echo 0)
n=$((n + 1))
printf '%s\n' "$n" > "$state/count"
[[ -n $req ]] && cp "$req" "$state/req_$n.json"

mode=${FAKE_MODE:-twoturn}
case $mode in
    twoturn)
        if (( n == 1 )); then
            body='{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"write_file","arguments":"{\"path\":\"out.txt\",\"content\":\"hello agent\\n\"}"}},{"id":"c2","type":"function","function":{"name":"run_shell","arguments":"{\"cmd\":\"echo shell-ok\"}"}}]}}]}'
        else
            body='{"choices":[{"message":{"role":"assistant","content":"Done **bold**"}}]}'
        fi
        ;;
    forever_tool)
        tc=$(jq -r '.tool_choice // "auto"' "$req")
        if [[ $tc == none ]]; then
            body='{"choices":[{"message":{"role":"assistant","content":"budget summary"}}]}'
        else
            body=$(jq -cn --arg id "call_$n" '{choices:[{message:{role:"assistant",content:null,tool_calls:[{id:$id,type:"function",function:{name:"run_shell",arguments:"{\"cmd\":\"echo loop\"}"}}]}}]}')
        fi
        ;;
    dangerous)
        if (( n == 1 )); then
            body='{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"run_shell","arguments":"{\"cmd\":\"touch pwned\"}"}}]}}]}'
        else
            body='{"choices":[{"message":{"role":"assistant","content":"finished"}}]}'
        fi
        ;;
    api_error)
        body='{"error":{"message":"Invalid API key"}}'
        printf '%s' "$body" > "$out"
        printf '401'
        exit 0
        ;;
esac
if [[ -n $out ]]; then printf '%s' "$body" > "$out"; else printf '%s' "$body"; fi
printf '200'
EOF
chmod +x "$FAKE_BIN/fake-curl"

run_agent() {
    local st=$1 ws=$2 mode=$3; shift 3
    FAKE_STATE_DIR="$st" FAKE_MODE="$mode" \
    SHERMIT_CURL="$FAKE_BIN/fake-curl" \
    SHERMIT_CONFIG_FILE=/nonexistent \
    DEEPSEEK_API_KEY=test-key \
    "$ROOT/shermit" -w "$ws" "$@"
}

# 6a. Headless multi-tool loop.
W1="$TMP/ws1"; mkdir -p "$W1"; S1="$TMP/state1"
out=$(run_agent "$S1" "$W1" twoturn -p "create file" 2>"$TMP/err1")
[[ $out == 'Done **bold**' ]] || fail "headless stdout: $out"
[[ $(cat "$W1/out.txt") == 'hello agent' ]] || fail "agent write_file tool result missing"
sf=$(echo "$W1/.agent/sessions"/*/session.jsonl)
[[ $(jq -s 'map(select(.role == "tool")) | length' "$sf") == 2 ]] || fail "expected 2 tool results in jsonl"
# Check tool_call_id pairing via jq
jq -se '
    (map(select(.role == "assistant" and (.tool_calls | length > 0))) | .[0].tool_calls | map(.id) | sort) as $ids
    | (map(select(.role == "tool") | .tool_call_id) | sort) as $res
    | ($ids == $res)
' "$sf" | grep -q true || fail "tool_call_id pairing mismatch"
pass "headless agent loop (mock curl) + tool pairing"

# 6b. Session continuation with -c: prior messages present in next request.
run_agent "$TMP/state2" "$W1" twoturn -p "first turn" >/dev/null 2>&1
run_agent "$TMP/state2" "$W1" twoturn -c -p "second turn" >/dev/null 2>&1
# In state2, second run calls 3 and 4; req_3.json should contain "first turn" history.
jq -e '[.messages[] | select(.role == "user" and (.content | contains("first turn")))] | length >= 1' "$TMP/state2/req_3.json" >/dev/null \
    || fail "-c did not carry previous session history"
pass "session persistence with -c"

# 6c. Step budget exhaustion triggers final tool_choice=none pass.
W3="$TMP/ws3"; mkdir -p "$W3"
out=$(run_agent "$TMP/state3" "$W3" forever_tool -n 3 -p "loop forever" 2>"$TMP/err3")
[[ $out == 'budget summary' ]] || fail "final pass output: $out"
jq -e '.tool_choice == "none"' "$TMP/state3/req_3.json" >/dev/null || fail "step 3 should use tool_choice none"
pass "max-steps final pass"

# 6d. Dangerous command blocked in auto without stdin, runs in yolo.
W4="$TMP/ws4"; mkdir -p "$W4"
run_agent "$TMP/state4" "$W4" dangerous -A auto -p "touch" </dev/null >/dev/null 2>&1
[[ ! -e $W4/pwned ]] || fail "non-whitelisted command ran in auto with EOF"
run_agent "$TMP/state5" "$W4" dangerous -A yolo -p "touch" </dev/null >/dev/null 2>&1
[[ -e $W4/pwned ]] || fail "yolo should have run command"
rm -f "$W4/pwned"
# Default approval mode is yolo: non-whitelisted shell runs without any prompt.
config_load_file
[[ $SHERMIT_APPROVAL == yolo ]] || fail "default approval should be yolo"
run_agent "$TMP/state5b" "$W4" dangerous -p "touch" </dev/null >/dev/null 2>&1
[[ -e $W4/pwned ]] || fail "default yolo mode should auto-execute non-whitelisted commands"
pass "approval enforcement and default auto-allow end-to-end"

# 6e. API 401 error surfaces cleanly and exits non-zero.
if run_agent "$TMP/state6" "$W1" api_error -p "x" >/dev/null 2>"$TMP/err6"; then
    fail "API 401 should exit non-zero"
fi
grep -q 'Invalid API key' "$TMP/err6" || fail "401 error message not surfaced"
pass "API error handling"

# 6f. REPL slash commands + Markdown rendering + /undo.
W5="$TMP/ws5"; mkdir -p "$W5"
# First create a file via headless turn, then run REPL and undo it.
run_agent "$TMP/state7" "$W5" twoturn -p "make out.txt" >/dev/null 2>&1
[[ -f $W5/out.txt ]] || fail "setup out.txt"
printf 'out.txt was modified\n' > "$W5/out.txt"
# Re-run write to create snapshot over modified file, then undo via REPL in same process is tricky across processes;
# test REPL markdown rendering and slash commands directly:
out=$(printf '/status\n/model deepseek-v4-pro\n/model\nhello\n/exit\n' | run_agent "$TMP/state8" "$W5" twoturn 2>"$TMP/err8")
[[ $out == *'deepseek-v4-pro'* ]] || fail "REPL /model switch"
printf '%s' "$out" | grep -q $'\033\[1mbold\033\[22m' || fail "REPL markdown bold ANSI missing"
out_plain=$(printf 'hello\n/exit\n' | run_agent "$TMP/state9" "$W5" twoturn --no-md 2>/dev/null)
[[ $out_plain == *'Done **bold**'* ]] || fail "REPL --no-md raw output"
pass "REPL slash commands and Markdown rendering"

# --- 7. Install into temp HOME via --user ---
FAKE_HOME="$TMP/fakehome"
mkdir -p "$FAKE_HOME"
HOME="$FAKE_HOME" "$ROOT/install.sh" --user > "$TMP/install.log"
[[ -x "$FAKE_HOME/.local/bin/shermit" ]] || fail "installed shermit missing"
[[ -L "$FAKE_HOME/.local/bin/shermit" ]] || fail "shermit should be a symlink"
[[ -L "$FAKE_HOME/.local/bin/bashidown" ]] || fail "bashidown symlink missing"
# Run through symlink (tests readlink -f resolution into share tree).
[[ "$(printf '# Hi\n' | "$FAKE_HOME/.local/bin/bashidown")" == *$'\033[1;96mHi\033[0m'* ]] || fail "installed bashidown render"
[[ "$("$FAKE_HOME/.local/bin/shermit" -V)" == "shermit v$SHERMIT_VERSION" ]] || fail "installed shermit -V"
HOME="$FAKE_HOME" "$ROOT/install.sh" --user --uninstall > "$TMP/uninstall.log"
[[ ! -e $FAKE_HOME/.local/share/shermit ]] || fail "uninstall left share dir"
pass "install.sh --user and --uninstall"

printf 'All agent tests passed.\n'
