# bash completion for shermit and bashidown

_shermit() {
    local cur prev longs
    COMPREPLY=()
    cur=${COMP_WORDS[COMP_CWORD]}
    prev=${COMP_WORDS[COMP_CWORD-1]}
    longs="-p --headless -m --model -w --workspace -A --approval -y --yolo -c --continue -N --new -n --max-steps -b --api-base -k --api-key --no-md -h --help -V --version"

    case $prev in
        -w|--workspace) compopt -o default 2>/dev/null; COMPREPLY=( $(compgen -d -- "$cur") ); return 0 ;;
        -m|--model) COMPREPLY=( $(compgen -W "deepseek-flash deepseek-v4-pro" -- "$cur") ); return 0 ;;
        -A|--approval) COMPREPLY=( $(compgen -W "ask auto yolo" -- "$cur") ); return 0 ;;
    esac
    if [[ $cur == -* ]]; then
        COMPREPLY=( $(compgen -W "$longs" -- "$cur") )
    fi
}

_bashidown() {
    local cur prev
    COMPREPLY=()
    cur=${COMP_WORDS[COMP_CWORD]}
    prev=${COMP_WORDS[COMP_CWORD-1]}
    if [[ $cur == -* ]]; then
        COMPREPLY=( $(compgen -W "--plain -h --help -V --version" -- "$cur") )
        return 0
    fi
    COMPREPLY=( $(compgen -f -- "$cur") )
}

complete -F _shermit shermit
complete -F _bashidown bashidown
