#!/bin/sh
# The Apple TV app's own PictureInPicture against an AVKit whose window opens late. About 8 s to run.
set -eu
cd "$(dirname "$0")/../.."
output_dir=$(mktemp -d "${TMPDIR:-/tmp}/kj-pip-window.XXXXXX")
trap 'rm -rf "$output_dir"' EXIT HUP INT TERM
# UIKit is imported and no symbol of it is used.
printf 'import Foundation\n' > "$output_dir/UIKit.swift"
swiftc -emit-module -module-name UIKit "$output_dir/UIKit.swift" -emit-module-path "$output_dir/UIKit.swiftmodule"
swiftc -swift-version 5 -parse-as-library -I "$output_dir" tvos/KhajistanTV/Core/*.swift \
    tvos/KhajistanTV/Player/PictureInPicture.swift tvos/Tests/PiPWindowTests/Harness.swift -o "$output_dir/pip-window-tests"
"$output_dir/pip-window-tests"
