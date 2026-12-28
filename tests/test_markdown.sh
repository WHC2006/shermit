#!/usr/bin/env bash
# Self-tests for lib/markdown.sh and the bashidown CLI (pure Bash, no deps required).
# Optionally cross-checks against the C sashidown oracle when its source tree is
# available (SASHIDOWN_SRC_DIR=/path/to/sashidown, auto-detected for local dev).
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
source "$ROOT/lib/common.sh"
source "$ROOT/lib/markdown.sh"

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

assert_has() { # name input theme needle
    local name=$1 mode=$2 md=$3 needle=$4
    md_render_to_var "$mode" "$md"
    [[ $MD_OUT == *"$needle"* ]] || fail "$name: expected substring missing (got: ${MD_OUT:0:200})"
    pass "$name"
}

assert_flat() { # name input theme absent_needle (also requires md itself preserved)
    local name=$1 mode=$2 md=$3 absent=$4
    md_render_to_var "$mode" "$md"
    [[ $MD_OUT != *"$absent"* ]] || fail "$name: rendered markup that should stay literal"
    [[ $MD_OUT == *"$md"* ]] || fail "$name: source text not preserved"
    pass "$name"
}

assert_eq_out() { # name mode input expected
    local name=$1 mode=$2 md=$3 expected=$4
    md_render_to_var "$mode" "$md"
    [[ $MD_OUT == "$expected" ]] || fail "$name: mismatch; got $(printf '%q' "$MD_OUT") expected $(printf '%q' "$expected")"
    pass "$name"
}

# --- test_ansi.c cases (color theme) ---
assert_has ansi_heading_color color '# Title' $'\033[1;96m'
assert_has ansi_heading_text  color '# Title' 'Title'
assert_has ansi_h2_color      color '## Sub' $'\033[1;94m'
assert_has ansi_bold          color 'Hello **bold** text' $'\033[1m'
assert_has ansi_bold_text     color 'Hello **bold** text' 'bold'
assert_has ansi_italic_color  color 'Hello *italic* text' $'\033[3;33m'
assert_has ansi_code_color    color 'Use `code` here' $'\033[1;36m'
assert_has ansi_ul_color      color '- item one' $'\033[93m• '
assert_has ansi_ol_color      color '1. first' $'\033[93m'
assert_has ansi_bq_color      color '> quote' $'\033[2;35m│ '
assert_has ansi_link_color    color '[a](http://x.com)' $'\033[4;94m'
assert_has ansi_latex_color   color 'Formula $E=mc^2$ here' $'\033[95m'
assert_has ansi_fence_color   color $'```\nline1\n```' $'\033[32m'
assert_has ansi_chinese       color '# 中文标题' '中文标题'
assert_has ansi_codeblock     color $'```\nline1\nline2\n```' '  line1'
assert_has ansi_table_header  color $'| A | B |\n| --- | --- |\n| 1 | 2 |\n' 'A'
assert_has ansi_table_body    color $'| A | B |\n| --- | --- |\n| 1 | 2 |\n' '1'
assert_has ansi_table_loose   color $'Name | Age\n--- | ---\nBob | 9\n' 'Bob'

# --- test_ansi.c cases (plain theme) ---
assert_has ansi_plain_heading plain '# Title' $'\033[1m'
assert_has ansi_plain_code    plain '`x`' $'\033[7m'
assert_has ansi_plain_bullet  plain '- item' '• '
assert_flat ansi_intraword_ident      plain 'see test_apply_patch.c now' $'\033[3m'
assert_flat ansi_intraword_double     plain 'snake_case_x and a__b__c' $'\033[1m'
assert_flat ansi_intraword_cjk        plain '中文_变量_名' $'\033[3m'
assert_flat ansi_trailing_underscore  plain 'foo_bar_ baz' $'\033[3m'
assert_has ansi_intraword_star_pairs  plain '2*3*4' $'\033[3m3\033[23m'
assert_has ansi_intraword_emph        plain '_it_ and **b**' 'it'

