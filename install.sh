#!/usr/bin/env bash
set -euo pipefail

repo=cascad/forge-croft
ref=forge
prefix="${XDG_DATA_HOME:-$HOME/.local/share}/forge-croft"
command_dir="$HOME/.local/bin"
binary=""
source_dir=""
yes=0
check=0
system_deps=0
remote=0
skip_wezterm=0
uninstall=0

usage() {
    cat <<'EOF'
Forge Croft | Setup
Usage: bash install.sh [OPTIONS]
  --check             Report requirements without installing
  --uninstall         Remove this installation, including settings, demo and state
  --yes               Run the install plan without prompting
  --install-deps      Allow the system package manager to install missing build tools
  --no-wezterm        Skip installing WezTerm on macOS
  --ref REF           Get a branch, tag or commit from cascad/forge-croft (default: forge)
  --prefix DIR        Installation data (default: XDG_DATA_HOME/forge-croft)
  --command-dir DIR   Place the launcher here (default: ~/.local/bin)
  --binary FILE       Use an already built Croft binary for this platform
EOF
}

die() { printf 'Forge Croft: %s\n' "$*" >&2; exit 1; }
step() { printf '\n  %s\n' "$*"; }

while (($#)); do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --yes) yes=1; shift ;;
        --check) check=1; shift ;;
        --uninstall) uninstall=1; shift ;;
        --install-deps) system_deps=1; shift ;;
        --no-wezterm) skip_wezterm=1; shift ;;
        --ref|--prefix|--command-dir|--binary)
            [[ $# -ge 2 && -n $2 ]] || die "Missing value for $1"
            case "$1" in
                --ref) ref="$2"; remote=1 ;;
                --prefix) prefix="$2" ;;
                --command-dir) command_dir="$2" ;;
                --binary) binary="$2" ;;
            esac
            shift 2 ;;
        *) die "Unknown option: $1" ;;
    esac
done
[[ $ref =~ ^[[:alnum:]][[:alnum:]._/-]*$ && /$ref/ != */../* && /$ref/ != */./* ]] ||
    die "Invalid source ref: $ref"
platform=$(uname -s)
case "$platform" in
    Linux|Darwin) ;;
    *) die "Use install.ps1 on Windows. Unsupported Unix platform: $platform" ;;
esac

if ((!remote)) && [[ -f ${BASH_SOURCE[0]:-} ]]; then
    checkout=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
    if [[ -f $checkout/Cargo.toml && -f $checkout/forge/croft.sh ]]; then
        source_dir="$checkout"
    fi
fi
[[ $prefix == /* ]] || prefix="$PWD/$prefix"
[[ $command_dir == /* ]] || command_dir="$PWD/$command_dir"
[[ -z $binary || $binary == /* ]] || binary="$PWD/$binary"
export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
launcher="$command_dir/forge-croft"
source_label="${source_dir:-https://github.com/$repo/tree/$ref}"

owns_launcher() {
    [[ -f $launcher && ! -L $launcher ]] &&
        grep -Fqx '# Forge Croft installed launcher' "$launcher" &&
        grep -Fqx -- "$(printf 'prefix=%q' "$prefix")" "$launcher"
}

if ((uninstall)); then
    ((!check)) || die "--check and --uninstall are separate operations."
    [[ ! -L $prefix ]] || die "Refusing a symlinked installation directory: $prefix"
    if [[ ! -e $prefix/.forge-owner && ! -e $prefix/current && ! -e $launcher && ! -L $launcher ]]; then
        printf 'Forge Croft is already removed.\n'; exit 0
    fi
    prefix=$(cd -- "$prefix" && pwd -P) || die "Missing installation directory."
    [[ $prefix != / && $prefix != "$HOME" && $HOME/ != "$prefix/"* ]] || die "Unsafe installation directory."
    if [[ -d $command_dir ]]; then command_dir=$(cd -- "$command_dir" && pwd -P); fi
    launcher="$command_dir/forge-croft"
    if [[ -e $launcher || -L $launcher ]]; then
        owns_launcher || die "The command at $launcher belongs to another installation."
    fi
    if [[ -f $prefix/.forge-owner && ! -L $prefix/.forge-owner ]]; then
        [[ $(cat "$prefix/.forge-owner") == "$launcher" ]] || die "Wrong command directory for this installation."
    else
        owns_launcher && [[ -f $prefix/current && -d $prefix/releases ]] ||
            die "Cannot identify a Forge Croft installation at $prefix."
    fi
    for path in releases config state cache; do
        [[ ! -L $prefix/$path ]] || die "Unexpected symlink: $prefix/$path"
    done
    printf 'Remove Forge Croft releases, settings, state, cache and edited demo under %s, and launcher %s.\n' "$prefix" "$launcher"
    if ((!yes)); then
        ( : </dev/tty ) 2>/dev/null || die "Use --yes for unattended removal."
        read -r -p '  Remove this Forge installation? [y/N] ' answer </dev/tty
        [[ $answer == [yY] ]] || exit 0
    fi
    mkdir "$prefix/.install-lock" 2>/dev/null || die "Another operation owns $prefix/.install-lock"
    trap 'rmdir "$prefix/.install-lock"' EXIT
    for path in "$prefix"/releases/forge.*; do
        [[ ${path##*/} =~ ^forge\.[[:alnum:]]+$ ]] || continue
        rm -rf -- "$path"
    done
    rm -rf -- "$prefix/demo"
    for path in config state cache; do
        if [[ -f $prefix/.forge-owner && -f $prefix/.forge-private-xdg ]]; then
            rm -rf -- "$prefix/$path"
        else
            rm -rf -- "$prefix/$path/croft"
        fi
    done
    if [[ -f $prefix/.forge-owner ]]; then
        rm -rf -- "$prefix/build-cache"
        rm -f -- "$prefix/forge-setup.sh" "$prefix/.forge-private-xdg"
    fi
    rm -f -- "$prefix/current" "$launcher" "$prefix/.forge-owner"
    rmdir "$prefix/releases" "$prefix/config" "$prefix/state" "$prefix/cache" 2>/dev/null || :
    if [[ $command_dir == "$prefix/"* ]]; then rmdir "$command_dir" 2>/dev/null || :; fi
    rmdir "$prefix/.install-lock"
    trap - EXIT
    rmdir "$prefix" 2>/dev/null || printf 'Kept other files in %s\n' "$prefix"
    printf 'Forge Croft removed.\n'
    exit 0
