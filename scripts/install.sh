#!/bin/sh
# Install CatchMouse for macOS from GitHub Releases.
#
#   curl -fsSL https://raw.githubusercontent.com/AugustoAleGon/CatchMouse/main/scripts/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/AugustoAleGon/CatchMouse/main/scripts/install.sh | sh -s -- --dir "$HOME/Applications"
#
# Environment variables:
#   CATCHMOUSE_VERSION         Release tag or "latest" (default: latest)
#   CATCHMOUSE_INSTALL_DIR     Install directory (default: /Applications)
#   CATCHMOUSE_OPEN            Set to 0 to skip opening CatchMouse (default: 1)
#   CATCHMOUSE_REPO            GitHub repository (default: AugustoAleGon/CatchMouse)
#   CATCHMOUSE_ASSET_BASE_URL  Override download base URL (for mirrors or tests)
set -eu

APP_NAME="CatchMouse.app"
ASSET_NAME="CatchMouse-universal.zip"
CHECKSUMS_NAME="SHA256SUMS.txt"
BUNDLE_ID="io.github.AugustoAleGon.CatchMouse"

tmpdir=""
staged_dest=""
use_sudo=0

interactive=false
reset=""
bold=""
muted=""
green=""
red=""

init_colors() {
    if [ -t 2 ] && [ "${TERM:-}" != "dumb" ]; then
        interactive=true
        if [ -z "${NO_COLOR:-}" ]; then
            reset=$(printf '\033[0m')
            bold=$(printf '\033[1m')
            muted=$(printf '\033[2m')
            green=$(printf '\033[32m')
            red=$(printf '\033[31m')
        fi
    fi
}

step() {
    if "$interactive"; then
        printf '\r\033[2K%s%s%s\n' "$muted" "$1" "$reset" >&2
    else
        printf '%s\n' "$1" >&2
    fi
}

die() {
    printf '%sError:%s %s\n' "$red" "$reset" "$1" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Install CatchMouse for macOS (universal Intel + Apple Silicon, macOS 12+).

Usage:
  install.sh [options]

Options:
  -v, --version <ver>   Install a specific release version (e.g. v2.0.1 or latest)
  -d, --dir <path>      Install directory (default: /Applications)
      --no-open         Do not launch CatchMouse after installing
  -h, --help            Show this help message

Environment variables:
  CATCHMOUSE_VERSION        Release version or "latest" (default: latest)
  CATCHMOUSE_INSTALL_DIR    Install directory (default: /Applications)
  CATCHMOUSE_OPEN           Set to 0 to skip launching CatchMouse (default: 1)
  CATCHMOUSE_REPO           GitHub repository (default: AugustoAleGon/CatchMouse)
EOF
}

run_as_owner() {
    if [ "$use_sudo" -eq 1 ]; then
        sudo "$@"
    else
        "$@"
    fi
}

cleanup() {
    if [ -n "$tmpdir" ] && [ -d "$tmpdir" ]; then
        rm -rf "$tmpdir"
    fi
    if [ -n "$staged_dest" ] && [ -e "$staged_dest" ]; then
        run_as_owner rm -rf "$staged_dest" >/dev/null 2>&1 || true
    fi
}

nearest_existing_dir() {
    path="$1"
    while [ ! -e "$path" ] && [ "$path" != "/" ]; do
        path=$(dirname -- "$path")
    done
    printf '%s\n' "$path"
}

# Retry transient network/HTTP errors (000, 408, 429, 5xx) with 1s, 2s, 4s backoff.
backoff() {
    status="$1"
    attempt="$2"
    base_delay="${CATCHMOUSE_RETRY_BASE_DELAY:-1}"
    case "$status" in
        408 | 429) ;;
        4??) return 1 ;;
    esac
    if [ "$attempt" -ge 4 ]; then
        return 1
    fi
    delay=$((base_delay << (attempt - 1)))
    if [ "$delay" -gt 0 ]; then
        sleep "$delay"
    fi
    return 0
}