# --- Exact golden outputs verified against C oracle ---
assert_eq_out golden_heading color '# Title' $'\033[1;96mTitle\033[0m\n\n'
assert_eq_out golden_bold color 'Hello **bold**' $'Hello \033[1mbold\033[22m\n'
assert_eq_out golden_ul color $'- a\n- b' $'\033[93m• \033[0ma\n\033[93m• \033[0mb\n'
assert_eq_out golden_table color $'| A | B |\n| --- | --- |\n| 1 | 2 |' $'\033[1;96mA\033[0m\033[2m │ \033[0m\033[1;96mB\033[0m\n1\033[2m │ \033[0m2\n\n'
assert_eq_out empty_input color '' ''
assert_eq_out no_trailing_newline_para plain 'x' $'x\n'

# --- Intentional clean-quirk fixes over C ---
assert_eq_out clean_atx_closing color '## Title ##' $'\033[1;94mTitle\033[0m\n\n'
assert_eq_out clean_crlf color $'a\r\nb' $'a\nb\n'
assert_eq_out clean_link_same_line color $'[foo\nbar](u)' $'[foo\nbar](u)\n'

# --- bashidown CLI ---
cli_out=$("$ROOT/bashidown" "$ROOT/tests/fixtures/table.md")
[[ $cli_out == *'Alice'* ]] || fail "bashidown file arg"
pass "bashidown file arg"

cli_stdin=$(printf '# Hi\n' | "$ROOT/bashidown")
[[ $cli_stdin == *$'\033[1;96mHi\033[0m'* ]] || fail "bashidown stdin"
pass "bashidown stdin"

cli_plain=$(printf '# Hi\n' | "$ROOT/bashidown" --plain)
[[ $cli_plain == *$'\033[1mHi\033[0m'* ]] || fail "bashidown --plain"
pass "bashidown --plain"

if "$ROOT/bashidown" /nonexistent.md >/dev/null 2>&1; then
    fail "bashidown should fail on missing file"
fi
pass "bashidown missing file fails"

# --- Optional C oracle differential test ---
SASHIDOWN_SRC_DIR=${SASHIDOWN_SRC_DIR:-/home/whc/文档/tencentcloud/sashidown}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
ORACLE=""
if [[ -n ${SASHIDOWN_ORACLE:-} && -x ${SASHIDOWN_ORACLE:-} ]]; then
    ORACLE=$SASHIDOWN_ORACLE
elif [[ -d $SASHIDOWN_SRC_DIR/src && -f $SASHIDOWN_SRC_DIR/src/render_ansi.c ]] && command -v gcc >/dev/null 2>&1; then
    if gcc -std=c11 -O2 -I"$SASHIDOWN_SRC_DIR/include" -I"$SASHIDOWN_SRC_DIR/src" \
        "$SASHIDOWN_SRC_DIR"/src/*.c -o "$TMP/sashidown" 2>/dev/null; then
        ORACLE=$TMP/sashidown
    fi
fi

if [[ -n $ORACLE ]]; then
    for f in table.md rich.md; do
        for fmt in ansi ansi-plain; do
            exp=$("$ORACLE" --format=$fmt "$ROOT/tests/fixtures/$f")
            if [[ $fmt == ansi ]]; then
                got=$("$ROOT/bashidown" "$ROOT/tests/fixtures/$f")
            else
                got=$("$ROOT/bashidown" --plain "$ROOT/tests/fixtures/$f")
            fi
            [[ $got == "$exp" ]] || fail "oracle mismatch on $f ($fmt): $(diff <(printf '%s' "$exp" | cat -v) <(printf '%s' "$got" | cat -v) | head -10)"
        done
        pass "oracle byte-identical: $f (ansi & ansi-plain)"
    done
else
    echo "skip - C oracle not built (set SASHIDOWN_ORACLE or SASHIDOWN_SRC_DIR)"
fi

printf 'All markdown tests passed.\n'
