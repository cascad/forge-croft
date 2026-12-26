#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
binary="${FORGE_CROFT_BINARY:-$root/.forge/bin/croft}"
export PATH="$root/.forge/bin:${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"

if [[ ${1:-} == --update-wezterm ]]; then
    [[ -n ${WSL_DISTRO_NAME:-} && $# == 1 ]] || { echo 'Run --update-wezterm from WSL.' >&2; exit 2; }
    exec powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$root/install.ps1")" \
        -WezTermOnly -InstallPath "$(wslpath -w "$root/.forge")"
fi

dev=0
open_wezterm=0
open_shell=0
if [[ ${1:-} == --shell ]]; then
    open_shell=1
    shift
fi
while (($# && !open_shell)); do
    case $1 in
        --dev) dev=1 ;;
        --wezterm) open_wezterm=1 ;;
        *) break ;;
    esac
    shift
done
if ((dev || open_wezterm || open_shell)); then
    if [[ ${1:-} == --windows-project && $# == 2 ]]; then
        directory=$(wslpath -a -u "$2")
        set -- "$directory"
    fi
    [[ $# -le 1 && ${1:-} != --* ]] || { echo 'Usage: bash forge/croft.sh [--dev] [--wezterm] [DIRECTORY] | --shell [DIRECTORY]' >&2; exit 2; }
    if ((open_shell)); then
        source "$root/forge/installer-doctor.sh"
        launch_wezterm "$root" --shell "$@"
    fi
    if ((dev)); then bash "$root/forge/croft.sh" --build; fi
fi

if [[ ${1:-} == --build ]]; then
    cd -- "$root"
    target=${CARGO_TARGET_DIR:-$HOME/.cache/forge-croft/target}
    cargo build --locked --profile remote-fast --bin croft --target-dir "$target"
    bin_dir=$(dirname "$binary")
    mkdir -p -- "$bin_dir"
    [[ ! -d $binary ]] || { printf 'Binary path is a directory: %s\n' "$binary" >&2; exit 1; }
    staged=$(mktemp "$bin_dir/.croft.XXXXXXXX")
    trap 'rm -f -- "$staged"' EXIT
    install -m 755 "$target/remote-fast/croft" "$staged"
    mv -f "$staged" "$binary"
    "$binary" --version
    exit 0
fi

if [[ ! -x $binary ]]; then
    echo "Build Forge Croft first with bash forge/croft.sh --build" >&2
    exit 1
fi

if ((open_wezterm)); then
    source "$root/forge/installer-doctor.sh"
    if (($#)); then
        directory=$(cd -- "$1" && pwd -P)
        set -- "$directory"
    fi
    launch_wezterm "$root" "$@"
fi

if [[ ${1:-} == --smoke ]]; then
    exec python3 -B "$root/forge/smoke.py" "$binary"
fi

if [[ ${1:-} == --doctor || ${1:-} == doctor ]]; then
    [[ $# -le 2 ]] || { echo 'Usage: bash forge/croft.sh --doctor [DIRECTORY]' >&2; exit 2; }
    data="${FORGE_CROFT_DATA_DIR:-$root/.forge}"
    echo "Forge Croft checkout | binary $binary | data $data"
    failed=0
    "$binary" --check-forge-profile "$data/config/croft" "${2:-${FORGE_CROFT_DEMO_DIR:-$root/forge/demo}}" || failed=1
    if [[ $(uname -s) == Darwin ]]; then
        source "$root/forge/installer-doctor.sh"
        if wezterm=$(find_wezterm); then check_mac_shadow "$wezterm" "$root/forge" || failed=1
        else echo '[WARN] WezTerm missing. macOS window shadow could not be checked.'; fi
    elif [[ -n ${WSL_DISTRO_NAME:-} ]]; then
        source "$root/forge/installer-doctor.sh"
        if [[ ${TERM_PROGRAM:-} == WezTerm && -n ${TERM_PROGRAM_VERSION:-} ]]; then
            printf '       Current terminal: WezTerm %s\n' "$TERM_PROGRAM_VERSION"
        fi
        if wezterm=$(find_windows_wezterm "$root"); then
            printf '       WezTerm for new Forge windows: %s\n' "$wezterm"
            if "$wezterm" --version && "$wezterm" --config-file "$(wslpath -w "$root/forge/wezterm.lua")" show-keys --lua >/dev/null; then
                echo '[OK]   WezTerm accepted the Forge profile.'
            else
                echo '[FAIL] Could not load the Forge profile in WezTerm.'
                failed=1
            fi
        else
            echo '[WARN] Windows WezTerm missing. Run bash forge/croft.sh --update-wezterm.'
        fi
    fi
    exit "$failed"
fi

open_file=()
case ${1:-} in
    --windows-project) project=$(wslpath -a -u "$2") ;;
    '') project="${FORGE_CROFT_DEMO_DIR:-$root/forge/demo}"; open_file=(--open-file src/main.rs) ;;
    *) project=$1 ;;
esac
cd -- "$project"

data="${FORGE_CROFT_DATA_DIR:-$root/.forge}"
export XDG_CONFIG_HOME="$data/config"
export XDG_STATE_HOME="$data/state"
export XDG_CACHE_HOME="$data/cache"
config="$XDG_CONFIG_HOME/croft"
mkdir -p -- "$config"
for file in config.json keybindings.json; do
    if [[ ! -e $config/$file && ! -L $config/$file ]]; then
        cp "$root/forge/profile/$file" "$config/$file"
    fi
done

# Forge is updated by merging upstream and rebuilding this fork.
export CROFT_NO_UPDATE_CHECK=1

# The WezTerm profile forwards Croft shortcuts while this pane runs the app.
if [[ -t 1 && ${TERM_PROGRAM:-} == WezTerm ]]; then
    if [[ -n ${WSL_DISTRO_NAME:-} ]]; then
        # The optimized ANSI renderer can corrupt frames through ConPTY with REP.
        export CROFT_NO_ANSI_REP=${CROFT_NO_ANSI_REP:-1}
    fi
    # macOS has a native pasteboard. Under WSL the host terminal owns it.
    if [[ $(uname -s) != Darwin ]]; then
        export CROFT_CLIPBOARD=${CROFT_CLIPBOARD:-osc52}
    fi
    printf '\033]1337;SetUserVar=FORGE_CROFT=MQ==\a'
    trap 'printf "\033]1337;SetUserVar=FORGE_CROFT=\a"' EXIT
    "$binary" . "${open_file[@]+"${open_file[@]}"}"
    exit
fi

exec "$binary" . "${open_file[@]+"${open_file[@]}"}"
