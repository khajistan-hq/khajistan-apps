#!/bin/sh
# The iPhone TransmissionStore's own handover and play, with only the players and the clock replaced.
set -eu
cd "$(dirname "$0")/../.."
output_dir=$(mktemp -d "${TMPDIR:-/tmp}/kj-ios-handover.XXXXXX")
trap 'rm -rf "$output_dir"' EXIT HUP INT TERM
python3 - "$output_dir/main.swift" "${KJ_STORE:-ios/Khajistan/Services/TransmissionStore.swift}" <<'PY'
import pathlib, sys
store = pathlib.Path(sys.argv[2]).read_text(encoding='utf-8')
harness = pathlib.Path('ios/Tests/TransmissionHandover/Harness.swift').read_text(encoding='utf-8')
def lift(marker, first, after):
    global harness
    assert harness.count(marker) == 1 and store.count(first) == 1, marker
    start = store.index(first)
    harness = harness.replace(marker, store[start:store.index(after, start)])
lift('// PRODUCTION_PAUSE', '    func pause() {', '\n    /// A channel change ends')
lift('// PRODUCTION_PLAY', '    private func play(', '\n    /// Play from outside the app')
lift('// PRODUCTION_REMOTE_HOOK', '        for held in [playerA, playerB] {', '\n        _ = auth.observeAccess')
lift('// PRODUCTION_HANDOVER', '    private func playFromRemote() {', '\n    /// Whether the programme on air may start')
pathlib.Path(sys.argv[1]).write_text(harness, encoding='utf-8')
PY
swiftc -swift-version 5 "$output_dir/main.swift" -o "$output_dir/handover-tests"
"$output_dir/handover-tests"

# And the store and the player themselves: Play after every kind of Pause, and the month held.
KJ_TRANSMISSION_TEST_PLATFORMS=ios sh tvos/scripts/test-transmission-store.sh
