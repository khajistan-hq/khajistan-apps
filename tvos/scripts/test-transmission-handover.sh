#!/bin/sh
# TransmissionStore's own handover, play and cut, with only the players and the clock replaced.
set -eu
cd "$(dirname "$0")/../.."
output_dir=$(mktemp -d "${TMPDIR:-/tmp}/kj-transmission-handover.XXXXXX")
trap 'rm -rf "$output_dir"' EXIT HUP INT TERM
python3 - "$output_dir/main.swift" <<'PY'
import pathlib, sys
store = pathlib.Path('tvos/KhajistanTV/Services/TransmissionStore.swift').read_text(encoding='utf-8')
harness = pathlib.Path('tvos/Tests/TransmissionHandoverTests/Harness.swift').read_text(encoding='utf-8')
def lift(marker, first, after):
    global harness
    assert harness.count(marker) == 1 and store.count(first) == 1, marker
    start = store.index(first)
    harness = harness.replace(marker, store[start:store.index(after, start)])
lift('// PRODUCTION_HANDOVER', '    func handover() async {', '\n    /// Once the file on screen has')
lift('// PRODUCTION_PLAY', '    private func play(', '\n    /// Signs the programmes on the channels')
lift('// PRODUCTION_COMMIT', '    func commitSwitch(', '\n    /// Resuming a paused transmission')
lift('// PRODUCTION_BEGIN_TUNE', '    private func beginTune() -> Int {', '\n    private func send(')
pathlib.Path(sys.argv[1]).write_text(harness, encoding='utf-8')
PY
swiftc -swift-version 5 "$output_dir/main.swift" -o "$output_dir/handover-tests"
"$output_dir/handover-tests"
