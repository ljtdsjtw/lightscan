#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work="$(mktemp -d "${TMPDIR:-/tmp}/scan-check.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
export HOME="$work" CLANG_MODULE_CACHE_PATH="$work/modules" SWIFT_MODULECACHE_PATH="$work/modules"
xcrun swiftc -O -target "$(uname -m)-apple-macosx13.0" Sources/Scanner.swift Sources/FileBatch.swift Tests/*.swift -o "$work/ScannerTests"
"$work/ScannerTests" "$work/fixtures" "$@"
