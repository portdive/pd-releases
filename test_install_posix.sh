#!/bin/sh
# Offline synthetic integration checks. Deliberately never invoke the installed CLI.
set -eu

src=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/pd-install-test.XXXXXXXX")
finish() {
    status=$?
    trap - 0
    if [ "$status" -ne 0 ]; then
        for log in stdout stderr trace; do
            [ -s "$scratch/$log" ] || continue
            printf 'Last installer %s (synthetic fixture):\n' "$log" >&2
            cat "$scratch/$log" >&2
        done
    fi
    rm -rf "$scratch"
    exit "$status"
}
trap finish 0
trap 'exit 1' 1 2 15
mkdir "$scratch/stubs" "$scratch/src" "$scratch/tmp"
expected_tag=pd-v0.16.1-alpha.3
export PATH="$scratch/stubs:$PATH" TMPDIR="$scratch/tmp"
export PD_TEST_ARCH=x86_64 PD_TEST_LIBC='glibc 2.34'
export PD_TEST_AUTH=yes PD_TEST_CORRUPT=no PD_TEST_MV_FAIL=no PD_TEST_CURL_FAIL=no PD_TEST_AUTH_DOWNLOAD_FAIL=no
export PD_TEST_TRACE="$scratch/trace" PD_TEST_ASSETS="$scratch/src"

printf 'synthetic cli, never execute\n' > "$scratch/src/pd"
for arch in amd64 arm64; do
    tar -czf "$scratch/src/portdive-pd-linux-$arch.tar.gz" -C "$scratch/src" pd
done
if command -v sha256sum >/dev/null 2>&1; then
    hash() { sha256sum < "$1"; }
else
    hash() { shasum -a 256 < "$1"; }
fi
amd64=$(hash "$scratch/src/portdive-pd-linux-amd64.tar.gz")
arm64=$(hash "$scratch/src/portdive-pd-linux-arm64.tar.gz")
# The tested copy differs only in the two digest literals for synthetic files.
sed -e "s/^amd64_sha=.*/amd64_sha='${amd64%% *}'/" -e "s/^arm64_sha=.*/arm64_sha='${arm64%% *}'/" \
    "$src/install.sh" > "$scratch/install.sh"

cat > "$scratch/stubs/gh" <<'STUB'
#!/bin/sh
set -eu
[ "$GH_HOST" = github.com ] && [ "$GH_PROMPT_DISABLED" -eq 1 ]
case "$1:$2" in
    auth:status)
        printf 'auth\n' >> "$PD_TEST_TRACE"
        printf 'fixture-response-body\n' >&2
        [ "$PD_TEST_AUTH" = yes ]
        ;;
    release:download)
        printf 'download\n' >> "$PD_TEST_TRACE"
        [ "$PD_TEST_AUTH_DOWNLOAD_FAIL" = no ] || exit 1
        [ "$3" = pd-v0.16.1-alpha.3 ] && [ "$4" = --repo ] && [ "$5" = portdive/pd-releases ] &&
            [ "$6" = --pattern ] && [ "$8" = --dir ]
        printf '%s\n' "$7" >> "$PD_TEST_TRACE"
        if [ "$PD_TEST_CORRUPT" = yes ]; then
            printf 'bad hash\n' > "$9/$7"
        else
            cp "$PD_TEST_ASSETS/$7" "$9/$7"
        fi
        printf 'fixture-response-body\n'
        ;;
    *) exit 99 ;;
esac
STUB
cat > "$scratch/stubs/curl" <<'STUB'
#!/bin/sh
set -eu
[ -z "${GH_TOKEN+x}${GITHUB_TOKEN+x}${GH_ENTERPRISE_TOKEN+x}${GITHUB_ENTERPRISE_TOKEN+x}" ]
[ "$1" = --disable ] && [ "$2" = --fail ] && [ "$3" = --silent ] &&
    [ "$4" = --show-error ] && [ "$5" = --location ] && [ "$6" = --proto ] &&
    [ "$7" = '=https' ] && [ "$8" = --proto-redir ] && [ "$9" = '=https' ]
shift 9
[ "$#" -eq 4 ] && [ "$1" = --tlsv1.2 ] && [ "$2" = --output ]
asset=portdive-pd-linux-amd64.tar.gz
[ "$4" = "https://github.com/portdive/pd-releases/releases/download/pd-v0.16.1-alpha.3/$asset" ]
printf 'public\n' >> "$PD_TEST_TRACE"
[ "$PD_TEST_CURL_FAIL" = no ] || exit 1
if [ "$PD_TEST_CORRUPT" = yes ]; then
    printf 'bad public hash\n' > "$3"
else
    cp "$PD_TEST_ASSETS/$asset" "$3"
fi
STUB
cat > "$scratch/stubs/uname" <<'STUB'
#!/bin/sh
case "$1" in
    -s) printf 'Linux\n' ;;
    -m) printf '%s\n' "$PD_TEST_ARCH" ;;
    *) exit 99 ;;
esac
STUB
cat > "$scratch/stubs/getconf" <<'STUB'
#!/bin/sh
[ "$1" = GNU_LIBC_VERSION ] || exit 99
printf '%s\n' "$PD_TEST_LIBC"
STUB
cat > "$scratch/stubs/mv" <<'STUB'
#!/bin/sh
[ "$PD_TEST_MV_FAIL" = no ] || exit 1
command -p mv "$@"
STUB
chmod 700 "$scratch/stubs/"*

