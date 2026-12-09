#!/bin/bash
# Runs on the Mac: generates the Xcode project and builds, tests or starts an app in the simulator. APP picks the app (MatPhoto, the default, or ThixDo).
#   scripts/build.sh kit           MatKit's tests (swift test, no simulator)
#   scripts/build.sh build         builds the app for the simulator
#   scripts/build.sh test          unit tests of MatKit and the app in the simulator
#   scripts/build.sh run           builds, installs and starts the app in the simulator (the window of Simulator.app opens)
#   scripts/build.sh screenshots   the UI tests walking through every screen; PNGs in build/screenshots
#                                  (MatPhoto: MATPHOTO_SERVER + MATPHOTO_TOKEN for the walk through a real MatPhoto; ThixDo: THIXDO_DEMO=1, THIXDO_MATDO_*;
#                                  SCREENSHOT_ONLY=<test> runs one test of ScreenshotTests)
#   scripts/build.sh archive       the app as it ships: an unsigned Release archive and a look at it (scripts/testflight.sh)
#   scripts/build.sh testflight    the same signed and uploaded to TestFlight (docs/RELEASE.md)
# SIM_UDID picks a simulator; else build and run take the newest iPhone Pro (the one a person tries the app on), test and
# screenshots the newest iPhone Pro Max – and shut it down again when they booted it (SIM_KEEP=1 keeps it running).
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

app=${APP:-MatPhoto}
case "$app" in
  MatPhoto) bundle=info.schmoldt.matphoto; prefix=MATPHOTO_; icon_source="ThixPhoto's branding/png/thixphoto-ios-1024.png (the mark of the photo family)" ;;
  ThixDo)   bundle=info.schmoldt.thixdo;   prefix=THIXDO_;   icon_source="MatDo's mark docs/logo/matdo-mark.svg drawn at 1024 px (later ThixDo's branding/png/thixdo-ios-1024.png)" ;;
  *) echo "unknown APP: $app (MatPhoto or ThixDo)" >&2; exit 2 ;;
esac

command -v xcodegen >/dev/null || { echo "xcodegen is missing: brew install xcodegen (or its release in ~/bin)" >&2; exit 1; }

