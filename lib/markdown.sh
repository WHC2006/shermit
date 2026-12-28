#!/usr/bin/env bash
# shellcheck disable=SC2034
# Pure-Bash port of sashidown's ANSI renderer (src/render_ansi.c and its deps).
# Sections mirror the original C files: ansi_style, block_scan, html_block,
# table_stats, block_classify_line and render_ansi.
#
# Public API:
#   markdown_render_ansi [text]        # renders to MD_OUT and prints to stdout
#   markdown_render_ansi_plain [text]  # plain (attribute-only) theme
#   md_render_to_var <color|plain> <text>  # sets global MD_OUT (no subshell)
# All output is accumulated in global MD_OUT (no per-fragment subshells).
set -euo pipefail

# ==============================================================================
# Section 1: ansi_style.c — theme tables
# ==============================================================================

md_theme_color() {
    MD_RESET=$'\033[0m'
    MD_H1=$'\033[1;96m'
    MD_H2=$'\033[1;94m'
    MD_H3=$'\033[1;92m'
    MD_H4=$'\033[1;95m'
    MD_H5=$'\033[1;93m'
    MD_H6=$'\033[1;91m'
    MD_H_END=$'\033[0m'
    MD_STRONG_ON=$'\033[1m'
    MD_STRONG_OFF=$'\033[22m'
    MD_EMPH_ON=$'\033[3;33m'
    MD_EMPH_OFF=$'\033[23;39m'
    MD_STRIKE_ON=$'\033[9m'
    MD_STRIKE_OFF=$'\033[29m'
    MD_CODE_ON=$'\033[1;36m'
    MD_CODE_OFF=$'\033[22;39m'
    MD_FENCE_ON=$'\033[32m'
    MD_FENCE_OFF=$'\033[0m'
    MD_LINK_ON=$'\033[4;94m'
    MD_LINK_OFF=$'\033[24;39m'
    MD_URL_ON=$'\033[2;36m'
    MD_URL_OFF=$'\033[22;39m'
    MD_IMG_ON=$'\033[95m'
    MD_IMG_OFF=$'\033[39m'
    MD_BULLET=$'\033[93m• \033[0m'
    MD_BULLET_END=''
    MD_OL_ON=$'\033[93m'
    MD_OL_OFF=$'\033[0m'
    MD_BQ_PREFIX=$'\033[2;35m│ \033[0m'
    MD_TH_ON=$'\033[1;96m'
    MD_TH_OFF=$'\033[0m'
    MD_SEP=$'\033[2m │ \033[0m'
    MD_LATEX_ON=$'\033[95m'
    MD_LATEX_OFF=$'\033[39m'
}

md_theme_plain() {
    MD_RESET=$'\033[0m'
    MD_H1=$'\033[1m'
    MD_H2=$'\033[1m'
    MD_H3=$'\033[1m'
    MD_H4=$'\033[1m'
    MD_H5=$'\033[1m'
    MD_H6=$'\033[1m'
    MD_H_END=$'\033[0m'
    MD_STRONG_ON=$'\033[1m'
    MD_STRONG_OFF=$'\033[22m'
    MD_EMPH_ON=$'\033[3m'
    MD_EMPH_OFF=$'\033[23m'
    MD_STRIKE_ON=$'\033[9m'
    MD_STRIKE_OFF=$'\033[29m'
    MD_CODE_ON=$'\033[7m'
    MD_CODE_OFF=$'\033[27m'
    MD_FENCE_ON=$'\033[2m'
    MD_FENCE_OFF=$'\033[0m'
    MD_LINK_ON=''
    MD_LINK_OFF=''
    MD_URL_ON=''
    MD_URL_OFF=''
    MD_IMG_ON=''
    MD_IMG_OFF=''
    MD_BULLET='• '
    MD_BULLET_END=''
    MD_OL_ON=''
    MD_OL_OFF=''
    MD_BQ_PREFIX=$'\033[2m| \033[0m'
    MD_TH_ON=$'\033[1m'
    MD_TH_OFF=$'\033[22m'
    MD_SEP=' | '
    MD_LATEX_ON=''
    MD_LATEX_OFF=''
}

md_s() { MD_OUT+=$1; }

