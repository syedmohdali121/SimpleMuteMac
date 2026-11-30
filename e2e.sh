#!/bin/bash
# Runs the end-to-end suite on this Mac against a --e2e build of SimpleMuteMac.
#   ./e2e.sh [--quick] [scenario ...]      (./e2e.sh --list for the scenarios)
# Quits a running SimpleMuteMac first, and starts the normal build again afterwards. It
# will not start while a microphone is in use (quitting unmutes): --force overrides that.
# Needs, once, for the terminal running it: Microphone and Accessibility.
set -uo pipefail
cd "$(dirname "$0")"

if [[ "${1:-}" == "--list" ]]; then
    swift run -q -c release SimpleMuteE2E --list
    exit 0
fi

force=0
args=()
for arg in "$@"; do
    if [[ "$arg" == "--force" ]]; then force=1; else args+=("$arg"); fi
done

./build.sh --e2e | tail -1 || exit 2
swift build -q -c release --product SimpleMuteE2E || exit 2
RUNNER="$(swift build -c release --show-bin-path)/SimpleMuteE2E"
if (( ! force )); then "$RUNNER" --preflight || exit 3; fi

# One SimpleMuteMac at a time: quit whichever is running, by its pid.
for pid in $(pgrep -f "SimpleMuteMac.app/Contents/MacOS/SimpleMuteMac$"); do
    kill "$pid"
done
sleep 1

"$RUNNER" ${args[@]+"${args[@]}"}
status=$?

[[ -d dist/SimpleMuteMac.app ]] && open dist/SimpleMuteMac.app
exit $status
