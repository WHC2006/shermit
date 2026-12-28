#!/usr/bin/env bash
# miaur-style installer for shermit (and its bundled bashidown renderer).
set -euo pipefail

# Detect bash <(curl ...) process-substitution / pipe execution: avoid cd on /dev/fd/*.
case ${BASH_SOURCE[0]} in
    /dev/fd/*|/proc/*/fd/*) HERE="" ;;
    *) HERE=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd) ;;
esac

REPO_URL=${SHERMIT_REPO:-https://github.com/WHC2006/shermit.git}
BRANCH=${SHERMIT_BRANCH:-main}
TMP_DIR=''
trap '[[ -n ${TMP_DIR:-} ]] && rm -rf "$TMP_DIR"' EXIT

usage() {
    cat <<'EOF'
Usage: ./install.sh [--user] [--uninstall] [-h|--help]
       bash <(curl -fsSL https://raw.githubusercontent.com/WHC2006/shermit/main/install.sh) -- --user

Options:
  --user       Install under ~/.local instead of /usr/local (no sudo)
  --uninstall  Remove the installed files and symlinks
  -h, --help   Show this help
EOF
}

USER_INSTALL=0
UNINSTALL=0
for arg in "$@"; do
    case $arg in
        --) ;;
        --user) USER_INSTALL=1 ;;
        --uninstall) UNINSTALL=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

if (( USER_INSTALL == 1 )); then
    PREFIX="${HOME}/.local"
    SUDO=()
else
    PREFIX=/usr/local
    if (( EUID == 0 )); then SUDO=(); else SUDO=(sudo); fi
fi

SHARE_DIR="${PREFIX}/share/shermit"
BIN_DIR="${PREFIX}/bin"
COMMANDS=(shermit bashidown)

die_local() { echo "install.sh: $*" >&2; exit 1; }

install_deps() {
    local missing=()
    local c
    for c in curl jq; do
        command -v "$c" >/dev/null 2>&1 || missing+=("$c")
    done
    if (( ${#missing[@]} == 0 )); then return 0; fi
    if command -v pacman >/dev/null 2>&1; then
        echo "Installing missing dependencies: ${missing[*]}"
        "${SUDO[@]}" pacman -S --needed --noconfirm "${missing[@]}" || die_local "failed to install dependencies"
    else
        die_local "missing required commands: ${missing[*]} (install curl and jq with your package manager)"
    fi
}

need_sudo_ok() {
    if (( USER_INSTALL == 0 && EUID != 0 )); then
        command -v sudo >/dev/null 2>&1 || die_local "sudo is required for system install (or use --user)"
        sudo -v
    fi
}

resolve_src() {
    if [[ -n $HERE && -f "$HERE/shermit" && -d "$HERE/lib" ]]; then
        SRC_DIR=$HERE
        return 0
    fi
    command -v git >/dev/null 2>&1 || die_local "git is required for one-line remote install"
    TMP_DIR=$(mktemp -d)
    echo "Cloning $REPO_URL ($BRANCH)..."
    git clone --depth 1 --branch "$BRANCH" "$REPO_URL" "$TMP_DIR/shermit" || die_local "git clone failed: $REPO_URL"
    SRC_DIR="$TMP_DIR/shermit"
}

do_install() {
    resolve_src

    need_sudo_ok
    install_deps

    if [[ -d $SHARE_DIR ]]; then
        echo "Updating existing install in $SHARE_DIR"
        "${SUDO[@]}" rm -rf "$SHARE_DIR"
    fi
    "${SUDO[@]}" mkdir -p "$SHARE_DIR" "$BIN_DIR"
    "${SUDO[@]}" cp -a "$SRC_DIR/shermit" "$SRC_DIR/bashidown" "$SRC_DIR/lib" "$SHARE_DIR/"
    [[ -d $SRC_DIR/completions ]] && "${SUDO[@]}" cp -a "$SRC_DIR/completions" "$SHARE_DIR/"
    [[ -d $SRC_DIR/config ]] && "${SUDO[@]}" cp -a "$SRC_DIR/config" "$SHARE_DIR/"
    "${SUDO[@]}" chmod 755 "$SHARE_DIR/shermit" "$SHARE_DIR/bashidown"

    for c in "${COMMANDS[@]}"; do
        "${SUDO[@]}" ln -sfn "$SHARE_DIR/$c" "$BIN_DIR/$c"
    done

    # Bash completions (best effort, ignored on failure).
    local comp_dir
    if [[ -f "$SRC_DIR/completions/shermit.bash" ]]; then
        if (( USER_INSTALL == 1 )); then
            comp_dir="${HOME}/.local/share/bash-completion/completions"
            mkdir -p "$comp_dir" 2>/dev/null || true
            for c in "${COMMANDS[@]}"; do
                cp "$SRC_DIR/completions/shermit.bash" "$comp_dir/$c" 2>/dev/null || true
            done
        elif [[ -d /usr/share/bash-completion/completions ]]; then
            comp_dir=/usr/share/bash-completion/completions
            for c in "${COMMANDS[@]}"; do
                "${SUDO[@]}" cp "$SRC_DIR/completions/shermit.bash" "$comp_dir/$c" 2>/dev/null || true
            done
        fi
    fi

    echo "Done: $("$BIN_DIR/shermit" -V)"
    echo "Try: export DEEPSEEK_API_KEY=... && shermit -p 'hello'"
    echo "Or:  bashidown README.md"
}

do_uninstall() {
    need_sudo_ok
    for c in "${COMMANDS[@]}"; do
        "${SUDO[@]}" rm -f "$BIN_DIR/$c"
    done
    "${SUDO[@]}" rm -rf "$SHARE_DIR"
    echo "Uninstalled shermit and bashidown from $PREFIX (config in ~/.config/shermit kept)."
}

if (( UNINSTALL == 1 )); then
    do_uninstall
else
    do_install
fi