fi

mac_wezterm_available() {
    command -v wezterm >/dev/null 2>&1 ||
        [[ -x /Applications/WezTerm.app/Contents/MacOS/wezterm ||
           -x $HOME/Applications/WezTerm.app/Contents/MacOS/wezterm ]]
}

missing_system() {
    local cmd
    missing=""
    if [[ -z $binary ]]; then
        for cmd in cc git pkg-config; do
            command -v "$cmd" >/dev/null 2>&1 || missing+=" $cmd"
        done
        if [[ $platform == Darwin ]] && ! xcode-select -p >/dev/null 2>&1; then
            missing+=" Xcode Command Line Tools"
        fi
    fi
    if [[ -z $source_dir ]] || { [[ -z $binary ]] && ! command -v rustup >/dev/null 2>&1; }; then
        command -v curl >/dev/null 2>&1 || missing+=" curl"
    fi
}

report() {
    printf '  Platform     %s %s\n  Source       %s\n  Install      %s\n  Command      %s\n' \
        "$platform" "$(uname -m)" "$source_label" "$prefix" "$launcher"
    if [[ -n $missing ]]; then printf '  Missing     %s\n' "$missing"; fi
    if [[ -z $binary ]]; then
        if ! command -v rustup >/dev/null 2>&1; then
            printf '  Rust         Install rustup for this user\n'
        fi
        printf '  Build        Cargo with the source toolchain and lockfile\n'
    else
        printf '  Binary       %s\n' "$binary"
    fi
    if [[ $platform == Darwin ]]; then
        if mac_wezterm_available; then
            printf '  WezTerm      Reuse the installed application\n'
        elif ((skip_wezterm)); then
            printf '  WezTerm      Installation skipped\n'
        else
            printf '  WezTerm      Install with Homebrew\n'
            if ! command -v brew >/dev/null 2>&1; then
                printf '  Missing      Homebrew for WezTerm (or use --no-wezterm)\n'
            fi
        fi
    elif ! command -v wezterm >/dev/null 2>&1; then
        printf '  WezTerm      Optional, needed for --wezterm\n'
    fi
}

admin() {
    if [[ $(id -u) == 0 ]]; then "$@"; else sudo "$@"; fi
}

install_system_dependencies() {
    step "Installing missing system requirements"
    if [[ $platform == Darwin ]]; then
        if ! xcode-select -p >/dev/null 2>&1; then
            xcode-select --install
            die "Rerun after Command Line Tools finish installing."
        fi
        command -v brew >/dev/null 2>&1 || die "Install pkg-config (brew install pkg-config) and retry."
        brew install pkg-config
    elif command -v apt-get >/dev/null 2>&1; then
        admin apt-get update
        admin apt-get install -y build-essential pkg-config git curl ca-certificates
    elif command -v dnf >/dev/null 2>&1; then
        admin dnf install -y gcc gcc-c++ make pkgconf-pkg-config git curl ca-certificates
    elif command -v pacman >/dev/null 2>&1; then
        admin pacman -S --needed --noconfirm base-devel pkgconf git curl ca-certificates
    elif command -v zypper >/dev/null 2>&1; then
        admin zypper --non-interactive install gcc gcc-c++ make pkg-config git curl ca-certificates
    else
        die "Install the missing requirements with your system package manager and retry."
    fi
}

