#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
platform=$1
architectures=$2
destination=$3
deployment=$4
sdk=$(xcrun --sdk "$platform" --show-sdk-path)
compiler=$(xcrun --sdk "$platform" --find clang)
cpp=$(xcrun --sdk "$platform" --find clang++)
jobs=$(sysctl -n hw.logicalcpu)

cache="$root/../.build/wet-ios-engine"
wildcard_patch="$root/../Scripts/zsign-wildcard-app-id.patch"
mkdir -p "$cache" "$(dirname "$destination")"
recipe=$({
    shasum -a 256 "$0" "$root/Scripts/zsign-embedded.patch" "$wildcard_patch" "$root/Bridge/WetSignEngine.h" "$root/Bridge/WetSignEngine.mm"
    printf '%s\n' "$sdk" "$deployment"
    "$compiler" --version
} | shasum -a 256 | awk '{ print substr($1, 1, 16) }')

scratch=$(mktemp -d /tmp/wet-sign-mobile.XXXXXX)
trap 'rm -rf "$scratch"' EXIT

source_archive() {
    local path="$cache/$1" url=$2 sha=$3
    if [[ ! -f "$path" ]]; then
        local temp
        temp=$(mktemp "$cache/.download.XXXXXX")
        if ! curl --fail --silent --show-error --location --retry 3 "$url" --output "$temp" ||
            ! printf '%s  %s\n' "$sha" "$temp" | shasum -a 256 -c - >&2; then
            rm -f "$temp"
            return 1
        fi
        mv -f "$temp" "$path"
    fi
    printf '%s  %s\n' "$sha" "$path" | shasum -a 256 -c - >&2
    printf '%s\n' "$path"
}

build() {
    local arch=$1 output=$2 triple openssl_target
    case "$platform-$arch" in
        iphoneos-arm64) triple="arm64-apple-ios$deployment"; openssl_target=ios64-xcrun ;;
        iphonesimulator-arm64|iphonesimulator-x86_64)
            triple="$arch-apple-ios$deployment-simulator"; openssl_target="iossimulator-$arch-xcrun" ;;
        macosx-arm64|macosx-x86_64)
            triple="$arch-apple-macosx$deployment"; openssl_target="darwin64-$arch-cc" ;;
        *) printf 'Unsupported Wet Sign engine target %s-%s\n' "$platform" "$arch" >&2; return 1 ;;
    esac
    local zsign_archive openssl_archive
    zsign_archive=$(source_archive zsign-1.1.3.tar.gz \
        https://codeload.github.com/zhlynn/zsign/tar.gz/refs/tags/v1.1.3 \
        a18493f399208dde3293efd753642cdda05e0506c3b05270ad6eb893d0a061af)
    openssl_archive=$(source_archive openssl-4.1.0.tar.gz \
        https://github.com/openssl/openssl/releases/download/openssl-4.1.0/openssl-4.1.0.tar.gz \
        50c17baf54cb008f6ce42d50deb4b28050a1aad711636cabd4b241c7e90cc2fd)
    local work="$scratch/$arch"
    mkdir -p "$work/objects"
    tar -xzf "$zsign_archive" -C "$work"
    tar -xzf "$openssl_archive" -C "$work"
    local src="$work/zsign-1.1.3/src" ssl="$work/openssl-4.1.0"
    patch --batch -p1 -d "$work/zsign-1.1.3" < "$root/Scripts/zsign-embedded.patch"
    patch --batch -p1 -d "$work/zsign-1.1.3" < "$wildcard_patch"
    printf 'Building OpenSSL and zsign for %s\n' "$triple"
    if ! (
        cd "$ssl"
        env -u CC -u CXX -u CFLAGS -u CPPFLAGS -u LDFLAGS ./Configure "$openssl_target" \
            no-shared no-module no-tests no-docs no-apps no-autoload-config "--target=$triple" -isysroot "$sdk"
        make -j "$jobs" build_libs
    ) > "$work/openssl.log" 2>&1; then
        tail -n 90 "$work/openssl.log" >&2
        return 1
    fi

    local flags=(-target "$triple" -isysroot "$sdk" -O2 -DNDEBUG -DWET_SIGN_EMBEDDED -DNOCRYPT
                 -I"$src" -I"$src/common" -I"$src/third-party/zlib" -I"$ssl/include")
    local objects=() source object
    for source in "$src/third-party/zlib/"*.c "$src/third-party/minizip/"{ioapi,unzip,zip}.c; do
        object="$work/objects/$(basename "${source%.c}").o"
        "$compiler" "${flags[@]}" -c "$source" -o "$object"
        objects+=("$object")
    done
    for source in "$src/"{archo,bundle,macho,openssl,signing}.cpp "$src/common/"*.cpp; do
        object="$work/objects/$(basename "${source%.cpp}").o"
        "$cpp" "${flags[@]}" -std=c++17 -c "$source" -o "$object"
        objects+=("$object")
    done
    object="$work/objects/WetSignEngine.o"
    "$cpp" "${flags[@]}" -std=c++17 -fobjc-arc -c "$root/Bridge/WetSignEngine.mm" -o "$object"
    xcrun libtool -static -o "$work/library.a" "${objects[@]}" "$object" "$ssl/libcrypto.a"
    local pending
    pending=$(mktemp "$cache/.library.XXXXXX")
    cp "$work/library.a" "$pending"
    mv -f "$pending" "$output"

    local licenses="$(dirname "$destination")/Licenses"
    mkdir -p "$licenses"
    cp "$work/zsign-1.1.3/LICENSE" "$licenses/zsign.txt"
    cp "$ssl/LICENSE.txt" "$licenses/OpenSSL.txt"
    sed -n '1,/^\*\//p' "$src/third-party/zlib/zlib.h" > "$licenses/zlib.txt"
    sed -n '1,/^\*\//p' "$src/third-party/minizip/unzip.h" > "$licenses/MiniZip.txt"
    mkdir -p "$cache/licenses-$recipe"
    cp "$licenses/"*.txt "$cache/licenses-$recipe/"
}

slices=()
for arch in $architectures; do
    slice="$cache/$platform-$arch-$recipe.a"
    if [[ ! -r "$slice" || ! -r "$cache/licenses-$recipe/OpenSSL.txt" ]]; then build "$arch" "$slice"; fi
    slices+=("$slice")
done
if [[ ${#slices[@]} -eq 0 ]]; then exit 1; fi
if [[ ${#slices[@]} -eq 1 ]]; then
    cp "${slices[0]}" "$destination"
else
    xcrun lipo -create "${slices[@]}" -output "$destination"
fi
mkdir -p "$(dirname "$destination")/Licenses"
cp "$cache/licenses-$recipe/"*.txt "$(dirname "$destination")/Licenses/"
