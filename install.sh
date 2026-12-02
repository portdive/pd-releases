#!/bin/sh
# Install the pinned portdive CLI from its GitHub release mirror.
set -eu

release_repo='portdive/pd-releases'
release_tag='pd-v0.16.1-alpha.3'
# Official SHA-256 values for the published release assets.
macos_sha='4612e3a5551039e310790092d7d2f57031b2c742e32f066040b818a78387f6e0'
amd64_sha='d0f6775b22519234338e145808147a09f2ca350277c8c30315c336a547518bf2'
arm64_sha='285a8243aff52ff03cee8865e4e95d94ffa35b510336b4b91a8dd0c261c5de98'

fail() {
    printf 'pd install: %s\n' "$1" >&2
    exit 1
}

usage() {
    cat <<'HELP'
Usage: sh install.sh [--public] [--verify-only] [--bin-dir ABSOLUTE_PATH]

Install the pinned portdive CLI for the current user on macOS or glibc Linux.
Use --public for anonymous download from the published release.

  --public       Download the published release over HTTPS with curl.
  --verify-only  Download and verify the release in temporary storage only.
  --bin-dir      Override PD_INSTALL_DIR or the default ~/.local/bin.
  --help         Show this message.

The installer does not run pd or edit shell or portdive configuration.
On macOS it verifies the signed package and extracts its signed CLI without
running Apple's system-wide Installer or requiring admin access.
HELP
}

need() {
    command -v "$1" >/dev/null 2>&1 || fail "$1 is required."
}

check_glibc() {
    libc=$(getconf GNU_LIBC_VERSION 2>/dev/null) ||
        fail 'The pinned Linux builds require glibc 2.34 or later.'
    case "$libc" in
        'glibc '*) version=${libc#glibc } ;;
        *) fail 'The pinned Linux builds require glibc 2.34 or later.' ;;
    esac
    case "$version" in
        *.*) ;;
        *) fail 'Could not determine the installed glibc version.' ;;
    esac
    major=${version%%.*}
    remainder=${version#*.}
    minor=${remainder%%.*}
    case "$major" in
        '' | *[!0-9]*) fail 'Could not determine the installed glibc version.' ;;
    esac
    case "$minor" in
        '' | *[!0-9]*) fail 'Could not determine the installed glibc version.' ;;
    esac
    if [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 34 ]; }; then
        fail 'The pinned Linux builds require glibc 2.34 or later.'
    fi
}

cleanup() {
    if [ -n "$target_stage" ]; then
        rm -rf "$target_stage"
    fi
    if [ -n "$scratch" ]; then
        rm -rf "$scratch"
    fi
}

verify_only=0
public=0
bin_dir=${PD_INSTALL_DIR:-}
while [ "$#" -gt 0 ]; do
    case "$1" in
        --public) public=1 ;;
        --verify-only) verify_only=1 ;;
        --bin-dir)
            [ "$#" -ge 2 ] && [ -n "$2" ] || fail '--bin-dir needs an absolute path.'
            bin_dir=$2
            shift
            ;;
        --help | -h) usage; exit 0 ;;
        *) fail 'Unknown option. See --help.' ;;
    esac
    shift
done

if [ "$public" -eq 1 ]; then
    need curl
else
    need gh
    GH_HOST=github.com GH_PROMPT_DISABLED=1 gh auth status --active --hostname github.com >/dev/null 2>&1 ||
        GH_HOST=github.com GH_PROMPT_DISABLED=1 gh auth status --hostname github.com >/dev/null 2>&1 ||
        fail 'Authenticate GitHub CLI first with gh auth login --hostname github.com.'
fi

platform=$(uname -s)/$(uname -m)
case "$platform" in
    Darwin/arm64 | Darwin/x86_64)
        asset=portdive-pd-macos-universal.pkg
        expected=$macos_sha
        need /usr/sbin/pkgutil
        need /usr/bin/codesign
        ;;
    Linux/x86_64 | Linux/amd64)
        asset=portdive-pd-linux-amd64.tar.gz
        expected=$amd64_sha
        need tar
        if [ "$verify_only" -eq 0 ]; then check_glibc; fi
        ;;
    Linux/aarch64 | Linux/arm64)
        asset=portdive-pd-linux-arm64.tar.gz
        expected=$arm64_sha
        need tar
        if [ "$verify_only" -eq 0 ]; then check_glibc; fi
        ;;
    *) fail 'Supported hosts are macOS and Linux on AMD64 or ARM64.' ;;
esac
need mktemp
if command -v sha256sum >/dev/null 2>&1; then
    hash_file() { sha256sum < "$1"; }
elif command -v shasum >/dev/null 2>&1; then
    hash_file() { shasum -a 256 < "$1"; }
else
    fail 'sha256sum or shasum is required.'
fi