# Fetch URL ($1) to file ($2) with optional Accept header ($3).
# Returns 0 on 2xx, 44 on HTTP 404, 1 on other failures.
fetch() {
    url="$1"
    out="$2"
    accept="${3:-*/*}"

    case "$url" in
        file://*)
            if curl -fsSL "$url" -o "$out" 2>/dev/null; then
                return 0
            fi
            return 44
            ;;
    esac

    attempt=1
    while :; do
        code=0
        case "$url" in
            https://*)
                status=$(curl -sSL --proto '=https' --tlsv1.2 -H "Accept: $accept" -w '%{http_code}' "$url" -o "$out") || code=$?
                ;;
            *)
                status=$(curl -sSL -H "Accept: $accept" -w '%{http_code}' "$url" -o "$out") || code=$?
                ;;
        esac
        case "$code:$status" in
            0:2??) return 0 ;;
        esac
        backoff "$status" "$attempt" || break
        attempt=$((attempt + 1))
    done

    if [ "$code" -ne 0 ]; then
        return 1
    fi
    case "$status" in
        404) return 44 ;;
        *)
            printf 'GET %s returned HTTP %s\n' "$url" "$status" >&2
            return 1
            ;;
    esac
}

resolve_latest_tag() {
    repo="$1"
    index_file="${tmpdir}/latest.json"
    fetch_status=0
    fetch "https://github.com/${repo}/releases/latest" "$index_file" "application/json" || fetch_status=$?
    if [ "$fetch_status" -eq 44 ]; then
        die "No published releases found for ${repo}."
    elif [ "$fetch_status" -ne 0 ]; then
        die "Could not resolve the latest CatchMouse release from GitHub."
    fi

    tag=$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$index_file" | head -n 1)
    case "$tag" in
        '' | *[!A-Za-z0-9._-]*)
            die "Could not parse latest release tag from GitHub response."
            ;;
    esac
    printf '%s\n' "$tag"
}

quit_running_app() {
    if [ "${CATCHMOUSE_SKIP_QUIT:-0}" = "1" ]; then
        return 0
    fi
    if ! pgrep -x CatchMouse >/dev/null 2>&1; then
        return 0
    fi

    step "Quitting running CatchMouse..."
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -x CatchMouse >/dev/null 2>&1 || return 0
        sleep 0.2
    done

    pkill -x CatchMouse >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5; do
        pgrep -x CatchMouse >/dev/null 2>&1 || return 0
        sleep 0.2
    done
}

