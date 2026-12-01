#!/bin/bash
set -euo pipefail

repository=$(cd "$(dirname "$0")/.." && pwd)
destination=$1
cloudflared_version=2026.11.2

cache_dir="$repository/.build/wet-cloudflared"
cache="$cache_dir/cloudflared-$cloudflared_version-universal.tar"
mkdir -p "$cache_dir"

download() {
    local url=$1 sha256=$2 path=$3
    curl --fail --silent --show-error --location --retry 3 "$url" --output "$path"
    printf '%s  %s\n' "$sha256" "$path" | shasum -a 256 -c -
}

if [[ ! -f "$cache" ]]; then
    work=$(mktemp -d "${TMPDIR:-/tmp}/wet-cloudflared.XXXXXX")
    staged_cache=$(mktemp "$cache_dir/.cloudflared.XXXXXX")
    trap 'rm -rf "$work"; rm -f "$staged_cache"' EXIT

    release="https://github.com/cloudflare/cloudflared/releases/download/$cloudflared_version"
    download "$release/cloudflared-darwin-arm64.tgz" \
        f6d58eeec91ad1ec5fd1f7e4a587303772929b2625be5d24068033851c36ff55 "$work/arm64.tgz"
    download "$release/cloudflared-darwin-amd64.tgz" \
        6153d9ec629174882a3adbff2f7dc5a24b4f3bdd7ccc38eaa84fba26eb890311 "$work/amd64.tgz"
    download "https://raw.githubusercontent.com/cloudflare/cloudflared/$cloudflared_version/LICENSE" \
        58d1e17ffe5109a7ae296caafcadfdbe6a7d176f0bc4ab01e12a689b0499d8bd "$work/LICENSE"

    mkdir -p "$work/arm64" "$work/amd64"
    tar -xzf "$work/arm64.tgz" -C "$work/arm64"
    tar -xzf "$work/amd64.tgz" -C "$work/amd64"

    payload="$work/payload"
    mkdir -p "$payload/MacOS" "$payload/Resources/Licenses"
    lipo -create "$work/arm64/cloudflared" "$work/amd64/cloudflared" -output "$payload/MacOS/cloudflared"
    chmod 755 "$payload/MacOS/cloudflared"
    install -m 644 "$work/LICENSE" "$payload/Resources/Licenses/cloudflared.txt"

    tar -cf "$staged_cache" -C "$payload" MacOS Resources
    mv -f "$staged_cache" "$cache"
fi

tar -xf "$cache" -C "$destination"