if [ "$verify_only" -eq 0 ]; then
    if [ -z "$bin_dir" ]; then
        [ -n "${HOME:-}" ] || fail 'Set HOME or provide --bin-dir.'
        bin_dir=$HOME/.local/bin
    fi
    case "$bin_dir" in
        /*) ;;
        *) fail 'The installation directory must be an absolute path.' ;;
    esac
    while [ "$bin_dir" != / ] && [ "${bin_dir%/}" != "$bin_dir" ]; do
        bin_dir=${bin_dir%/}
    done
fi

temp_root=${TMPDIR:-/tmp}
case "$temp_root" in
    /*) ;;
    *) fail 'TMPDIR must be an absolute path.' ;;
esac
scratch=''
target_stage=''
trap cleanup 0
trap 'exit 1' 1 2 15
umask 077
scratch=$(mktemp -d "$temp_root/pd-install.XXXXXXXX") ||
    fail 'Could not create secure temporary download storage.'
printf 'Downloading %s from %s at %s.\n' "$asset" "$release_repo" "$release_tag"
download=$scratch/$asset
if [ "$public" -eq 1 ]; then
    url="https://github.com/$release_repo/releases/download/$release_tag/$asset"
    # Disable the default curl config before any other option. Keep GitHub
    # credentials out of this process and allow HTTPS redirects only.
    (
        unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN
        curl --disable --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
            --tlsv1.2 --output "$download" "$url"
    ) >/dev/null 2>&1 || fail 'Could not download the pinned public release. Check that the release and asset are public.'
else
    GH_HOST=github.com GH_PROMPT_DISABLED=1 gh release download "$release_tag" \
        --repo "$release_repo" --pattern "$asset" --dir "$scratch" >/dev/null 2>&1 ||
        fail 'Could not download the pinned release. Check GitHub CLI access and asset availability.'
fi
[ -f "$download" ] && [ ! -L "$download" ] ||
    fail 'The requested release asset was not downloaded as a regular file.'
sum=$(hash_file "$download") || fail 'Could not hash the release asset.'
actual=${sum%%[[:space:]]*}
[ "$actual" = "$expected" ] || fail 'The release asset SHA-256 does not match the pinned official digest.'

case "$platform" in
    Darwin/*)
        /usr/sbin/pkgutil --check-signature "$download" >/dev/null 2>&1 ||
            fail 'Apple could not verify the package signature.'
        /usr/sbin/pkgutil --expand-full "$download" "$scratch/package" >/dev/null 2>&1 ||
            fail 'Could not expand the signed package.'
        binary=$scratch/package/portdive-pd-component.pkg/Payload/usr/local/bin/pd
        [ -f "$binary" ] && [ ! -L "$binary" ] && [ -s "$binary" ] ||
            fail 'The signed package does not contain its expected CLI payload.'
        /usr/bin/codesign --verify --strict --all-architectures             --requirement '=anchor apple generic and certificate leaf[subject.OU] = "ACLZR4MZ6J"'             "$binary" >/dev/null 2>&1 || fail 'The CLI payload does not match its Developer ID signature.'
        ;;
    Linux/*)
        members=$(tar -tzf "$download") || fail 'Could not read the pinned Linux archive.'
        [ "$members" = pd ] || fail 'The pinned Linux archive does not contain exactly the expected pd member.'
        binary=$scratch/pd
        tar -xOzf "$download" pd > "$binary" || fail 'Could not extract the pinned CLI payload.'
        [ -s "$binary" ] || fail 'The extracted Linux CLI payload is empty.'
        ;;
esac

printf 'Verified %s (sha256 %s).\n' "$asset" "$actual"
if [ "$verify_only" -eq 1 ]; then
    exit 0
fi

[ ! -L "$bin_dir" ] || fail 'Refusing a symbolic-link installation directory.'
mkdir -p "$bin_dir" || fail 'Could not create the installation directory.'
[ -d "$bin_dir" ] && [ -w "$bin_dir" ] || fail 'The installation directory must be writable.'
destination=$bin_dir/pd
[ ! -L "$destination" ] || fail 'Refusing to overwrite a symbolic-link pd installation.'
if [ -e "$destination" ] && [ ! -f "$destination" ]; then
    fail 'The existing pd destination is not a regular file.'
fi
target_stage=$(mktemp -d "$bin_dir/.pd-install.XXXXXXXX") ||
    fail 'Could not create a staging directory on the installation filesystem.'
cp "$binary" "$target_stage/pd" && chmod 755 "$target_stage/pd" ||
    fail 'Could not stage the verified binary.'
# Same-filesystem rename over the filename pd, never copy into the final file.
mv -f "$target_stage/pd" "$bin_dir/" || fail 'Could not replace the pd executable.'

printf 'Installed %s at %s.\n' "$release_tag" "$destination"
case ":${PATH:-}:" in
    *":$bin_dir:"* | *":${bin_dir%/}/:"*) ;;
    *) printf 'Use the full path above or add the installation directory to your PATH.\n' ;;
esac
