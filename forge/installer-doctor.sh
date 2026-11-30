# Embedded in the installed launcher so it can diagnose a broken release.
valid_release() { [[ $1 =~ ^forge\.[a-zA-Z0-9]+$ ]]; }

find_wezterm() {
    command -v wezterm && return
    local bundled=/Applications/WezTerm.app/Contents/MacOS/wezterm
    [[ -x $bundled ]] && printf '%s\n' "$bundled"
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
    binary="$app/.forge/bin/croft"
    if [[ -x $binary ]] && version=$("$binary" --version); then
        printf '[OK]   Binary %s (%s)\n' "$binary" "$version"
        if ! "$binary" --check-forge-profile "$prefix/config/croft"; then
            printf '[FAIL] Profile validation failed. Check the messages above.\n'
            failed=1
        fi
    else
        printf '[FAIL] Cannot run %s on this system. Rerun Setup with a matching binary.\n' "$binary"
        failed=1
    fi

    for file in "$app/forge/croft.sh" "$app/forge/wezterm.lua" "$app/forge/fonts/codicon.ttf"; do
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
            else
                printf '[FAIL] WezTerm could not load the installed profile.\n'
                failed=1
            fi
        else
            printf '[WARN] WezTerm was not found. The current terminal can run Croft.\n'
        fi
    fi
    if ((failed == 0)); then printf '[OK]   Core installation is ready.\n'; fi
    return "$failed"
}
