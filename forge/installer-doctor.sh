# Embedded in the installed launcher so it can diagnose a broken release.
valid_release() { [[ $1 =~ ^forge\.[a-zA-Z0-9]+$ ]]; }

find_wezterm() {
    command -v wezterm && return
    local app
    for app in /Applications "$HOME/Applications"; do
        if [[ -x $app/WezTerm.app/Contents/MacOS/wezterm ]]; then
            printf '%s\n' "$app/WezTerm.app/Contents/MacOS/wezterm"
            return
        fi
    done
    return 1
}

find_windows_wezterm() {
    local app=$1 path
    local portable="${FORGE_CROFT_DATA_DIR:-$app/.forge}/wezterm"
    if [[ -f "$app/forge/windows-wezterm.path" ]]; then
        IFS= read -r path < "$app/forge/windows-wezterm.path"
        [[ -x $path ]] || return 1
        printf '%s\n' "$path"
    elif [[ -f "$portable/forge-archive.sha256" ]]; then
        [[ -x "$portable/wezterm.exe" ]] || return 1
        printf '%s\n' "$portable/wezterm.exe"
    else
        command -v wezterm.exe
    fi
}

# Used by both the checkout and the installed launcher.
launch_wezterm() {
    local app=$1 wezterm profile="$1/forge/wezterm.lua"
    shift
    local -a host=()
    if [[ -n ${WSL_DISTRO_NAME:-} && $(uname -s) == Linux ]] && wezterm=$(find_windows_wezterm "$app"); then
        profile=$(wslpath -w "$profile")
        host=(wsl.exe --distribution "$WSL_DISTRO_NAME")
    elif ! wezterm=$(find_wezterm); then
        echo 'Install WezTerm or launch without --wezterm.' >&2
        return 1
    fi
    local -a start=("$wezterm" --config-file "$profile" start --always-new-process)
    if [[ ${1:-} == --shell ]]; then
        # Start the user's normal shell. Croft can then come and go in the
        # same pane without changing the host process or its configuration.
        [[ $# -le 2 && ${2:-} != --* ]] || { echo 'Usage: --shell [DIRECTORY]' >&2; return 2; }
        local directory
        directory=$(cd -- "${2:-$PWD}" && pwd -P) || return
        if ((${#host[@]})); then
            exec "${start[@]}" -- "${host[@]}" --cd "$directory"
        fi
        exec "${start[@]}" --cwd "$directory"
    fi
    if ((${#host[@]})); then host+=(--exec); fi
    exec "${start[@]}" -- \
        "${host[@]+"${host[@]}"}" env TERM_PROGRAM=WezTerm TERM=xterm-256color COLORTERM=truecolor \
        FORGE_CROFT_DATA_DIR="${FORGE_CROFT_DATA_DIR:-$app/.forge}" \
        FORGE_CROFT_DEMO_DIR="${FORGE_CROFT_DEMO_DIR:-$app/forge/demo}" \
        FORGE_CROFT_BINARY="${FORGE_CROFT_BINARY:-$app/.forge/bin/croft}" \
        bash "$app/forge/croft.sh" "$@"
}

check_mac_shadow() {
    local output
    # Some WezTerm versions fall back to defaults after a Lua error and still
    # exit successfully. Require the marker from the evaluated configuration.
    if output=$("$1" --config-file "$2/wezterm-check.lua" show-keys --lua 2>&1 >/dev/null) &&
        [[ $output == *FORGE_MACOS_SHADOW_DISABLED* ]]; then
        printf '[OK]   macOS WezTerm window shadow disabled (TITLE|RESIZE|MACOS_FORCE_DISABLE_SHADOW)\n'
    else
        printf '[FAIL] macOS WezTerm shadow check failed for %s/wezterm.lua. Rerun Setup to restore the Forge profile.\n' "$2" >&2
        return 1
    fi
}

forge_doctor() {
    local active="" release app binary version wezterm file tool failed=0
    local PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
    printf 'Forge Croft Doctor (%s %s)\n' "$(uname -s)" "$(uname -m)"
    printf '       Installation %s\n' "$prefix"

    if [[ -r $prefix/current ]] && IFS= read -r active < "$prefix/current" && valid_release "$active"; then
        printf '[OK]   Current release %s\n' "$active"
    else
        printf '[FAIL] Missing or invalid release pointer %s/current. Rerun Setup.\n' "$prefix"
        failed=1
    fi
    release="${FORGE_CROFT_RELEASE:-$active}"
    if ! valid_release "$release" || [[ ! -d $prefix/releases/$release ]]; then
        printf '[FAIL] The launcher cannot resolve the installed release. Rerun Setup.\n'
        return 1
    fi
    if [[ $release != "$active" ]]; then
        printf '[WARN] Windows launches %s. Rerun Windows Setup to pick up %s.\n' "$release" "$active"
    fi

    app="$prefix/releases/$release"
    binary="${FORGE_CROFT_BINARY:-$app/.forge/bin/croft}"
    if [[ $binary != "$app/.forge/bin/croft" ]]; then
        printf '[WARN] FORGE_CROFT_BINARY selects %s instead of the packaged binary.\n' "$binary"
        [[ -x $app/.forge/bin/croft ]] || { printf '[FAIL] Missing packaged binary. Rerun Setup.\n'; failed=1; }
    fi
    if [[ -x $binary ]] && version=$("$binary" --version); then
        printf '[OK]   Binary %s (%s)\n' "$binary" "$version"
        if ! "$binary" --check-forge-profile "$prefix/config/croft" "${1:-$PWD}"; then
            printf '[FAIL] Profile validation failed. Check the messages above.\n'
            failed=1
        fi
    else
        printf '[FAIL] Cannot run %s on this system. Rerun Setup with a matching binary.\n' "$binary"
        failed=1
    fi

    for file in "$app/forge/croft.sh" "$app/forge/wezterm.lua" "$app/forge/wezterm-check.lua" "$app/forge/fonts/codicon.ttf" "$app/forge/profile/config.json" "$app/forge/profile/keybindings.json"; do
        if [[ ! -f $file || ! -r $file ]]; then
            printf '[FAIL] Missing or unreadable %s. Rerun Setup.\n' "$file"
            failed=1
        fi
    done
    for file in src/main.rs Cargo.toml .vscode/tasks.json; do
        if [[ ! -f $prefix/demo/$file || ! -r $prefix/demo/$file ]]; then
            printf '[FAIL] Missing or unreadable %s/demo/%s. The packaged demo is at %s/demo.\n' "$prefix" "$file" "$app"
            failed=1
        fi
    done
    if [[ ! -w $prefix || ! -w $prefix/config/croft ]]; then
        printf '[FAIL] Installation data is not writable by the current user.\n'
        failed=1
    fi
    file="$app/.forge/bin/zoxide"
    if [[ -x $file ]] && version=$("$file" --version); then
        printf '[OK]   zoxide %s (%s)\n' "$file" "$version"
    else
        printf '[FAIL] Missing or unusable bundled zoxide: %s. Rerun Forge Setup.\n' "$file"
        failed=1
    fi
    for tool in git cargo; do
        if file=$(command -v "$tool"); then printf '[OK]   %s %s\n' "$tool" "$file"
        else printf '[WARN] %s was not found.\n' "$tool"; fi
    done
    if [[ ${FORGE_CROFT_WINDOWS_HOST:-0} != 1 ]]; then
        if ! command -v forge-croft >/dev/null; then
            printf '[WARN] forge-croft is outside shell PATH. The full launcher path still works.\n'
        fi
        if wezterm=$(find_wezterm); then
            if "$wezterm" --config-file "$app/forge/wezterm.lua" show-keys --lua >/dev/null; then
                printf '[OK]   WezTerm accepted the installed profile.\n'
                if [[ $(uname -s) == Darwin ]]; then
                    check_mac_shadow "$wezterm" "$app/forge" || failed=1
                fi
            else
                printf '[FAIL] WezTerm could not load the installed profile.\n'
                failed=1
            fi
        elif [[ $(uname -s) == Darwin ]]; then
            printf '[WARN] WezTerm missing. macOS window shadow could not be checked.\n'
        elif [[ -n ${WSL_DISTRO_NAME:-} || -n ${WSL_INTEROP:-} || $(uname -r) == *[Mm]icrosoft* ]]; then
            if wezterm=$(find_windows_wezterm "$app"); then
                printf '[OK]   Windows WezTerm executable visible from WSL: %s\n' "$wezterm"
            elif [[ -f "$app/forge/windows-wezterm.path" ]]; then
                printf '[FAIL] Windows WezTerm is missing. Rerun Windows Setup.\n'
                failed=1
            fi
            printf '[INFO] After Windows Setup, run forge-croft.cmd doctor . in PowerShell to check the Windows WezTerm profile.\n'
        else
            printf '[WARN] WezTerm was not found. The current terminal can run Croft.\n'
        fi
    fi
    if ((failed == 0)); then printf '[OK]   Core installation is ready.\n'; fi
    return "$failed"
}
