#!/bin/bash
set -euo pipefail

repo_dir="$(cd "$(dirname "$0")/../.." && pwd)"
check_dir="$(mktemp -d "${TMPDIR:-/tmp}/impact-bridge.XXXXXXXX")"
trap 'rm -rf "$check_dir"' EXIT

objects=()
for source in "$repo_dir"/src/*.cpp "$repo_dir"/app/macos/Bridge/ImpactBridge.mm; do
    object="$check_dir/$(basename "${source%.*}").o"
    xcrun clang++ -std=c++20 -O2 '-DIMPACT_VERSION="bridge-smoke"' \
        -I "$repo_dir/include" -c "$source" -o "$object"
    objects+=("$object")
done

xcrun swiftc -module-cache-path "$check_dir/module-cache" \
    -import-objc-header "$repo_dir/app/macos/Bridge/ImpactBridge.h" \
    "$repo_dir/tests/macos/BridgeSmoke.swift" "${objects[@]}" \
    -lc++ -lobjc -o "$check_dir/bridge-smoke"
"$check_dir/bridge-smoke" "$check_dir"