if [[ -t 1 ]]; then printf '\n\033[1;36m  FORGE CROFT\033[0m  /  Setup\n\n'
else printf '\n  FORGE CROFT  /  Setup\n\n'; fi
missing_system
report
if ((check)); then
    [[ -z $binary || -x $binary ]] || die "Binary is not executable: $binary"
    [[ -z $missing ]] || exit 1
    if [[ $platform == Darwin ]] && ((!skip_wezterm)) && ! mac_wezterm_available; then
        command -v brew >/dev/null 2>&1 || exit 1
    fi
    [[ -n $binary ]] || command -v rustup >/dev/null 2>&1
    exit $?
fi
if ((!yes)); then
    ( : </dev/tty ) 2>/dev/null || die "Use --yes in a non-interactive session."
    printf '\n  [1] Install / update   [2] Check only   [0] Exit\n' >/dev/tty
    read -r -p '  Select [1]: ' answer </dev/tty
    case "${answer:-1}" in
        1) ;;
        2) exit 0 ;;
        0) exit 0 ;;
        *) die "Unknown selection: $answer" ;;
    esac
fi
if [[ -n $missing ]]; then
    if ((!system_deps && !yes)); then
        read -r -p '  Install the missing system packages? [y/N] ' answer </dev/tty
        [[ $answer != [yY] ]] || system_deps=1
    fi
    ((system_deps)) || die "Install the missing requirements or pass --install-deps."
    install_system_dependencies
    missing_system
    [[ -z $missing ]] || die "Still missing:$missing"
fi
if [[ $platform == Darwin ]] && ((!skip_wezterm)) && ! mac_wezterm_available; then
    command -v brew >/dev/null 2>&1 ||
        die "Install Homebrew to install WezTerm, or rerun with --no-wezterm."
fi

mkdir -p "$prefix" "$command_dir"
prefix=$(cd "$prefix" && pwd -P)
command_dir=$(cd "$command_dir" && pwd -P)
launcher="$command_dir/forge-croft"
[[ $prefix != / && $prefix != "$HOME" && $HOME/ != "$prefix/"* ]] || die "Choose a dedicated installation directory."
if [[ -e $prefix/current || -L $prefix/current ]]; then
    [[ -f $prefix/current && ! -L $prefix/current ]] || die "Invalid release pointer: $prefix/current"
fi
if [[ -e $launcher || -L $launcher ]]; then
    owns_launcher ||
        die "A different command already exists at $launcher. Choose another --command-dir."
fi
lock="$prefix/.install-lock"
mkdir "$lock" 2>/dev/null || die "Another install owns $lock"
staging=""
launcher_tmp=""
cleanup() {
    [[ -z $staging ]] || rm -rf "$staging"
    [[ -z $launcher_tmp ]] || rm -f "$launcher_tmp"
    rmdir "$lock"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
staging=$(mktemp -d "$prefix/.staging.XXXXXXXX")
if [[ -f $prefix/.forge-owner ]]; then
    [[ ! -L $prefix/.forge-owner && $(cat "$prefix/.forge-owner") == "$launcher" ]] ||
        die "This directory belongs to another installation."
elif ! owns_launcher; then
    for path in releases demo build-cache forge-setup.sh config/croft state/croft cache/croft current .forge-owner .forge-private-xdg; do
        [[ ! -e $prefix/$path && ! -L $prefix/$path ]] || die "Existing installation data: $prefix/$path. Choose a dedicated --prefix."
    done
    if [[ ! -e $prefix/config && ! -e $prefix/state && ! -e $prefix/cache ]]; then
        : > "$prefix/.forge-private-xdg"
    fi
elif [[ -e $prefix/build-cache || -e $prefix/forge-setup.sh || -e $prefix/.forge-private-xdg ]]; then
    die "Cannot adopt a directory with an existing build-cache or forge-setup.sh."
fi
for path in config state cache releases .forge-owner; do
    [[ ! -L $prefix/$path ]] || die "Unexpected symlink: $prefix/$path"
done
printf '%s\n' "$launcher" > "$prefix/.forge-owner"
mkdir -p "$prefix/releases"

if [[ -z $source_dir ]]; then
    step "Downloading source from $repo ($ref)"
    curl -fLsS --retry 2 "https://codeload.github.com/$repo/tar.gz/$ref" -o "$staging/source.tar.gz"
    source_dir="$staging/source"
    mkdir "$source_dir"
    tar -xzf "$staging/source.tar.gz" -C "$source_dir" --strip-components=1
fi
[[ -f $source_dir/Cargo.toml && -f $source_dir/forge/installed-launcher.sh && -f $source_dir/forge/installer-doctor.sh ]] ||
    die "This source does not contain the Forge Croft installer."

if [[ -z $binary ]]; then
    if ! command -v rustup >/dev/null 2>&1; then
        step "Installing rustup for this user"
        curl -fLsS --retry 2 https://sh.rustup.rs -o "$staging/rustup.sh"
        sh "$staging/rustup.sh" -y --profile minimal --default-toolchain none --no-modify-path
    fi
    step "Building Croft"
    binary="$staging/croft"
    CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$prefix/build-cache}" FORGE_CROFT_BINARY="$binary" bash "$source_dir/forge/croft.sh" --build
