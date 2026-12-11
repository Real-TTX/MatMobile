#!/bin/bash
# From the PC (Git Bash): copies Packages/ to the Mac and runs `swift build` or `swift test` of one package there – the engines of MatGate are
# tested on the Mac itself, no simulator (docs/MATGATE.md). A lane of work uses a folder of its own: MAC_PKG_DIR (default Development/MatRemote-work).
#   scripts/mac-package.sh MatRemote test [--filter VncTests]
#   MATGATE_LIVE_RDP=10.10.238.204:14851 scripts/mac-package.sh MatRemote test --filter LiveRdp
set -euo pipefail
cd "$(dirname "$0")/.."
host=${MAC_HOST:-mac-mini}
dir=${MAC_PKG_DIR:-Development/MatRemote-work}
package=${1:?package}; shift
command=${1:-build}; shift || true
tar --exclude='.build' --exclude=.DS_Store -czf - Packages | ssh "$host" "mkdir -p $dir && cd $dir && rm -rf Packages && tar -xzf -"
env_vars=""
for name in $(compgen -v | grep -E '^MATGATE_'); do
  env_vars+="$name=$(printf '%q' "${!name}") "
done
args=""
for a in "$@"; do args+="$(printf '%q' "$a") "; done
ssh "$host" "cd $dir/Packages/$package && $env_vars swift $command --scratch-path ~/$dir-build/$package $args 2>&1 | grep -v '^\[' | tail -${MAC_TAIL:-60}; exit \${PIPESTATUS[0]}"
