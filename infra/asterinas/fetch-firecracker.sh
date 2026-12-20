#!/bin/sh
# Fetch only the pinned Firecracker binary for the opt-in direct-kernel proof.
set -eu

repo_root="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
input_lock="$repo_root/infra/asterinas/inputs.lock"
output_dir="$repo_root/.out/asterinas-firecracker"
binary="$output_dir/bin/firecracker"

[ -f "$input_lock" ] || {
    printf 'firecracker-fetch: pinned input lock is missing: %s\n' "$input_lock" >&2
    exit 1
}
FIRECRACKER_VERSION=""
FIRECRACKER_BINARY_SHA256=""
. "$input_lock"
[ -n "$FIRECRACKER_VERSION" ] && [ -n "$FIRECRACKER_BINARY_SHA256" ] || {
    printf 'firecracker-fetch: inputs.lock must pin FIRECRACKER_VERSION and FIRECRACKER_BINARY_SHA256\n' >&2
    exit 1
}
case "$FIRECRACKER_VERSION" in
    v[0-9]*.[0-9]*.[0-9]*) ;;
    *) printf 'firecracker-fetch: invalid Firecracker version pin: %s\n' "$FIRECRACKER_VERSION" >&2; exit 1 ;;
esac

[ "$(uname -s)" = Linux ] || {
    printf 'firecracker-fetch: Firecracker requires a Linux host\n' >&2
    exit 1
}
[ "$(uname -m)" = x86_64 ] || {
    printf 'firecracker-fetch: Firecracker requires an x86_64 host, found %s\n' "$(uname -m)" >&2
    exit 1
}

if [ -x "$binary" ] && [ -f "$output_dir/firecracker.sha256" ] && \
   [ "$(sha256sum "$binary" | awk '{print $1}')" = "$FIRECRACKER_BINARY_SHA256" ] && \
   [ "$(cat "$output_dir/firecracker.sha256")" = "$FIRECRACKER_BINARY_SHA256" ] && \
   [ "$(cat "$output_dir/firecracker.version" 2>/dev/null || true)" = "$FIRECRACKER_VERSION" ]; then
    printf 'Firecracker %s is already installed at %s.\n' "$FIRECRACKER_VERSION" "$binary"
    exit 0
fi

for tool in curl tar sha256sum awk mktemp; do
    command -v "$tool" >/dev/null 2>&1 || {
        printf 'firecracker-fetch: required host command is missing: %s\n' "$tool" >&2
        exit 1
    }
done

mkdir -p "$repo_root/.work/tmp" "$output_dir/bin"
scratch="$(mktemp -d "$repo_root/.work/tmp/firecracker-fetch.XXXXXX")"
cleanup() { rm -rf "$scratch"; }
trap cleanup EXIT HUP INT TERM

archive_name="firecracker-${FIRECRACKER_VERSION}-x86_64.tgz"
release_base="https://github.com/firecracker-microvm/firecracker/releases/download/${FIRECRACKER_VERSION}"
curl --retry 3 --fail --location --silent --show-error \
    "$release_base/$archive_name" --output "$scratch/$archive_name"
member="release-${FIRECRACKER_VERSION}-x86_64/firecracker-${FIRECRACKER_VERSION}-x86_64"
tar -xzf "$scratch/$archive_name" -C "$scratch" "$member"
install_tmp="$binary.tmp.$$"
cp "$scratch/$member" "$install_tmp"
chmod 755 "$install_tmp"
actual_hash="$(sha256sum "$install_tmp" | awk '{print $1}')"
[ "$actual_hash" = "$FIRECRACKER_BINARY_SHA256" ] || {
    rm -f "$install_tmp"
    printf 'firecracker-fetch: binary checksum mismatch for %s: expected %s, found %s\n' \
        "$FIRECRACKER_VERSION" "$FIRECRACKER_BINARY_SHA256" "$actual_hash" >&2
    exit 1
}
"$install_tmp" --version | awk -v version="$FIRECRACKER_VERSION" 'index($0, version) { found = 1 } END { exit found ? 0 : 1 }' || {
    rm -f "$install_tmp"
    printf 'firecracker-fetch: downloaded binary does not report %s\n' "$FIRECRACKER_VERSION" >&2
    exit 1
}
mv -f "$install_tmp" "$binary"
printf '%s\n' "$FIRECRACKER_VERSION" > "$output_dir/firecracker.version.tmp"
mv -f "$output_dir/firecracker.version.tmp" "$output_dir/firecracker.version"
printf '%s\n' "$actual_hash" > "$output_dir/firecracker.sha256.tmp"
mv -f "$output_dir/firecracker.sha256.tmp" "$output_dir/firecracker.sha256"
printf 'Installed Firecracker %s at %s.\n' "$FIRECRACKER_VERSION" "$binary"