main() {
    init_colors

    repo="${CATCHMOUSE_REPO:-AugustoAleGon/CatchMouse}"
    version="${CATCHMOUSE_VERSION:-latest}"
    install_dir="${CATCHMOUSE_INSTALL_DIR:-/Applications}"
    open_after_install="${CATCHMOUSE_OPEN:-1}"
    asset_base_url="${CATCHMOUSE_ASSET_BASE_URL:-}"

    while [ $# -gt 0 ]; do
        case "$1" in
            -v | --version)
                [ $# -ge 2 ] || die "$1 requires a value."
                version="$2"
                shift 2
                ;;
            -d | --dir)
                [ $# -ge 2 ] || die "$1 requires a value."
                install_dir="$2"
                shift 2
                ;;
            --no-open)
                open_after_install=0
                shift
                ;;
            -h | --help)
                usage
                exit 0
                ;;
            *)
                printf 'Unknown option: %s\n' "$1" >&2
                usage >&2
                exit 1
                ;;
        esac
    done

    [ "$(uname -s)" = "Darwin" ] || die "CatchMouse only supports macOS."

    macos_version=$(sw_vers -productVersion)
    macos_major="${macos_version%%.*}"
    if [ "$macos_major" -lt 12 ]; then
        die "CatchMouse requires macOS 12 Monterey or later (found macOS ${macos_version})."
    fi

    [ -n "$install_dir" ] || die "Install directory cannot be empty."
    while [ "${install_dir%/}" != "$install_dir" ] && [ "$install_dir" != "/" ]; do
        install_dir="${install_dir%/}"
    done
    case "$install_dir" in
        /*) ;;
        *) install_dir="$(pwd -P)/${install_dir}" ;;
    esac

    trap cleanup EXIT
    trap 'printf "\n" >&2; exit 130' INT
    trap 'printf "\n" >&2; exit 143' TERM

    tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/catchmouse-install.XXXXXX")

    if [ -n "$asset_base_url" ]; then
        while [ "${asset_base_url%/}" != "$asset_base_url" ] && [ "$asset_base_url" != "/" ]; do
            asset_base_url="${asset_base_url%/}"
        done
        base_url="$asset_base_url"
        tag="$version"
    elif [ "$version" = "latest" ]; then
        step "Finding latest CatchMouse release..."
        tag=$(resolve_latest_tag "$repo")
        base_url="https://github.com/${repo}/releases/download/${tag}"
    else
        case "$version" in
            v*) tag="$version" ;;
            *) tag="v${version}" ;;
        esac
        case "$tag" in
            '' | *[!A-Za-z0-9._-]*)
                die "Invalid release version: ${version}"
                ;;
        esac
        base_url="https://github.com/${repo}/releases/download/${tag}"
    fi

    step "Fetching checksums for CatchMouse ${tag}..."
    fetch_status=0
    fetch "${base_url}/${CHECKSUMS_NAME}" "${tmpdir}/${CHECKSUMS_NAME}" || fetch_status=$?
    if [ "$fetch_status" -eq 44 ]; then
        die "Release ${tag} was not found or is missing ${CHECKSUMS_NAME}."
    elif [ "$fetch_status" -ne 0 ]; then
        die "Could not download ${CHECKSUMS_NAME} for CatchMouse ${tag}."
    fi

    expected_sha=$(tr -d '\r' < "${tmpdir}/${CHECKSUMS_NAME}" | awk -v target="$ASSET_NAME" '{ f = $2; sub(/^\*/, "", f); if (f == target) { print tolower($1); exit } }')
    case "$expected_sha" in
        *[!0-9a-f]*) expected_sha="" ;;
    esac
    if [ "${#expected_sha}" -ne 64 ]; then
        die "Could not find a valid SHA-256 checksum for ${ASSET_NAME} in ${CHECKSUMS_NAME}."
    fi

    step "Downloading CatchMouse ${tag}..."
    fetch_status=0
    fetch "${base_url}/${ASSET_NAME}" "${tmpdir}/${ASSET_NAME}" || fetch_status=$?
    if [ "$fetch_status" -eq 44 ]; then
        die "Release ${tag} is missing ${ASSET_NAME}."
    elif [ "$fetch_status" -ne 0 ]; then
        die "Could not download ${ASSET_NAME} for CatchMouse ${tag}."
    fi

    step "Verifying SHA-256 checksum and signature..."
    actual_sha=$(shasum -a 256 "${tmpdir}/${ASSET_NAME}" | awk '{ print tolower($1) }')
    if [ "$actual_sha" != "$expected_sha" ]; then
        die "Checksum mismatch for ${ASSET_NAME} (expected ${expected_sha}, got ${actual_sha})."
    fi

    ditto -x -k "${tmpdir}/${ASSET_NAME}" "${tmpdir}/extract"
    extracted_app="${tmpdir}/extract/${APP_NAME}"
    [ -d "$extracted_app" ] || die "Archive did not contain ${APP_NAME}."

    codesign --verify --deep --strict "$extracted_app"

    installed_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${extracted_app}/Contents/Info.plist")

    dest="${install_dir}/${APP_NAME}"
    check_dir=$(nearest_existing_dir "$install_dir")
    if [ ! -w "$check_dir" ] || { [ -e "$dest" ] && [ ! -w "$dest" ]; }; then
        use_sudo=1
        if ! sudo -n true >/dev/null 2>&1 && [ ! -r /dev/tty ]; then
            die "Cannot write to ${install_dir} without sudo. Re-run with --dir \"\$HOME/Applications\" or from an interactive terminal."
        fi
        step "Administrator privileges are required to install into ${install_dir}."
    fi

    quit_running_app

    step "Installing CatchMouse ${installed_version} to ${dest}..."
    staged_dest="${install_dir}/.${APP_NAME}.tmp.$$"
    run_as_owner mkdir -p "$install_dir"
    run_as_owner rm -rf "$staged_dest"
    run_as_owner ditto "$extracted_app" "$staged_dest"
    run_as_owner rm -rf "$dest"
    run_as_owner mv "$staged_dest" "$dest"
    staged_dest=""

    printf '%sInstalled CatchMouse %s%s to %s\n' "$green$bold" "$installed_version" "$reset" "$dest" >&2

    if [ "$open_after_install" = "1" ]; then
        step "Opening CatchMouse..."
        open "$dest"
    fi
}

main "$@"