check() {
    "${PD_TEST_SHELL:-sh}" "$scratch/install.sh" "$@" > "$scratch/stdout" 2> "$scratch/stderr"
}
expect_failure() {
    if check "$@"; then
        printf 'Expected installer failure.\n' >&2
        exit 1
    fi
}
clean_scratch() {
    [ -z "$(ls -A "$TMPDIR")" ]
}

install_dir="$scratch/test bin"
PD_TEST_AUTH=no
expect_failure --verify-only
grep -q 'Authenticate GitHub CLI' "$scratch/stderr"
! grep -q 'download' "$PD_TEST_TRACE"
! grep -q 'fixture-response-body' "$scratch/stderr"
clean_scratch

PD_TEST_AUTH=yes
check --verify-only --bin-dir "$install_dir"
[ ! -e "$install_dir" ]
grep -q 'Verified portdive-pd-linux-amd64.tar.gz' "$scratch/stdout"
! grep -q 'fixture-response-body' "$scratch/stdout"
clean_scratch

PD_TEST_ARCH=aarch64
check --verify-only
grep -q 'portdive-pd-linux-arm64.tar.gz' "$PD_TEST_TRACE"
[ ! -e "$install_dir" ]
clean_scratch
PD_TEST_ARCH=x86_64

PD_TEST_LIBC='glibc 2.33'
expect_failure --bin-dir "$install_dir"
grep -q 'glibc 2.34 or later' "$scratch/stderr"
[ ! -e "$install_dir" ]
PD_TEST_LIBC='glibc 2.34'

mkdir "$install_dir"
printf 'existing cli\n' > "$install_dir/pd"
PD_TEST_CORRUPT=yes
expect_failure --bin-dir "$install_dir"
grep -q 'pinned official digest' "$scratch/stderr"
grep -q 'existing cli' "$install_dir/pd"
clean_scratch
PD_TEST_CORRUPT=no

PD_TEST_MV_FAIL=yes
expect_failure --bin-dir "$install_dir"
grep -q 'existing cli' "$install_dir/pd"
[ "$(ls -A "$install_dir")" = pd ]
clean_scratch
PD_TEST_MV_FAIL=no
check --bin-dir "$install_dir"
cmp "$scratch/src/pd" "$install_dir/pd"
[ -x "$install_dir/pd" ]
grep -q "Installed $expected_tag" "$scratch/stdout"
[ "$(ls -A "$install_dir")" = pd ]
clean_scratch

rm "$install_dir/pd"
printf 'unrelated file\n' > "$scratch/unrelated"
ln -s "$scratch/unrelated" "$install_dir/pd"
expect_failure --bin-dir "$install_dir"
grep -q 'symbolic-link pd installation' "$scratch/stderr"
grep -q 'unrelated file' "$scratch/unrelated"
[ -L "$install_dir/pd" ]
clean_scratch

# Public retrieval is opt-in. The authenticated download failure must not try curl.
: > "$PD_TEST_TRACE"
PD_TEST_AUTH_DOWNLOAD_FAIL=yes
expect_failure --verify-only
grep -q 'pinned release' "$scratch/stderr"
grep -q '^download$' "$PD_TEST_TRACE"
! grep -q '^public$' "$PD_TEST_TRACE"
PD_TEST_AUTH_DOWNLOAD_FAIL=no
clean_scratch

# Build a PATH with the needed host tools and no gh, even if gh is installed system-wide.
public_tools=$scratch/public-tools
mkdir "$public_tools"
# GNU tar invokes gzip as a separate program when reading compressed archives.
for tool in cp gzip mkdir mktemp rm tar; do
    ln -s "$(command -v "$tool")" "$public_tools/$tool"
done
if command -v sha256sum >/dev/null 2>&1; then
    ln -s "$(command -v sha256sum)" "$public_tools/sha256sum"
else
    ln -s "$(command -v shasum)" "$public_tools/shasum"
fi
for tool in uname curl; do
    ln -s "$scratch/stubs/$tool" "$public_tools/$tool"
done
run_shell=$(command -v "${PD_TEST_SHELL:-sh}")
public_check() {
    PATH="$public_tools" GH_TOKEN=synthetic GITHUB_TOKEN=synthetic \
        GH_ENTERPRISE_TOKEN=synthetic GITHUB_ENTERPRISE_TOKEN=synthetic \
        "$run_shell" "$scratch/install.sh" "$@" > "$scratch/stdout" 2> "$scratch/stderr"
}
expect_public_failure() {
    if public_check "$@"; then
        printf 'Expected public installer failure.\n' >&2
        exit 1
    fi
}

: > "$PD_TEST_TRACE"
public_check --public --verify-only --bin-dir "$scratch/public destination"
[ ! -e "$scratch/public destination" ]
[ "$(cat "$PD_TEST_TRACE")" = public ]
grep -q 'Verified portdive-pd-linux-amd64.tar.gz' "$scratch/stdout"
clean_scratch

PD_TEST_CURL_FAIL=yes
expect_public_failure --public --verify-only --bin-dir "$scratch/public destination"
grep -q 'pinned public release' "$scratch/stderr"
[ ! -e "$scratch/public destination" ]
clean_scratch
PD_TEST_CURL_FAIL=no

PD_TEST_CORRUPT=yes
expect_public_failure --public --verify-only --bin-dir "$scratch/public destination"
grep -q 'pinned official digest' "$scratch/stderr"
[ ! -e "$scratch/public destination" ]
clean_scratch

printf 'POSIX installer checks passed.\n'
