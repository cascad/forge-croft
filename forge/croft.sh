#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
binary="$root/.forge/bin/croft"
export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"

if [[ ${1:-} == --build ]]; then
    cd -- "$root"
    target=${CARGO_TARGET_DIR:-$HOME/.cache/forge-croft/target}
    cargo build --locked --profile remote-fast --bin croft --target-dir "$target"
    mkdir -p -- "$root/.forge/bin"
    staged=$(mktemp "$root/.forge/bin/.croft.XXXXXXXX")
    trap 'rm -f -- "$staged"' EXIT
    install -m 755 -- "$target/remote-fast/croft" "$staged"
    mv -fT -- "$staged" "$binary"
    "$binary" --version
    exit 0
fi

if [[ ! -x $binary ]]; then
    echo "Build Forge Croft first: forge-croft.cmd --build" >&2
    exit 1
fi

if [[ ${1:-} == --smoke ]]; then
    exec python3 -B "$root/forge/smoke.py" "$binary"
fi

open_file=()
case ${1:-} in
    --windows-project) project=$(wslpath -a -u "$2") ;;
    '') project="$root/forge/demo"; open_file=(--open-file src/main.rs) ;;
    *) project=$1 ;;
esac
cd -- "$project"

export XDG_CONFIG_HOME="$root/.forge/config"
export XDG_STATE_HOME="$root/.forge/state"
export XDG_CACHE_HOME="$root/.forge/cache"
config="$XDG_CONFIG_HOME/croft"
mkdir -p -- "$config"
for file in config.json keybindings.json; do
    if [[ ! -e $config/$file ]]; then
        cp -n -- "$root/forge/profile/$file" "$config/$file"
    fi
done

# The Windows WezTerm config forwards shifted Ctrl chords as CSI-u while
# the pane runs Croft, so ConPTY preserves Shift.
if [[ -t 1 && ${TERM_PROGRAM:-} == WezTerm ]]; then
    export CROFT_CLIPBOARD=${CROFT_CLIPBOARD:-osc52}
    printf '\033]1337;SetUserVar=FORGE_CROFT=MQ==\a'
    trap 'printf "\033]1337;SetUserVar=FORGE_CROFT=\a"' EXIT
    "$binary" . "${open_file[@]}"
    exit
fi

exec "$binary" . "${open_file[@]}"