for icon in Apps/*/Resources/Assets.xcassets/AppIcon.appiconset; do
  [ -f "$icon/AppIcon.png" ] || { echo "$icon/AppIcon.png is missing" >&2; exit 1; }
done
[ -f "Apps/$app/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" ] || { echo "the icon of $app is missing: $icon_source" >&2; exit 1; }

xcodegen generate --quiet

# simulator <kind>: "Pro" or "Pro Max"
simulator() {
  if [ -n "${SIM_UDID:-}" ]; then echo "$SIM_UDID"; return; fi
  # the newest runtime lists last – twice under one name when two builds of it are installed (the first "iOS 27.2" had only
  # the iPhone Duo), so every section of that name counts; its first iPhone <n> <kind>, else its first iPhone
  local kind="$1" list runtime devices line
  list=$(xcrun simctl list devices available)
  runtime=$(echo "$list" | grep -E '^-- iOS [0-9.]+ --$' | tail -1)
  devices=$(echo "$list" | awk -v rt="$runtime" '/^-- /{on=($0==rt); next} on && /^ +iPhone/')
  line=$(echo "$devices" | grep -E "iPhone [0-9]+ $kind \\(" | head -1)
  [ -n "$line" ] || line=$(echo "$devices" | head -1)
  echo "$line" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/'
}

# a simulator booted for a test run is shut down at the end, also when the run fails; one that already ran stays
shut_down_after() {
  if [ -z "${SIM_KEEP:-}" ] && ! xcrun simctl list devices | grep -qF "($1) (Booted)"; then
    trap "xcrun simctl shutdown $1 2>/dev/null || true" EXIT
  fi
}

pretty() {
  if command -v xcbeautify >/dev/null; then xcbeautify --quiet; else grep -E 'error:|warning: .*\.swift|\*\* .* \*\*|Test Case .* (passed|failed)|Executed [0-9]+ test' || true; fi
}

xcode() {
  set -o pipefail
  xcodebuild -project MatMobile.xcodeproj -derivedDataPath build/dd "$@" 2>&1 | tee build/xcodebuild.log | pretty
}

mkdir -p build
case "${1:-test}" in
  kit)
    (cd Packages/MatKit && swift test 2>&1 | tail -25)
    ;;
  build)
    udid=$(simulator Pro)
    # without a simulator (none installed yet) it still compiles for the platform
    if [ -n "$udid" ]; then dest="id=$udid"; else dest="generic/platform=iOS Simulator"; fi
    xcode -scheme "$app" -destination "$dest" build
    ;;
  test)
    udid=$(simulator "Pro Max")
    shut_down_after "$udid"
    (cd Packages/MatKit && swift test 2>&1 | tail -5)
    # the test servers of the app go to its unit tests too (ThixDo: LiveMatDoTests)
    for name in $(compgen -v | grep -E "^$prefix"); do
      export "TEST_RUNNER_$name=${!name}"
    done
    xcode -scheme "$app" -destination "id=$udid" ${TEST_ONLY:+-only-testing:${app}Tests/$TEST_ONLY} test
    ;;
  run)
    udid=$(simulator Pro)
    xcode -scheme "$app" -destination "id=$udid" build
    xcrun simctl boot "$udid" 2>/dev/null || true
    # Xcode 27 has no Simulator.app any more: DeviceHub (Xcode.app/Contents/Applications) shows devices and simulators
    sim_app="$(xcode-select -p)/Applications/Simulator.app"
    [ -d "$sim_app" ] || sim_app="$(xcode-select -p)/../Applications/DeviceHub.app"
    open "$sim_app" --args -CurrentDeviceUDID "$udid" \
      || echo "Simulator.app did not open (is someone signed in on the Mac?); the app runs in the simulator all the same" >&2
    xcrun simctl install "$udid" "build/dd/Build/Products/Debug-iphonesimulator/$app.app"
    # every MATPHOTO_* / THIXDO_* goes to the app (SIMCTL_CHILD_), kept there (<prefix>KEEP=1): it stays connected when started from the home screen
    for name in $(compgen -v | grep -E "^$prefix"); do
      export "SIMCTL_CHILD_$name=${!name}"
    done
    export "SIMCTL_CHILD_${prefix}KEEP=1"
    # LAUNCH_ARGS: e.g. "-SimulateBackground refresh" (a background task right after the start)
    # shellcheck disable=SC2086
    xcrun simctl launch --terminate-running-process "$udid" "$bundle" ${LAUNCH_ARGS:-}
    echo "running on $udid"
    ;;
  screenshots)
    udid=$(simulator "Pro Max")
    shut_down_after "$udid"
    rm -rf build/screenshots build/screenshots.xcresult
    mkdir -p build/screenshots
    xcrun simctl boot "$udid" 2>/dev/null || true
    # MatPhoto: the backup screen as it looks once the photos are allowed (not the question of the system)
    if [ "$app" = MatPhoto ]; then
      xcrun simctl privacy "$udid" grant photos "$bundle" 2>/dev/null || true
    fi
    # ThixDo: its reminders allowed (no question of the system in the screenshots)
    if [ "$app" = ThixDo ]; then
      xcrun simctl privacy "$udid" grant notifications "$bundle" 2>/dev/null || true
    fi
    # every MATPHOTO_* / THIXDO_* goes to the tests (TEST_RUNNER_), which hand it to the app; every SCREENSHOT_* too
    for name in $(compgen -v | grep -E "^($prefix|SCREENSHOT_)"); do
      export "TEST_RUNNER_$name=${!name}"
    done
    TEST_RUNNER_SCREENSHOT_DIR="$PWD/build/screenshots" \
    TEST_RUNNER_MATPHOTO_SERVER="${MATPHOTO_SERVER:-}" TEST_RUNNER_MATPHOTO_TOKEN="${MATPHOTO_TOKEN:-}" \
    TEST_RUNNER_SCREENSHOT_LANGUAGE="${SCREENSHOT_LANGUAGE:-de}" TEST_RUNNER_SCREENSHOT_LOCALE="${SCREENSHOT_LOCALE:-de_DE}" \
      xcode -scheme "${app}Screenshots" -destination "id=$udid" -resultBundlePath build/screenshots.xcresult \
        ${SCREENSHOT_ONLY:+-only-testing:${app}UITests/ScreenshotTests/$SCREENSHOT_ONLY} test
    ls build/screenshots
    ;;
  archive|testflight)
    APP="$app" bash scripts/testflight.sh "$1"
    ;;
  *)
    echo "unknown: $1" >&2
    exit 2
    ;;
esac
