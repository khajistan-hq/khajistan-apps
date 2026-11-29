#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
output_dir=$(mktemp -d "${TMPDIR:-/tmp}/kj-film-access.XXXXXX")
trap 'rm -rf "$output_dir"' EXIT HUP INT TERM
# The production method is lifted into the harness's FilmStore, as test-transmission-pip.sh does.
python3 - "${KJ_FILM_STORE_SOURCE:-tvos/KhajistanTV/Services/FilmStore.swift}" "$output_dir/main.swift" <<'PY'
import pathlib, sys
source = pathlib.Path(sys.argv[1]).read_text()
start = source.index('    func requestFullFilm(_ film: Film) async -> FilmAccess {')
end = source.index('\n    }\n', start) + len('\n    }\n')
harness = pathlib.Path('tvos/Tests/FilmAccessTests/Harness.swift').read_text()
assert harness.count('// PRODUCTION_METHOD') == 1
pathlib.Path(sys.argv[2]).write_text(harness.replace('// PRODUCTION_METHOD', source[start:end]))
PY
swiftc -swift-version 5 -parse-as-library tvos/KhajistanTV/Core/*.swift "$output_dir/main.swift" -o "$output_dir/film-tests"
"$output_dir/film-tests"
