# The installer prepends a Bash shebang and the installation path.
set -euo pipefail

if [[ ${0##*/} == zoxide ]]; then
    IFS= read -r release < "$prefix/current"
    valid_release "$release" || { echo 'Invalid Forge release. Rerun Setup.' >&2; exit 1; }
    exec "$prefix/releases/$release/.forge/bin/zoxide" "$@"
fi

if [[ ${1:-} == --help ]]; then
    printf '%s\n' 'Forge Croft' 'forge-croft [--wezterm] [DIRECTORY | --demo] | --shell [DIRECTORY] | --version | doctor [DIRECTORY] | uninstall [--yes]'
    exit 0
fi

if [[ ${1:-} == doctor || ${1:-} == --doctor ]]; then
    [[ $# -le 2 ]] || { printf '%s\n' 'Usage: forge-croft doctor [DIRECTORY]' >&2; exit 2; }
    forge_doctor "${2:-$PWD}"
    exit 0
fi

if [[ ${1:-} == uninstall ]]; then
    shift
    [[ $# == 0 || ( $# == 1 && $1 == --yes ) ]] || { echo 'Usage: forge-croft uninstall [--yes]' >&2; exit 2; }
    exec bash "$prefix/forge-setup.sh" --uninstall --prefix "$prefix" --command-dir "$(dirname -- "${BASH_SOURCE[0]}")" "$@"
fi

release="${FORGE_CROFT_RELEASE:-}"
if [[ -z $release ]]; then IFS= read -r release < "$prefix/current"; fi
if ! valid_release "$release"; then
    printf '%s\n' 'Invalid Forge Croft installation. Run the installer again.' >&2
    exit 1
fi
app="$prefix/releases/$release"
if [[ ${1:-} == --shell ]]; then
    launch_wezterm "$app" "$@"
fi
if [[ ${1:-} == --version ]]; then
    exec "$app/.forge/bin/croft" --version
fi

open_wezterm=0
if [[ ${1:-} == --wezterm ]]; then
    open_wezterm=1
    shift
fi
case "${1:-}" in
    --demo) project=() ;;
    --*) printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
    *)
        directory="${1:-$PWD}"
        [[ $directory == /* ]] || directory="$PWD/$directory"
        project=("$(cd -- "$directory" && pwd -P)")
        ;;
esac
[[ $# -le 1 ]] || { printf '%s\n' 'Specify one project directory.' >&2; exit 2; }

export FORGE_CROFT_DATA_DIR="$prefix"
export FORGE_CROFT_DEMO_DIR="$prefix/demo"
if ((open_wezterm)); then
    launch_wezterm "$app" "${project[@]+"${project[@]}"}"
fi
exec bash "$app/forge/croft.sh" "${project[@]+"${project[@]}"}"
