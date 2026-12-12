#!/bin/bash
set -euo pipefail

repository=$(cd "$(dirname "$0")/.." && pwd)
destination=$1
export MACOSX_DEPLOYMENT_TARGET=$2
arch=$(uname -m)
jobs=$(sysctl -n hw.logicalcpu)
zsign_version=1.1.3
openssl_version=4.1.0

case "$arch" in
    arm64|x86_64) openssl_target="darwin64-$arch-cc" ;;
    *) printf 'Unsupported Mac architecture: %s\n' "$arch" >&2; exit 1 ;;
esac

cache_dir="$repository/.build/wet-engine"
recipe=$(cat "$repository/Scripts/build-zsign.sh" "$repository/Scripts/zsign-password-stdin.patch" \
    "$repository/Scripts/zsign-wildcard-app-id.patch" | shasum -a 256 | cut -c1-12)
cache="$cache_dir/zsign-$zsign_version-openssl-$openssl_version-$arch-macos$MACOSX_DEPLOYMENT_TARGET-$recipe.tar"
mkdir -p "$cache_dir"

download() {
    local url=$1 sha256=$2 path=$3
    local cached="$repository/.build/wet-ios-engine/$4"
    if [[ -f "$cached" ]]; then
        cp "$cached" "$path"
    else
        curl --fail --silent --show-error --location --retry 3 "$url" --output "$path"
    fi
    printf '%s  %s\n' "$sha256" "$path" | shasum -a 256 -c -
}

run_build() {
    local label=$1
    shift
    printf 'Building %s…\n' "$label"
    if ! "$@" > "$work/build.log" 2>&1; then
        tail -n 80 "$work/build.log" >&2
        return 1
    fi
}

if [[ ! -f "$cache" ]]; then
    work=$(mktemp -d /tmp/wet-zsign.XXXXXX)
    staged_cache=$(mktemp "$cache_dir/.zsign.XXXXXX")
    trap 'rm -rf "$work"; rm -f "$staged_cache"' EXIT

    download "https://codeload.github.com/zhlynn/zsign/tar.gz/refs/tags/v$zsign_version" \
        a18493f399208dde3293efd753642cdda05e0506c3b05270ad6eb893d0a061af "$work/zsign.tar.gz" "zsign-$zsign_version.tar.gz"
    download "https://github.com/openssl/openssl/releases/download/openssl-$openssl_version/openssl-$openssl_version.tar.gz" \
        50c17baf54cb008f6ce42d50deb4b28050a1aad711636cabd4b241c7e90cc2fd "$work/openssl.tar.gz" "openssl-$openssl_version.tar.gz"

    tar -xzf "$work/zsign.tar.gz" -C "$work"
    tar -xzf "$work/openssl.tar.gz" -C "$work"
    zsign="$work/zsign-$zsign_version"
    openssl="$work/openssl-$openssl_version"
    patch --batch -p1 -d "$zsign" < "$repository/Scripts/zsign-password-stdin.patch"
    patch --batch -p1 -d "$zsign" < "$repository/Scripts/zsign-wildcard-app-id.patch"

    # Keep the legacy provider in libcrypto for certificates exported with older PKCS#12 encryption.
    (
        cd "$openssl"
        run_build 'OpenSSL configuration' ./Configure "$openssl_target" no-shared no-module no-tests no-docs no-apps no-autoload-config
    )
    run_build OpenSSL make -C "$openssl" -j "$jobs" build_libs
    # IPA archives use ZIP compression without MiniZip's optional password encryption.
    run_build zsign make -C "$zsign/build/macos" -j "$jobs" VERSION="$zsign_version" SYSTEM_MINIZIP=0 \
        CC='cc -DNOCRYPT' OPENSSL_INCLUDE="-I$openssl/include" OPENSSL_LIB="$openssl/libssl.a $openssl/libcrypto.a"

    payload="$work/payload"
    licenses="$payload/Resources/Licenses"
    mkdir -p "$payload/MacOS" "$licenses"
    install -m 755 "$zsign/bin/zsign" "$payload/MacOS/zsign"
    install -m 644 "$zsign/LICENSE" "$licenses/zsign.txt"
    install -m 644 "$openssl/LICENSE.txt" "$licenses/OpenSSL.txt"
    sed -n '1,/^\*\//p' "$zsign/src/third-party/zlib/zlib.h" > "$licenses/zlib.txt"
    sed -n '1,/^\*\//p' "$zsign/src/third-party/minizip/unzip.h" > "$licenses/MiniZip.txt"

    tar -cf "$staged_cache" -C "$payload" MacOS Resources
    mv -f "$staged_cache" "$cache"
fi

tar -xf "$cache" -C "$destination"
