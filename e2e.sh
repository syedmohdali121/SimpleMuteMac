#!/bin/bash
# Runs the end-to-end suite on this Mac against a --e2e build of SimpleMuteMac.
#   ./e2e.sh [--quick] [scenario ...]      (./e2e.sh --list for the scenarios)
# Quits a running SimpleMuteMac first, and starts the normal build again afterwards.
# Needs, once, for the terminal running it: Microphone and Accessibility.
set -uo pipefail
cd "$(dirname "$0")"

if [[ "${1:-}" == "--list" ]]; then
    swift run -q -c release SimpleMuteE2E --list
    exit 0
fi

./build.sh --e2e | tail -1 || exit 2
swift build -q -c release --product SimpleMuteE2E || exit 2

# One SimpleMuteMac at a time: quit whichever is running, by its pid.
for pid in $(pgrep -f "SimpleMuteMac.app/Contents/MacOS/SimpleMuteMac$"); do
    kill "$pid"
done
sleep 1

"$(swift build -c release --show-bin-path)/SimpleMuteE2E" "$@"
status=$?

[[ -d dist/SimpleMuteMac.app ]] && open dist/SimpleMuteMac.app
exit $status
