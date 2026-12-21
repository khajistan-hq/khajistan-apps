#!/bin/sh
# The handover fade on the app's own PlayerController, in a simulator: PlayerStall's runner and
# tone server with this harness. Takes about half a minute.
#   ios/Tests/PlayerFade/run.sh ios|tvos [SIMULATOR_UDID] [REPO_ROOT]
here=$(cd "$(dirname "$0")" && pwd)
HARNESS="$here/Harness.swift" exec "$here/../PlayerStall/run.sh" "$@"