# Bytes treated as plain-run stoppers; all other bytes are batched straight out.
MD_SPECIALS=('*' '_' '`' '$' '!' '[' '\' '~')

# ==============================================================================
# Section 2: block_scan.c helpers (operate on one line string)
# Byte indexing relies on LC_ALL=C in the active scope (set by entry functions).
# ==============================================================================

# Sets MD_INDENT (columns, tab stop 4) and MD_FIRST (byte index of first non-blank).
md_indent_cols() {
    local line=$1 n=${#1} col=0 i=0 c
    while (( i < n )); do
        c=${line:i:1}
        if [[ $c == ' ' ]]; then
            col=$((col + 1))
        elif [[ $c == $'\t' ]]; then
            col=$((col + 4 - (col % 4)))
        else
            break
        fi
        i=$((i + 1))
    done
    MD_INDENT=$col
    MD_FIRST=$i
}

md_is_thematic_break() {
    local line=$1 n=${#1} i marker c count=0
    md_indent_cols "$line"
    (( MD_INDENT < 4 )) || return 1
    i=$MD_FIRST
    (( i < n )) || return 1
    marker=${line:i:1}
    [[ $marker == '*' || $marker == '-' || $marker == '_' ]] || return 1
    while (( i < n )); do
        c=${line:i:1}
        if [[ $c == "$marker" ]]; then
            count=$((count + 1))
        elif [[ $c != ' ' && $c != $'\t' && $c != $'\r' ]]; then
            return 1
        fi
        i=$((i + 1))
    done
    (( count >= 3 ))
}

# Sets MD_LEVEL (0 on failure) and MD_CS. Returns 0 on success.
md_count_heading() {
    local line=$1 n=${#1} i=0 level=0
    while (( i < n )) && [[ ${line:i:1} == '#' ]]; do
        level=$((level + 1))
        i=$((i + 1))
    done
    MD_LEVEL=0
    MD_CS=$i
    (( level > 0 && level <= 6 )) || return 1
    if (( i < n )) && [[ ${line:i:1} != ' ' && ${line:i:1} != $'\t' && ${line:i:1} != $'\r' ]]; then
        return 1
    fi
    while (( i < n )) && [[ ${line:i:1} == ' ' || ${line:i:1} == $'\t' ]]; do
        i=$((i + 1))
    done
    MD_CS=$i
    MD_LEVEL=$level
    return 0
}

# Sets MD_CE: index past ATX heading text after stripping closing '#' run.
md_strip_atx_closing() {
    local line=$1 start=$2 end=$3 j
    while (( end > start )) && [[ ${line:end-1:1} == ' ' || ${line:end-1:1} == $'\t' || ${line:end-1:1} == $'\r' ]]; do
        end=$((end - 1))
    done
    j=$end
    while (( j > start )) && [[ ${line:j-1:1} == '#' ]]; do
        j=$((j - 1))
    done
    if (( j == end )); then
        MD_CE=$end
        return 0
    fi
    if (( j != start )) && [[ ${line:j-1:1} != ' ' && ${line:j-1:1} != $'\t' ]]; then
        MD_CE=$end
        return 0
    fi
    while (( j > start )) && [[ ${line:j-1:1} == ' ' || ${line:j-1:1} == $'\t' ]]; do
        j=$((j - 1))
    done
    MD_CE=$j
}

md_is_fence() {
    local line=$1 n=${#1} i=0 ch fl
    while (( i < n )) && [[ ${line:i:1} == ' ' || ${line:i:1} == $'\t' ]]; do
        i=$((i + 1))
    done
    (( i + 2 < n )) || return 1
    ch=${line:i:1}
    [[ $ch == '`' || $ch == '~' ]] || return 1
    [[ ${line:i+1:1} == "$ch" && ${line:i+2:1} == "$ch" ]] || return 1
    fl=3
    i=$((i + 3))
    while (( i < n )) && [[ ${line:i:1} == "$ch" ]]; do
        fl=$((fl + 1))
        i=$((i + 1))
    done
    MD_FENCE_LEN=$fl
    MD_FENCE_CH=$ch
    return 0
}

# Sets MD_IS and MD_IE (info string byte range).
md_fence_info_range() {
    local line=$1 fl=$2 n=${#1} i=0 is end
    while (( i < n )) && [[ ${line:i:1} == ' ' || ${line:i:1} == $'\t' ]]; do
        i=$((i + 1))
    done
    i=$((i + fl))
    while (( i < n )) && [[ ${line:i:1} == ' ' || ${line:i:1} == $'\t' ]]; do
        i=$((i + 1))
    done
    is=$i
    end=$i
    while (( end < n )) && [[ ${line:end:1} != $'\r' ]]; do
        end=$((end + 1))
    done
    while (( end > is )) && [[ ${line:end-1:1} == ' ' || ${line:end-1:1} == $'\t' ]]; do
        end=$((end - 1))
    done
    MD_IS=$is
    MD_IE=$end
}

# Sets MD_CE to text end (trailing ' ', tab, CR removed down to start).
md_text_end() {
    local line=$1 start=$2 end=$3
    while (( end > start )) && [[ ${line:end-1:1} == ' ' || ${line:end-1:1} == $'\t' || ${line:end-1:1} == $'\r' ]]; do
        end=$((end - 1))
    done
    MD_CE=$end
}

# Sets MD_CS and MD_MARKER. Returns 0 if bullet list item.
md_is_ul() {
    local line=$1 n=${#1} i sp m
    md_indent_cols "$line"
    (( MD_INDENT < 4 )) || return 1
    i=$MD_FIRST
    (( i < n )) || return 1
    m=${line:i:1}
    [[ $m == '-' || $m == '*' || $m == '+' ]] || return 1
    i=$((i + 1))
    sp=0
    while (( i + sp < n )) && [[ ${line:i+sp:1} == ' ' || ${line:i+sp:1} == $'\t' ]]; do
        sp=$((sp + 1))
    done
    if (( i + sp < n )) && [[ ${line:i+sp:1} != $'\r' ]]; then
        (( sp > 0 )) || return 1
        if (( sp <= 4 )); then i=$((i + sp)); else i=$((i + 1)); fi
    else
        i=$((i + sp))
    fi
    MD_CS=$i
    MD_MARKER=$m
    return 0
}

# Sets MD_TASK (0/1/2) and MD_TASK_CS.
md_parse_task_marker() {
    local line=$1 cs=$2 n=${#1} mark
    MD_TASK=0
    MD_TASK_CS=$cs
    (( cs + 3 <= n )) || return 1
    [[ ${line:cs:1} == '[' && ${line:cs+2:1} == ']' ]] || return 1
    mark=${line:cs+1:1}
    [[ $mark == ' ' || $mark == 'x' || $mark == 'X' ]] || return 1
    cs=$((cs + 3))
    if (( cs < n )) && [[ ${line:cs:1} == ' ' ]]; then
        cs=$((cs + 1))
    fi
    if [[ $mark == ' ' ]]; then MD_TASK=1; else MD_TASK=2; fi
    MD_TASK_CS=$cs
    return 0
}

# Sets MD_CS, MD_OL_NUM, MD_OL_DELIM. Returns 0 if ordered list item.
md_is_ol() {
    local line=$1 n=${#1} i num_start digits_end sp num=0 j delim
    md_indent_cols "$line"
    (( MD_INDENT < 4 )) || return 1
    i=$MD_FIRST
    num_start=$i
    (( i < n )) || return 1
    [[ ${line:i:1} == [0-9] ]] || return 1
    while (( i < n )) && [[ ${line:i:1} == [0-9] ]]; do
        i=$((i + 1))
    done
    (( i - num_start <= 9 )) || return 1
    (( i < n )) || return 1
    delim=${line:i:1}
    [[ $delim == '.' || $delim == ')' ]] || return 1
    digits_end=$i
    i=$((i + 1))
    sp=0
    while (( i + sp < n )) && [[ ${line:i+sp:1} == ' ' || ${line:i+sp:1} == $'\t' ]]; do
        sp=$((sp + 1))
    done
    if (( i + sp < n )) && [[ ${line:i+sp:1} != $'\r' ]]; then
        (( sp > 0 )) || return 1
        if (( sp <= 4 )); then i=$((i + sp)); else i=$((i + 1)); fi
    else
        i=$((i + sp))
    fi
    for (( j=num_start; j<digits_end; j=j+1 )); do
        num=$((num * 10 + ${line:j:1}))
    done
    MD_CS=$i
    MD_OL_NUM=$num
    MD_OL_DELIM=$delim
    return 0
}

# Sets MD_LEVEL (1 or 2). Returns 0 if setext underline line.
md_is_setext_underline() {
    local line=$1 n=${#1} i marker
    md_indent_cols "$line"
    (( MD_INDENT < 4 )) || return 1
    i=$MD_FIRST
    (( i < n )) || return 1
    marker=${line:i:1}
    [[ $marker == '=' || $marker == '-' ]] || return 1
    while (( i < n )) && [[ ${line:i:1} == "$marker" ]]; do
        i=$((i + 1))
    done
    while (( i < n )) && [[ ${line:i:1} == ' ' || ${line:i:1} == $'\t' || ${line:i:1} == $'\r' ]]; do
        i=$((i + 1))
    done
    (( i >= n )) || return 1
    if [[ $marker == '=' ]]; then MD_LEVEL=1; else MD_LEVEL=2; fi
    return 0
}

# ==============================================================================
# Section 3: html_block.c (start conditions; ANSI renders HTML_BLOCK as paragraph)
# Sets MD_HTML_TYPE to 0..7.
# ==============================================================================

_md_is_space_ch() {
    [[ $1 == ' ' || $1 == $'\t' || $1 == $'\r' || $1 == $'\n' || $1 == $'\f' || $1 == $'\v' ]]
}

_md_skip_name() {
    local s=$1 i=$2 n=${#1} c
    while (( i < n )); do
        c=${s:i:1}
        case $c in
            [a-zA-Z0-9_-]) i=$((i + 1)) ;;
            *) break ;;
        esac
    done
    MD_NAME_END=$i
}

_md_name_ends() {
    local s=$1 p=$2 n=${#1}
    if (( p >= n )); then return 0; fi
    if [[ ${s:p:1} == '>' || ${s:p:1} == ' ' || ${s:p:1} == $'\t' ]]; then return 0; fi
    if [[ ${s:p:1} == '/' && $((p + 1)) -lt n && ${s:p+1:1} == '>' ]]; then return 0; fi
    return 1
}

_md_is_block_tag() {
    local name=${1,,}
    case $name in
        address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h1|h2|h3|h4|h5|h6|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|section|source|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)
            return 0 ;;
        *) return 1 ;;
    esac
}

# Parses a complete tag at s[0]=='<'. Sets MD_TAG_END (index past '>').
_md_parse_tag() {
    local s=$1 n=${#1} p=1 ws an eq v q e c
    if (( p < n )) && [[ ${s:p:1} == '/' ]]; then p=$((p + 1)); fi
    MD_TAG_END=0
    (( p < n )) || return 1
    [[ ${s:p:1} == [a-zA-Z] ]] || return 1
    _md_skip_name "$s" "$p"
    p=$MD_NAME_END
    while :; do
        ws=$p
        while (( ws < n )) && _md_is_space_ch "${s:ws:1}"; do ws=$((ws + 1)); done
        (( ws < n )) || return 1
        if [[ ${s:ws:1} == '>' ]]; then
            MD_TAG_END=$((ws + 1))
            return 0
        fi
        if [[ ${s:ws:1} == '/' && $((ws + 1)) -lt n && ${s:ws+1:1} == '>' ]]; then
            MD_TAG_END=$((ws + 2))
            return 0
        fi
        (( ws != p )) || return 1
        an=$ws
        while (( an < n )); do
            c=${s:an:1}
            if [[ $c == '=' || $c == '>' || $c == '/' ]] || _md_is_space_ch "$c"; then break; fi
            an=$((an + 1))
        done
        (( an != ws )) || return 1
        p=$an
        eq=$p
        while (( eq < n )) && _md_is_space_ch "${s:eq:1}"; do eq=$((eq + 1)); done
        if (( eq < n )) && [[ ${s:eq:1} == '=' ]]; then
            v=$((eq + 1))
            while (( v < n )) && _md_is_space_ch "${s:v:1}"; do v=$((v + 1)); done
            (( v < n )) || return 1
            q=${s:v:1}
            if [[ $q == '"' || $q == "'" ]]; then
                e=$((v + 1))
                while (( e < n )) && [[ ${s:e:1} != "$q" ]]; do e=$((e + 1)); done
                (( e < n )) || return 1
                p=$((e + 1))
            else
                e=$v
                while (( e < n )); do
                    c=${s:e:1}
                    if _md_is_space_ch "$c" || [[ $c == '"' || $c == "'" || $c == '=' || $c == '<' || $c == '>' || $c == '`' ]]; then
                        break
                    fi
                    e=$((e + 1))
                done
                (( e != v )) || return 1
                p=$e
            fi
        fi
    done
}

_md_is_type7() {
    local s=$1 n=${#1} end k j t
    _md_parse_tag "$s" || return 1
    end=$MD_TAG_END
    k=$end
    while (( k < n )) && _md_is_space_ch "${s:k:1}"; do k=$((k + 1)); done
    if (( k >= n )); then return 0; fi
    if (( n - k >= 5 )) && [[ ${s:k:4} == '<!--' ]]; then
        for (( j=k+4; j+3<=n; j=j+1 )); do
            if [[ ${s:j:3} == '-->' ]]; then
                t=$((j + 3))
                while (( t < n )) && _md_is_space_ch "${s:t:1}"; do t=$((t + 1)); done
                if (( t >= n )); then return 0; fi
                return 1
            fi
        done
    fi
    return 1
}

md_html_start() {
    local line=$1
    MD_HTML_TYPE=0
    md_indent_cols "$line"
    (( MD_INDENT < 4 )) || return 0
    local n i s ht p nl name tp ns
    n=${#line}
    i=$MD_FIRST
    (( i < n )) || return 0
    [[ ${line:i:1} == '<' ]] || return 0
    s=${line:i}
    n=${#s}

    if [[ ${s:0:4} == '<!--' ]]; then MD_HTML_TYPE=2; return 0; fi
    if (( n >= 2 )) && [[ ${s:1:1} == '?' ]]; then MD_HTML_TYPE=3; return 0; fi
    if [[ ${s:0:9} == '<![CDATA[' ]]; then MD_HTML_TYPE=5; return 0; fi

    _md_skip_name "$s" 1
    p=$MD_NAME_END
    nl=$((p - 1))
    name=${s:1:nl}
    for ht in script pre style textarea; do
        if [[ ${name,,} == "$ht" ]] && _md_name_ends "$s" "$p"; then
            MD_HTML_TYPE=1
            return 0
        fi
    done

    if (( n >= 3 )) && [[ ${s:1:1} == '!' && ${s:2:1} == [a-zA-Z] ]]; then
        MD_HTML_TYPE=4
        return 0
    fi

    tp=1
    if (( tp < n )) && [[ ${s:tp:1} == '/' ]]; then tp=$((tp + 1)); fi
    ns=$tp
    _md_skip_name "$s" "$tp"
    tp=$MD_NAME_END
    if (( tp > ns )) && _md_name_ends "$s" "$tp"; then
        if _md_is_block_tag "${s:ns:tp-ns}"; then
            MD_HTML_TYPE=6
            return 0
        fi
    fi

    if _md_is_type7 "$s"; then MD_HTML_TYPE=7; fi
    return 0
}

# ==============================================================================
# Section 4: table_stats.c
# ==============================================================================

table_is_separator_row() {
    local line=$1 n=${#1} i c pipes=0 dashes=0
    (( n > 0 )) || return 1
    for (( i=0; i<n; i=i+1 )); do
        c=${line:i:1}
        case $c in
            '|') pipes=$((pipes + 1)) ;;
            '-'|':'|' ') dashes=$((dashes + 1)) ;;
            $'\r') ;;
            *) return 1 ;;
        esac
    done
    (( pipes >= 1 && dashes > 0 ))
}

# Sets MD_COLS (1..32) and MD_HAS_PIPE (0/1).
table_count_cols() {
    local line=$1 n=${#1} start=0 end cols=1 i
    end=$n
    MD_HAS_PIPE=0
    while (( end > 0 )) && [[ ${line:end-1:1} == $'\r' ]]; do end=$((end - 1)); done
    while (( start < end )) && [[ ${line:start:1} == ' ' || ${line:start:1} == $'\t' ]]; do start=$((start + 1)); done
    if (( start < end )) && [[ ${line:start:1} == '|' ]]; then
        start=$((start + 1))
        MD_HAS_PIPE=1
    fi
    while (( end > start )) && [[ ${line:end-1:1} == ' ' || ${line:end-1:1} == $'\t' ]]; do end=$((end - 1)); done
    if (( end > start )) && [[ ${line:end-1:1} == '|' ]]; then
        end=$((end - 1))
        MD_HAS_PIPE=1
    fi
    if (( start >= end )); then
        MD_COLS=1
        return 0
    fi
    for (( i=start; i<end; i=i+1 )); do
        if [[ ${line:i:1} == '|' ]]; then
            cols=$((cols + 1))
            MD_HAS_PIPE=1
        fi
    done
    if (( cols > 32 )); then cols=32; fi
    MD_COLS=$cols
    return 0
}

# ==============================================================================
# Section 5: block_classify_line (block_scan.c) — line classifier
# Sets LI_* globals. Tables are probed separately by the main render loop.
# ==============================================================================

block_classify_line() {
    local line=$1 n=${#1}
    LI_KIND=PARA
    LI_CS=0
    LI_CE=$n
    LI_LEVEL=0
    LI_FENCE_LEN=0
    LI_FENCE_CH=''
    LI_TASK=0
    LI_OL_NUM=1

    if (( n == 0 )); then LI_KIND=EMPTY; return 0; fi

    local indent first i
    md_indent_cols "$line"
    indent=$MD_INDENT
    i=$MD_FIRST
    first=''
    if (( i < n )); then first=${line:i:1}; fi

    # Four or more columns of indent stays a paragraph line.
    if (( indent < 4 )); then
        if [[ $first == '*' || $first == '-' || $first == '_' ]] && md_is_thematic_break "$line"; then
            LI_KIND=HR
            return 0
        fi
        if [[ $first == '<' ]]; then
            md_html_start "$line"
            if (( MD_HTML_TYPE != 0 )); then
                LI_KIND=HTML_BLOCK
                LI_CS=$i
                LI_CE=$n
                return 0
            fi
        fi

        case $first in
            '#')
                if md_count_heading "$line"; then
                    LI_KIND=HEADING
                    LI_LEVEL=$MD_LEVEL
                    LI_CS=$MD_CS
                    md_strip_atx_closing "$line" "$LI_CS" "$n"
                    LI_CE=$MD_CE
                    return 0
                fi
                ;;
            '`'|'~')
                if md_is_fence "$line"; then
                    LI_KIND=FENCE
                    LI_FENCE_LEN=$MD_FENCE_LEN
                    LI_FENCE_CH=$MD_FENCE_CH
                    return 0
                fi
                ;;
            '>')
                local bcs=$((i + 1))
                if (( bcs < n )) && [[ ${line:bcs:1} == ' ' ]]; then bcs=$((bcs + 1)); fi
                LI_KIND=BQ
                LI_CS=$bcs
                LI_CE=$n
                return 0
                ;;
            '-'|'*'|'+')
                if md_is_ul "$line"; then
                    LI_KIND=UL
                    LI_CS=$MD_CS
                    LI_CE=$n
                    md_parse_task_marker "$line" "$LI_CS" || true
                    if (( MD_TASK != 0 )); then
                        LI_TASK=$MD_TASK
                        LI_CS=$MD_TASK_CS
                    fi
                    return 0
                fi
                ;;
            [0-9])
                if md_is_ol "$line"; then
                    LI_KIND=OL
                    LI_CS=$MD_CS
                    LI_CE=$n
                    LI_OL_NUM=$MD_OL_NUM
                    return 0
                fi
                ;;
            '$')
                if (( i + 1 < n )) && [[ ${line:i+1:1} == '$' ]]; then
                    if (( i == 0 )); then
                        LI_KIND=LATEX_BLOCK
                        LI_CS=$i
                        LI_CE=$n
                        return 0
                    fi
                    local lcs=$((i + 2))
                    if (( lcs + 1 < n )) && [[ ${line:n-2:1} == '$' && ${line:n-1:1} == '$' ]]; then
                        LI_KIND=LATEX_LINE
                        LI_CS=$lcs
                        LI_CE=$((n - 2))
                        return 0
                    fi
                fi
                ;;
        esac
    fi

    LI_KIND=PARA
    LI_CS=$i
    md_text_end "$line" "$i" "$n"
    LI_CE=$MD_CE
    if (( LI_CE == LI_CS )); then LI_KIND=EMPTY; fi
    return 0
}

# ==============================================================================
# Section 6: inline scanner helpers (block_scan.h + CommonMark flanking rules)
# ==============================================================================

# Sets REPLY to first index of literal needle within str[start..end), else end.
_md_index_of() {
    local str=$1 needle=$2 start=$3 end=$4 sub before
    if (( start >= end )); then REPLY=$end; return 0; fi
    sub=${str:start:end-start}
    before=${sub%%"$needle"*}
    if [[ $before == "$sub" ]]; then
        REPLY=$end
    else
        REPLY=$((start + ${#before}))
    fi
}

# Sets REPLY to first index of '$$' within str[start..end), else end.
_md_index_of_dd() {
    local str=$1 start=$2 end=$3 pos before rest ch_d='$'
    pos=$start
    while (( pos + 1 < end )); do
        rest=${str:pos:end-pos}
        before=${rest%%"$ch_d"*}
        if [[ $before == "$rest" ]]; then break; fi
        pos=$((pos + ${#before}))
        if (( pos + 1 < end )) && [[ ${str:pos+1:1} == '$' ]]; then
            REPLY=$pos
            return 0
        fi
        pos=$((pos + 1))
    done
    REPLY=$end
}

# Sets MD_CLASS to SPACE, PUNCT or OTHER (byte-based under LC_ALL=C).
md_class() {
    local c=${1-}
    if [[ -z $c || $c == ' ' || $c == $'\t' || $c == $'\n' || $c == $'\r' ]]; then
        MD_CLASS=SPACE
    elif [[ $c == [[:punct:]] ]]; then
        MD_CLASS=PUNCT
    else
        MD_CLASS=OTHER
    fi
}

# Sets MD_LEFT, MD_RIGHT (1/0) and MD_PC, MD_NC for run of length n at i.
md_flank() {
    local str=$1 start=$2 end=$3 i=$4 n=$5 prev next
    if (( i > start )); then prev=${str:i-1:1}; else prev=' '; fi
    if (( i + n < end )); then next=${str:i+n:1}; else next=' '; fi
    md_class "$prev"; MD_PC=$MD_CLASS
    md_class "$next"; MD_NC=$MD_CLASS
    MD_LEFT=0
    MD_RIGHT=0
    if [[ $MD_NC != SPACE ]] && { [[ $MD_NC != PUNCT ]] || [[ $MD_PC != OTHER ]]; }; then
        MD_LEFT=1
    fi
    if [[ $MD_PC != SPACE ]] && { [[ $MD_PC != PUNCT ]] || [[ $MD_NC != OTHER ]]; }; then
        MD_RIGHT=1
    fi
}

md_can_open() {
    local ch=$1
    md_flank "$2" "$3" "$4" "$5" "$6"
    if [[ $ch == '*' ]]; then
        (( MD_LEFT == 1 ))
    else
        if (( MD_LEFT == 1 )) && { (( MD_RIGHT == 0 )) || [[ $MD_PC == PUNCT ]]; }; then
            return 0
        fi
        return 1
    fi
}

md_can_close() {
    local ch=$1
    md_flank "$2" "$3" "$4" "$5" "$6"
    if [[ $ch == '*' ]]; then
        (( MD_RIGHT == 1 ))
    else
        if (( MD_RIGHT == 1 )) && { (( MD_LEFT == 0 )) || [[ $MD_NC == PUNCT ]]; }; then
            return 0
        fi
        return 1
    fi
}

# Returns 0 if a matching closer run follows position k (outside code spans).
md_has_closer() {
    local ch=$1 str=$2 start=$3 end=$4 k=$5 run=$6 c m
    while (( k < end )); do
        c=${str:k:1}
        if [[ $c == '\' ]] && (( k + 1 < end )); then
            k=$((k + 2))
        elif [[ $c == '`' ]]; then
            _md_index_of "$str" '`' $((k + 1)) "$end"
            if (( REPLY < end )); then k=$((REPLY + 1)); else k=$((k + 1)); fi
        elif [[ $c == "$ch" ]]; then
            m=0
            while (( k + m < end )) && [[ ${str:k+m:1} == "$ch" ]]; do m=$((m + 1)); done
            if (( m == run )) && md_can_close "$ch" "$str" "$start" "$end" "$k" "$m"; then
                return 0
            fi
            k=$((k + m))
        else
            k=$((k + 1))
        fi
    done
    return 1
}

# ==============================================================================
# Section 7: render_ansi.c — inline and block rendering
# ==============================================================================

# md_render_inline <str> <start_byte> <end_byte>
# Renders inline Markdown of str[start..end) into MD_OUT.
md_render_inline() {
    local LC_ALL=C
    local str=$1 start=$2 end=$3
    local i=$start n=$end
    local st_bold=0 st_italic=0 st_code=0 st_latex=0 st_strike=0 bold_ch='' italic_ch=''
    local ch j jend sc sub before min_j run b it open_b open_i do_close do_open m

    while (( i < n )); do
        if (( st_latex == 1 )); then
            _md_index_of "$str" '$' "$i" "$n"
            j=$REPLY
            if (( j > i )); then md_s "${str:i:j-i}"; fi
            if (( j < n )); then
                md_s '$'
                md_s "$MD_LATEX_OFF"
                st_latex=0
                i=$((j + 1))
            else
                i=$j
            fi
            continue
        fi

        if (( st_code == 1 )); then
            _md_index_of "$str" '`' "$i" "$n"
            j=$REPLY
            if (( j > i )); then md_s "${str:i:j-i}"; fi
            if (( j < n )); then
                md_s "$MD_CODE_OFF"
                st_code=0
                i=$((j + 1))
            else
                i=$j
            fi
            continue
        fi

        # Batch run of non-special bytes (ASCII and UTF-8 alike under LC_ALL=C).
        min_j=$n
        sub=${str:i:end-i}
        for sc in "${MD_SPECIALS[@]}"; do
            before=${sub%%"$sc"*}
            m=$((i + ${#before}))
            if (( m < min_j )); then min_j=$m; fi
        done
        if (( min_j > i )); then
            md_s "${str:i:min_j-i}"
            i=$min_j
            if (( i >= end )); then break; fi
        fi

        ch=${str:i:1}
        case $ch in
            '$')
                if (( i + 1 < end )) && [[ ${str:i+1:1} == '$' ]]; then
                    _md_index_of_dd "$str" $((i + 2)) "$end"
                    j=$REPLY
                    if (( j < end )); then jend=$((j + 2)); else jend=$end; fi
                    md_s "$MD_LATEX_ON"
                    md_s "${str:i:jend-i}"
                    md_s "$MD_LATEX_OFF"
                    i=$jend
                else
                    md_s "$MD_LATEX_ON"
                    md_s '$'
                    st_latex=1
                    i=$((i + 1))
                fi
                continue
                ;;
            '!')
                if (( i + 1 < end )) && [[ ${str:i+1:1} == '[' ]]; then
                    _md_index_of "$str" ']' $((i + 2)) "$end"
                    m=$REPLY
                    if (( m < end && m + 1 < end )) && [[ ${str:m+1:1} == '(' ]]; then
                        _md_index_of "$str" ')' $((m + 2)) "$end"
                        j=$REPLY
                        if (( j < end )); then
                            md_s "$MD_IMG_ON"
                            md_s '[img:'
                            md_s "${str:i+2:m-i-2}"
                            md_s ']('
                            md_s "$MD_URL_ON"
                            md_s "${str:m+2:j-m-2}"
                            md_s "$MD_URL_OFF"
                            md_s ')'
                            md_s "$MD_IMG_OFF"
                            i=$((j + 1))
                            continue
                        fi
                    fi
                fi
                md_s '!'
                i=$((i + 1))
                continue
                ;;
            '[')
                _md_index_of "$str" ']' $((i + 1)) "$end"
                m=$REPLY
                if (( m < end && m + 1 < end )) && [[ ${str:m+1:1} == '(' ]]; then
                    _md_index_of "$str" ')' $((m + 2)) "$end"
                    j=$REPLY
                    if (( j < end )); then
                        md_s "$MD_LINK_ON"
                        md_s "${str:i+1:m-i-1}"
                        md_s "$MD_LINK_OFF"
                        md_s ' ('
                        md_s "$MD_URL_ON"
                        md_s "${str:m+2:j-m-2}"
                        md_s "$MD_URL_OFF"
                        md_s ')'
                        i=$((j + 1))
                        continue
                    fi
                fi
                md_s '['
                i=$((i + 1))
                continue
                ;;
            '\')
                if (( i + 1 < end )); then
                    local nx=${str:i+1:1}
                    if [[ $nx == [[:punct:]] ]]; then
                        md_s "$nx"
                        i=$((i + 2))
                        continue
                    fi
                fi
                md_s '\'
                i=$((i + 1))
                continue
                ;;
            '*'|'_')
                run=0
                while (( i + run < end )) && [[ ${str:i+run:1} == "$ch" ]]; do run=$((run + 1)); done
                b=0; it=0
                if (( run >= 2 && run <= 3 )); then b=1; fi
                if (( run == 1 || run == 3 )); then it=1; fi
                open_b=0; open_i=0
                if (( st_bold == 1 )) && [[ $bold_ch == "$ch" ]]; then open_b=1; fi
                if (( st_italic == 1 )) && [[ $italic_ch == "$ch" ]]; then open_i=1; fi

                do_close=0
                if (( run <= 3 )) && { (( b == 0 )) || (( open_b == 1 )); } && { (( it == 0 )) || (( open_i == 1 )); }; then
                    if md_can_close "$ch" "$str" "$start" "$end" "$i" "$run"; then do_close=1; fi
                fi
                if (( do_close == 1 )); then
                    if (( it == 1 )); then md_s "$MD_EMPH_OFF"; st_italic=0; fi
                    if (( b == 1 )); then md_s "$MD_STRONG_OFF"; st_bold=0; fi
                else
                    do_open=0
                    if (( run <= 3 )) && { (( b == 0 )) || (( st_bold == 0 )); } && { (( it == 0 )) || (( st_italic == 0 )); }; then
                        if md_can_open "$ch" "$str" "$start" "$end" "$i" "$run" && md_has_closer "$ch" "$str" "$start" "$end" $((i + run)) "$run"; then
                            do_open=1
                        fi
                    fi
                    if (( do_open == 1 )); then
                        if (( b == 1 )); then md_s "$MD_STRONG_ON"; st_bold=1; bold_ch=$ch; fi
                        if (( it == 1 )); then md_s "$MD_EMPH_ON"; st_italic=1; italic_ch=$ch; fi
                    else
                        md_s "${str:i:run}"
                    fi
                fi
                i=$((i + run))
                continue
                ;;
            '~')
                if (( i + 1 < end )) && [[ ${str:i+1:1} == '~' ]]; then
                    if (( st_strike == 1 )); then
                        md_s "$MD_STRIKE_OFF"
                        st_strike=0
                    else
                        md_s "$MD_STRIKE_ON"
                        st_strike=1
                    fi
                    i=$((i + 2))
                    continue
                fi
                md_s '~'
                i=$((i + 1))
                continue
                ;;
            '`')
                _md_index_of "$str" '`' $((i + 1)) "$end"
                if (( REPLY < end )); then
                    md_s "$MD_CODE_ON"
                    st_code=1
                else
                    md_s '`'
                fi
                i=$((i + 1))
                continue
                ;;
            *)
                md_s "$ch"
                i=$((i + 1))
                continue
                ;;
        esac
    done

    if (( st_bold == 1 )); then md_s "$MD_STRONG_OFF"; fi
    if (( st_italic == 1 )); then md_s "$MD_EMPH_OFF"; fi
    if (( st_code == 1 )); then md_s "$MD_CODE_OFF"; fi
    if (( st_strike == 1 )); then md_s "$MD_STRIKE_OFF"; fi
    if (( st_latex == 1 )); then md_s "$MD_LATEX_OFF"; fi
}

# Environment state shared with close helpers via Bash dynamic scoping.
md_close_lists() { env_ul=0; env_ol=0; env_ol_num=0; }
md_close_para() { if (( env_para )); then md_s $'\n'; env_para=0; fi; }
md_close_all() { md_close_lists; md_close_para; env_bq=0; }

_md_heading_on() {
    case $1 in
        1) MD_H_ON=$MD_H1 ;;
        2) MD_H_ON=$MD_H2 ;;
        3) MD_H_ON=$MD_H3 ;;
        4) MD_H_ON=$MD_H4 ;;
        5) MD_H_ON=$MD_H5 ;;
        *) MD_H_ON=$MD_H6 ;;
    esac
}

_md_render_heading() {
    local line=$1 lvl=$2 cs=$3 ce=$4
    if (( lvl < 1 )); then lvl=1; fi
    if (( lvl > 6 )); then lvl=6; fi
    md_close_all
    _md_heading_on "$lvl"
    md_s "$MD_H_ON"
    md_render_inline "$line" "$cs" "$ce"
    md_s "$MD_H_END"
    md_s $'\n'
    if (( lvl <= 2 )); then md_s $'\n'; fi
}

_md_table_row() {
    local line=$1 cols=$2 is_header=$3 n=${#1} i=0 col cs ce
    while (( i < n )) && [[ ${line:i:1} == ' ' || ${line:i:1} == $'\t' ]]; do i=$((i + 1)); done
    if (( i < n )) && [[ ${line:i:1} == '|' ]]; then i=$((i + 1)); fi
    for (( col=0; col<cols; col=col+1 )); do
        cs=$i
        while (( i < n )) && [[ ${line:i:1} != '|' ]]; do i=$((i + 1)); done
        ce=$i
        # trim_cell: strip ASCII spaces only
        while (( cs < ce )) && [[ ${line:cs:1} == ' ' ]]; do cs=$((cs + 1)); done
        while (( ce > cs )) && [[ ${line:ce-1:1} == ' ' ]]; do ce=$((ce - 1)); done
        if (( col > 0 )); then md_s "$MD_SEP"; fi
        if (( is_header == 1 )); then md_s "$MD_TH_ON"; fi
        md_render_inline "$line" "$cs" "$ce"
        if (( is_header == 1 )); then md_s "$MD_TH_OFF"; fi
        if (( i < n )) && [[ ${line:i:1} == '|' ]]; then i=$((i + 1)); fi
    done
    md_s $'\n'
}

# Core renderer: <color|plain> <input text> -> sets MD_OUT.
md_render_to_var() {
    local mode=${1:-color} input=${2-}
    local LC_ALL=C
    if [[ $mode == plain ]]; then md_theme_plain; else md_theme_color; fi
    MD_OUT=''
    if [[ -z $input ]]; then return 0; fi

    local env_ul=0 env_ol=0 env_bq=0 env_para=0 env_ol_num=0
    MD_LINES=()
    local ln
    while IFS= read -r ln || [[ -n $ln ]]; do
        # Clean quirk fix: drop trailing CR on line split.
        ln=${ln%$'\r'}
        MD_LINES+=("$ln")
    done < <(printf '%s' "$input")

    local nlines=${#MD_LINES[@]} i=0 line next_line cols cs ce lvl dd='$$'
    local rest after_open content after_close tmp nlc closed tr_nl
    [[ $input == *$'\n' ]] && tr_nl=1 || tr_nl=0

    while (( i < nlines )); do
        line=${MD_LINES[i]}

        if [[ -z $line ]]; then
            md_close_all
            md_s $'\n'
            i=$((i + 1))
            continue
        fi

        # GFM table probe (before block_classify_line, as in C main loop).
        if [[ $line == *'|'* ]] && (( i + 1 < nlines )); then
            table_count_cols "$line"
            if (( MD_HAS_PIPE == 1 )) && table_is_separator_row "${MD_LINES[i+1]}"; then
                cols=$MD_COLS
                md_close_all
                _md_table_row "$line" "$cols" 1
                i=$((i + 2))
                while (( i < nlines )); do
                    next_line=${MD_LINES[i]}
                    if [[ -z $next_line || $next_line != *'|'* ]] || table_is_separator_row "$next_line"; then
                        break
                    fi
                    _md_table_row "$next_line" "$cols" 0
                    i=$((i + 1))
                done
                md_s $'\n'
                continue
            fi
        fi

        block_classify_line "$line"

        # Setext heading lookahead on paragraph lines.
        if [[ $LI_KIND == PARA ]] && (( i + 1 < nlines )); then
            if md_is_setext_underline "${MD_LINES[i+1]}"; then
                lvl=$MD_LEVEL
                _md_render_heading "$line" "$lvl" "$LI_CS" "$LI_CE"
                i=$((i + 2))
                continue
            fi
        fi

        case $LI_KIND in
            EMPTY)
                md_close_all
                md_s $'\n'
                i=$((i + 1))
                ;;
            HR)
                md_close_all
                md_s $'---\n\n'
                i=$((i + 1))
                ;;
            FENCE)
                md_close_all
                md_s "$MD_FENCE_ON"
                i=$((i + 1))
                while (( i < nlines )); do
                    next_line=${MD_LINES[i]}
                    if md_is_fence "$next_line" \
                        && [[ $MD_FENCE_CH == "$LI_FENCE_CH" && $MD_FENCE_LEN -ge $LI_FENCE_LEN ]]; then
                        md_fence_info_range "$next_line" "$MD_FENCE_LEN"
                        if (( MD_IE <= MD_IS )); then
                            i=$((i + 1))
                            break
                        fi
                    fi
                    md_s '  '
                    md_s "$next_line"
                    md_s $'\n'
                    i=$((i + 1))
                done
                md_s "$MD_FENCE_OFF"
                md_s $'\n'
                ;;
            LATEX_LINE)
                md_close_all
                md_s "$MD_LATEX_ON"
                md_s "$dd"
                cs=$LI_CS; ce=$LI_CE
                md_s "${line:cs:ce-cs}"
                md_s "$dd"
                md_s "$MD_LATEX_OFF"
                md_s $'\n'
                i=$((i + 1))
                ;;
            LATEX_BLOCK)
                md_close_all
                printf -v rest '%s\n' "${MD_LINES[@]:i}"
                if (( tr_nl == 0 )); then rest=${rest%$'\n'}; fi
                after_open=${rest:2}
                if [[ $after_open == *"$dd"* ]]; then
                    content=${after_open%%"$dd"*}
                    after_close=${after_open#*"$dd"}
                    md_s "$MD_LATEX_ON"
                    md_s "$dd"
                    md_s "$content"
                    md_s "$dd"
                    md_s "$MD_LATEX_OFF"
                    md_s $'\n'
                    # Only the remainder on the closing line (before its newline).
                    after_close=${after_close%%$'\n'*}
                    tmp=${content//$'\n'/}
                    nlc=$(( ${#content} - ${#tmp} ))
                    if (( nlc == 0 )); then
                        if [[ -z $after_close ]]; then i=$((i + 1)); else MD_LINES[i]=$after_close; fi
                    else
                        closed=$((i + nlc))
                        if [[ -z $after_close ]]; then i=$((closed + 1)); else MD_LINES[closed]=$after_close; i=$closed; fi
                    fi
                else
                    md_s "$MD_LATEX_ON"
                    md_s "$dd"
                    md_s "$after_open"
                    md_s "$dd"
                    md_s "$MD_LATEX_OFF"
                    md_s $'\n'
                    i=$nlines
                fi
                ;;
            HEADING)
                cs=$LI_CS; ce=$LI_CE; lvl=$LI_LEVEL
                _md_render_heading "$line" "$lvl" "$cs" "$ce"
                i=$((i + 1))
                ;;
            BQ)
                md_close_lists
                env_bq=1
                cs=$LI_CS
                md_text_end "$line" "$cs" "${#line}"
                ce=$MD_CE
                md_s "$MD_BQ_PREFIX"
                md_render_inline "$line" "$cs" "$ce"
                md_s $'\n'
                i=$((i + 1))
                ;;
            UL)
                if (( env_ol == 1 )); then env_ol=0; env_ol_num=0; fi
                env_ul=1
                cs=$LI_CS
                md_text_end "$line" "$cs" "${#line}"
                ce=$MD_CE
                local task=$LI_TASK
                md_s "$MD_BULLET"
                if (( task == 1 )); then md_s '[ ] '; elif (( task == 2 )); then md_s '[x] '; fi
                md_render_inline "$line" "$cs" "$ce"
                md_s "$MD_BULLET_END"
                md_s $'\n'
                i=$((i + 1))
                ;;
            OL)
                if (( env_ul == 1 )); then env_ul=0; fi
                env_ol=1
                cs=$LI_CS
                md_text_end "$line" "$cs" "${#line}"
                ce=$MD_CE
                local onum=$LI_OL_NUM
                if (( onum <= 0 )); then
                    env_ol_num=$((env_ol_num + 1))
                    onum=$env_ol_num
                fi
                md_s "$MD_OL_ON"
                md_s "${onum}. "
                md_s "$MD_OL_OFF"
                md_render_inline "$line" "$cs" "$ce"
                md_s $'\n'
                i=$((i + 1))
                ;;
            PARA|HTML_BLOCK|*)
                env_bq=0
                md_close_lists
                if (( env_para == 1 )); then
                    md_s $'\n'
                else
                    env_para=1
                fi
                cs=$LI_CS; ce=$LI_CE
                md_render_inline "$line" "$cs" "$ce"
                i=$((i + 1))
                if (( i >= nlines )); then
                    md_close_para
                else
                    block_classify_line "${MD_LINES[i]}"
                    if [[ $LI_KIND != PARA ]]; then
                        md_close_para
                    fi
                fi
                ;;
        esac
    done

    md_close_all
}

markdown_render_ansi() {
    local LC_ALL=C input
    if (( $# > 0 )); then input=$1; else input=$(cat); fi
    md_render_to_var color "$input"
    printf '%s' "$MD_OUT"
}

markdown_render_ansi_plain() {
    local LC_ALL=C input
    if (( $# > 0 )); then input=$1; else input=$(cat); fi
    md_render_to_var plain "$input"
    printf '%s' "$MD_OUT"
}
