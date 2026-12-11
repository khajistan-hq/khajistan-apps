#!/bin/sh
# Build Khajistan for Apple TV and put it on a paired Apple TV.
#
# Needs, once:
#   1. Xcode 26 or newer, opened once with its licence accepted.
#   2. An Apple ID under Xcode > Settings > Accounts. A free account signs the app for 7 days;
#      an Apple Developer Program team signs it for a year.
#   3. The Apple TV paired with this Mac: on the TV, Settings > Remotes and Devices > Remote App
#      and Devices; on the Mac, Xcode > Window > Devices and Simulators > Pair, and type the code
#      the TV shows. Both on the same network.
#
# Usage: sh tvos/scripts/install-on-apple-tv.sh            (first paired Apple TV, first team, store sections)
#        KJ_FULL=1 sh tvos/scripts/install-on-apple-tv.sh   (every section, Pics/Vids and Chat included)
#        KJ_TEAM=ABCDE12345 KJ_DEVICE=<udid> sh tvos/scripts/install-on-apple-tv.sh
set -eu
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
[ -d "$DEVELOPER_DIR" ] || { echo "Xcode not found at $DEVELOPER_DIR" >&2; exit 1; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK="$ROOT/.ci/device"
mkdir -p "$WORK"

TEAM="${KJ_TEAM:-}"
if [ -z "$TEAM" ]; then
  defaults export com.apple.dt.Xcode "$WORK/xcode-prefs.plist" 2>/dev/null || true
  TEAM=$(python3 - "$WORK/xcode-prefs.plist" <<'PY'
import plistlib, sys
try:
    prefs = plistlib.load(open(sys.argv[1], 'rb'))
except Exception:
    sys.exit(0)
teams = []
# Xcode 27 renamed the key; the shape is the same.
for account in (prefs.get('IDEProvisioningTeams') or prefs.get('IDEProvisioningTeamByIdentifier') or {}).values():
    for team in account or []:
        if team.get('teamID'):
            teams.append((team.get('isFreeProvisioningTeam', False), team['teamID'], team.get('teamName', '')))
teams.sort()   # a paid team first: it signs for a year
if teams:
    print(teams[0][1])
PY
)
fi
[ -n "$TEAM" ] || { echo "No signing team. Sign in under Xcode > Settings > Accounts, or set KJ_TEAM." >&2; exit 1; }

DEVICE="${KJ_DEVICE:-}"
if [ -z "$DEVICE" ]; then
  xcrun devicectl list devices --json-output "$WORK/devices.json" >/dev/null
  DEVICE=$(python3 - "$WORK/devices.json" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1])).get('result', {}).get('devices', [])
for d in devices:
    hw = d.get('hardwareProperties', {})
    if hw.get('platform') == 'tvOS' and hw.get('udid'):
        print(hw['udid']); break
PY
)
fi
[ -n "$DEVICE" ] || { echo "No paired Apple TV. Pair it in Xcode > Window > Devices and Simulators." >&2; exit 1; }

# One TV, many branches: an install replaces whatever was there. This refuses a build that does not
# contain the last build installed, so a branch cut from main cannot take features off the TV
# (2026-11-27: three installs in six hours each removed the nineteen pull requests of the one before).
# The record is one file on this Mac, outside every checkout. To go back on purpose: KJ_TV_ALLOW_OLDER=1.
RECORD="${KJ_TV_RECORD:-$HOME/.kj-tv-installed}"
HEAD_SHA=$(git -C "$ROOT" rev-parse HEAD)
[ -z "$(git -C "$ROOT" status --porcelain -- .)" ] || { echo "Uncommitted changes under tvos/. Commit first: the record names a commit." >&2; exit 1; }
check_not_older() {
  if [ -s "$RECORD" ] && [ "${KJ_TV_ALLOW_OLDER:-0}" != 1 ]; then
    LAST=$(cut -d' ' -f1 "$RECORD")
    if ! git -C "$ROOT" merge-base --is-ancestor "$LAST" "$HEAD_SHA" 2>/dev/null; then
      echo "REFUSED: this build ($(git -C "$ROOT" rev-parse --short HEAD)) does not contain the build on the Apple TV:" >&2
      echo "  $(cat "$RECORD")" >&2
      echo "Merge that commit into this branch first (git merge $LAST), then install." >&2
      exit 1
    fi
  fi
}
check_not_older   # early, so a refused build does not spend minutes compiling first

# The store's four sections (Receiver, Transmission, Screening Room, Account) unless KJ_FULL=1:
# the owner's Apple TV carries what the store build carries (owner, 2026-11-04).
CONDITIONS='$(inherited) KJ_APP_STORE'
[ "${KJ_FULL:-0}" = 1 ] && CONDITIONS='$(inherited)'
# KJ_FRIENDS=1: the store build plus Pics/Vids, as the Friends TestFlight build (owner, 2026-11-19).
[ "${KJ_FRIENDS:-0}" = 1 ] && [ "${KJ_FULL:-0}" != 1 ] && CONDITIONS="$CONDITIONS KJ_FRIENDS"
echo "Team $TEAM, Apple TV $DEVICE, conditions: $CONDITIONS"
xcodebuild -project "$ROOT/KhajistanTV.xcodeproj" -scheme KhajistanTV -configuration Release \
  -destination "platform=tvOS,id=$DEVICE" -derivedDataPath "$WORK/DerivedData" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS="$CONDITIONS" build
APP="$WORK/DerivedData/Build/Products/Release-appletvos/KhajistanTV.app"
# Two sessions can both pass the early check above. Take a lock (mkdir is atomic), check again
# against the record as it is now, then install and write the record before anyone else may.
# A lock left by a killed session: remove the directory named in the message.
LOCK="$RECORD.lock"
TRIES=0
until mkdir "$LOCK" 2>/dev/null; do
  TRIES=$((TRIES + 1))
  [ "$TRIES" -le 60 ] || { echo "Another install holds $LOCK. If none is running, remove that directory." >&2; exit 1; }
  echo "Another install is running; waiting ($TRIES/60)..." >&2
  sleep 5
done
trap 'rmdir "$LOCK" 2>/dev/null' EXIT
trap 'exit 1' HUP INT TERM
check_not_older
xcrun devicectl device install app --device "$DEVICE" "$APP"
echo "$HEAD_SHA $(git -C "$ROOT" rev-parse --abbrev-ref HEAD) $(date '+%Y-%m-%d %H:%M')" > "$RECORD"
xcrun devicectl device process launch --device "$DEVICE" com.khajistan.tv
echo "Khajistan is on the Apple TV."
