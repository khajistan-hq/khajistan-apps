#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
output_dir=$(mktemp -d "${TMPDIR:-/tmp}/kj-auth-session.XXXXXX")
trap 'rm -rf "$output_dir"' EXIT HUP INT TERM
for platform in ${KJ_AUTH_TEST_PLATFORMS:-tvos ios}; do
    if [ "$platform" = tvos ]; then flags="-D AUTH_TVOS"; service=tvos/KhajistanTV/Services/AuthStore.swift
    else flags=""; service=ios/Khajistan/Services/AuthStore.swift; fi
    # The TV sign-in screens' own asking, out of the views, whose UI does not build on a Mac.
    python3 - "$platform" "$output_dir/Harness.swift" <<'PY'
import pathlib, sys
platform, out = sys.argv[1:]
harness = pathlib.Path('tvos/Tests/AuthSessionTests/Harness.swift').read_text(encoding='utf-8')
def lift(marker, view, *spans):
    global harness
    source = pathlib.Path(view).read_text(encoding='utf-8')
    assert harness.count(marker) == 1, marker
    parts = []
    for first, after in spans:
        assert source.count(first) == 1, first
        start = source.index(first)
        parts.append(source[start:source.index(after, start)].replace('    private ', '    '))
    harness = harness.replace(marker, '\n'.join(parts))
if platform == 'tvos':
    lift('// PRODUCTION_PHONE_SIGN_IN', 'tvos/KhajistanTV/Views/PhoneSignIn.swift',
         ('    private enum Phase: Equatable {', '\n    var body'), ('    private func run() async {', '\n    /// "https://khajistan'))
else:
    lift('// PRODUCTION_TV_APPROVE', 'ios/Khajistan/Views/TVApproveScreen.swift',
         ('    private enum Phase: Equatable {', '\n    var body'), ('    private func peek() async {', '\n    static var canScan'))
pathlib.Path(out).write_text(harness, encoding='utf-8')
PY
    service=${KJ_AUTH_SERVICE_SOURCE:-$service}
    swiftc $flags -swift-version 5 -parse-as-library tvos/KhajistanTV/Core/Config.swift \
        tvos/KhajistanTV/Core/Auth.swift tvos/KhajistanTV/Core/TVSignIn.swift \
        "$service" "$output_dir/Harness.swift" -o "$output_dir/auth-tests"
    echo "Testing $service"
    "$output_dir/auth-tests"
done