fi
[[ -x $binary ]] || die "Binary is not executable: $binary"
version=$("$binary" --version) || die "Cannot run Croft on this platform: $binary"

if [[ $platform == Darwin ]] && ((!skip_wezterm)) && ! mac_wezterm_available; then
    step "Installing WezTerm with Homebrew"
    brew install --cask wezterm || die "WezTerm installation failed."
    mac_wezterm_available || die "WezTerm was installed but its executable could not be found."
fi

step "Installing $version"
app="$staging/app"
mkdir -p "$app/.forge/bin" "$app/forge" "$app/demo/src"
install -m 755 "$binary" "$app/.forge/bin/croft"
cp "$source_dir/forge/croft.sh" "$source_dir/forge/wezterm.lua" "$source_dir/forge/wezterm-check.lua" "$source_dir/forge/windows-launch.ps1" "$app/forge/"
cp -R "$source_dir/forge/fonts" "$source_dir/forge/profile" "$app/forge/"
cp "$source_dir/forge/demo/Cargo.toml" "$source_dir/forge/demo/Cargo.lock" "$source_dir/rust-toolchain.toml" "$app/demo/"
cp "$source_dir/forge/demo/src/main.rs" "$app/demo/src/"
cp -R "$source_dir/forge/demo/.vscode" "$app/demo/"
profile_check=$("$binary" --check-forge-profile "$app/forge/profile" "$staging") ||
    die "The binary could not validate the bundled Forge profile."
[[ $profile_check == *'[OK]   vim_mode = true'* ]] || die "Rebuild Croft from the same checkout: this binary does not verify Vim mode."
if [[ $platform == Darwin ]] && mac_wezterm_available; then
    source "$source_dir/forge/installer-doctor.sh"
    check_mac_shadow "$(find_wezterm)" "$app/forge"
fi

release="forge.${staging##*.}"
if [[ -f $prefix/current ]]; then
    IFS= read -r previous < "$prefix/current"
    if [[ $previous == forge.* && $previous != */* ]] &&
        diff -qr "$app" "$prefix/releases/$previous" >/dev/null 2>&1; then
        release="$previous"
    fi
fi
if [[ -d $app && $release == "forge.${staging##*.}" ]]; then
    [[ ! -e $prefix/releases/$release ]] || die "Release already exists at $prefix/releases/$release"
    mv "$app" "$prefix/releases/$release"
fi
app="$prefix/releases/$release"
if [[ ! -e $prefix/demo ]]; then cp -R "$app/demo" "$prefix/demo"; fi
mkdir -p "$prefix/config/croft"
for file in config.json keybindings.json; do
    if [[ ! -e $prefix/config/croft/$file && ! -L $prefix/config/croft/$file ]]; then
        cp "$app/forge/profile/$file" "$prefix/config/croft/$file"
    fi
done
launcher_tmp=$(mktemp "$command_dir/.forge-croft.XXXXXXXX")
{
    printf '#!/usr/bin/env bash\n# Forge Croft installed launcher\nprefix=%q\n' "$prefix"
    cat "$source_dir/forge/installer-doctor.sh" "$source_dir/forge/installed-launcher.sh"
} > "$launcher_tmp"
chmod 755 "$launcher_tmp"
cp "$source_dir/install.sh" "$staging/forge-setup.sh"
mv -f "$staging/forge-setup.sh" "$prefix/forge-setup.sh"
mv -f "$launcher_tmp" "$launcher"
printf '%s\n' "$release" > "$staging/current"
mv -f "$staging/current" "$prefix/current"

step "Ready | $version"
printf '  Demo         %q --demo\n  Current dir  %q .\n  Doctor       %q doctor\n' "$launcher" "$launcher" "$launcher"
printf '  Uninstall    %q uninstall\n' "$launcher"
if [[ $platform == Darwin ]] && mac_wezterm_available; then
    printf '  WezTerm      %q --wezterm --demo\n' "$launcher"
fi
case ":$PATH:" in
    *":$command_dir:"*) ;;
    *) printf '  Shell PATH   export PATH=%q:"$PATH"\n' "$command_dir" ;;
esac
