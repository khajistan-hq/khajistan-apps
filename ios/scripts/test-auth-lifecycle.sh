#!/bin/sh
# Real AuthStore + AuthAPI, synthetic URLProtocol and process-local persistence only.
set -eu
cd "$(dirname "$0")/.."
# One private directory per run, so two runs never share binaries or a module cache.
PARENT=${KJ_AUTH_TEST_OUTPUT:-${TMPDIR:-/tmp}}
mkdir -p "$PARENT"
OUTPUT_DIR=$(mktemp -d "$PARENT/khajistan-auth-lifecycle.XXXXXX")
trap 'rm -rf "$OUTPUT_DIR"' EXIT
for platform in ios tvos; do
    if [ "$platform" = ios ]; then auth=Khajistan/Services/AuthStore.swift
    else auth=../tvos/KhajistanTV/Services/AuthStore.swift; fi
    swiftc -swift-version 5 -parse-as-library -module-cache-path "$OUTPUT_DIR/modules" \
        Khajistan/Core/*.swift "$auth" Tests/AuthLifecycle/Stubs.swift Tests/AuthLifecycle/Runner.swift \
        -o "$OUTPUT_DIR/$platform"
    "$OUTPUT_DIR/$platform"
done
