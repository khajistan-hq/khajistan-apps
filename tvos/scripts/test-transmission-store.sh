#!/bin/sh
# The apps' own TransmissionStore, PlayerController, AuthStore and Core on a Mac: what a refused or
# changed preview password does to the month held, and what the lock screen's Play does on iPhone.
#   KJ_TRANSMISSION_TEST_PLATFORMS="tvos ios"
set -eu
cd "$(dirname "$0")/../.."
output_dir=$(mktemp -d "${TMPDIR:-/tmp}/kj-transmission-store.XXXXXX")
trap 'rm -rf "$output_dir"' EXIT HUP INT TERM
# UIKit is imported for the screen saver (Apple TV) and the background hold (iPhone).
cat > "$output_dir/UIKit.swift" <<'SWIFT'
@MainActor public final class UIApplication {
    public static let shared = UIApplication()
    public var isIdleTimerDisabled = false
    // Background holds: how many are open, what ends one early, and a look at the moment one opens.
    public var held: [Int] = [], begun = 0
    public var expire: (@MainActor () -> Void)?, onBegin: (@MainActor () -> Void)?
    public func beginBackgroundTask(withName name: String?, expirationHandler: (@MainActor @Sendable () -> Void)? = nil) -> UIBackgroundTaskIdentifier {
        begun += 1
        held.append(begun)
        expire = expirationHandler
        onBegin?()
        return UIBackgroundTaskIdentifier(rawValue: begun)
    }
    public func endBackgroundTask(_ id: UIBackgroundTaskIdentifier) { held.removeAll { $0 == id.rawValue } }
}
public struct UIBackgroundTaskIdentifier: Equatable, Sendable {
    public let rawValue: Int
    public static let invalid = UIBackgroundTaskIdentifier(rawValue: 0)
}
SWIFT
swiftc -emit-library -static -module-name UIKit "$output_dir/UIKit.swift" -emit-module \
    -emit-module-path "$output_dir/UIKit.swiftmodule" -o "$output_dir/libUIKit.a"
for platform in ${KJ_TRANSMISSION_TEST_PLATFORMS:-tvos ios}; do
    if [ "$platform" = tvos ]; then app=tvos/KhajistanTV; flags="-D STORE_TVOS"; more="$app/Player/LiveRadio.swift $app/Player/SignalTap.swift"
    else app=ios/Khajistan; flags=""; more=""; fi
    python3 - "$platform" "$app" "$output_dir" <<'PY'
import pathlib, sys
platform, app, out = sys.argv[1], pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
read = lambda path: pathlib.Path(path).read_text(encoding='utf-8')
# The files as they are, each with a door for the test at its end.
(out / 'PlayerController.swift').write_text(read(app / 'Player/PlayerController.swift') + '''
extension PlayerController {
    func testLetGo(over seconds: Double) { letGo(over: seconds) }
''' + ('' if platform == 'tvos' else '    static var testActive: PlayerController? { active }\n') + '}\n', encoding='utf-8')
(out / 'TransmissionStore.swift').write_text(read(app / 'Services/TransmissionStore.swift') + '''
extension TransmissionStore {
    func testAge() { fetchedAt = -100_000 }
''' + ('''    /// The clock turns into a month the guide had already fetched.
    func testFetchNext() async -> Bool { await fetchNextMonth(StationClock.stationMonth(Self.now())) }
    func testTurn() { month = "the month before" }
''' if platform == 'tvos' else '') + '''}
''', encoding='utf-8')
model = read(app / 'App/AppModel.swift')
def span(first, after):
    assert model.count(first) == 1, first
    start = model.index(first)
    return model[start:model.index(after, start)]
harness = read('tvos/Tests/TransmissionStoreTests/Harness.swift')
closure = span('        auth.onPreviewPasswordChange = {', '\n        observeTransmissionAccess()' if platform == 'tvos' else '\n        refreshSkin()')
access = ''
if platform == 'tvos':
    closure += '\n        observeTransmissionAccess()'
    access = span('    private func observeTransmissionAccess() {', '\n    /// A `khajistan://`')
harness = harness.replace('// PRODUCTION_PASSWORD_CLOSURE', closure).replace('// PRODUCTION_ACCESS', access)
(out / 'Harness.swift').write_text(harness, encoding='utf-8')
PY
    swiftc $flags -swift-version 5 -parse-as-library -I "$output_dir" -L "$output_dir" -lUIKit \
        "$app"/Core/*.swift "$app/Services/AuthStore.swift" $more \
        "$output_dir/PlayerController.swift" "$output_dir/TransmissionStore.swift" "$output_dir/Harness.swift" \
        -o "$output_dir/store-tests"
    echo "Running the actual $platform Transmission store"
    # A home of its own: the store keeps the month in the caches folder and empties it.
    mkdir -p "$output_dir/home-$platform/Library/Caches"
    CFFIXED_USER_HOME="$output_dir/home-$platform" "$output_dir/store-tests"
done
