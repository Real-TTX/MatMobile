#!/bin/bash
# From the PC (Git Bash): copies this folder to the Mac (MAC_HOST, default mac-mini) and runs scripts/build.sh there with the same arguments.
#   scripts/mac.sh test                  (APP=MatDo scripts/mac.sh test: MatDo)
#   MATPHOTO_SERVER=http://… MATPHOTO_TOKEN=mpa_… scripts/mac.sh screenshots
#   scripts/mac.sh archive | testflight   MatPhoto in Release: checked, or signed and uploaded to TestFlight (docs/RELEASE.md)
#   scripts/mac.sh fetch-screenshots     copies build/screenshots of the Mac into build/screenshots here
set -euo pipefail
cd "$(dirname "$0")/.."
host=${MAC_HOST:-mac-mini}
dir=${MAC_DIR:-Development/MatMobile}

if [ "${1:-}" = "fetch-screenshots" ]; then
  mkdir -p build/screenshots
  ssh "$host" "cd $dir/build/screenshots && tar -cf - *.png \$(find . -maxdepth 1 -name '*.txt')" | tar -xf - -C build/screenshots
  ls build/screenshots
  exit 0
fi

# the sources only (what the Mac builds is its own: build/, the .xcodeproj); folders removed here go there too
tar --exclude=./.git --exclude=./build --exclude='*.xcodeproj' --exclude=.DS_Store -czf - . \
  | ssh "$host" "mkdir -p $dir && cd $dir && rm -rf Apps Packages scripts project.yml && tar -xzf -"

env_vars=""
# every MATPHOTO_* (the test MatPhoto, the test NAS, …), MATDO_*, MATPAPER_*, MATGATE_*, the simulator and the language of the screenshots
for name in $(compgen -v | grep -E '^(MATPHOTO_|MATDO_|MATPAPER_|MATGATE_|SCREENSHOT_|SIM_UDID$|SIM_KEEP$|LAUNCH_ARGS$|APP$|TEST_ONLY$|WIDGET_TESTS$)'); do
  if [ -n "${!name:-}" ]; then
    env_vars+="$name=$(printf '%q' "${!name}") "
  fi
done

ssh "$host" "cd $dir && $env_vars bash scripts/build.sh $*"
