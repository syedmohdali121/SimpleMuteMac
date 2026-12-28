#!/bin/bash
# Runs the end-to-end suite on this Mac against a --e2e build of SimpleMuteMac.
#   ./e2e.sh [--quick] [scenario ...]      (./e2e.sh --list for the scenarios)
#   ./e2e.sh --changed     only what the changes since main can affect (Runner/Affected.swift)
#   ./e2e.sh --failed      only what failed, or was not reached, when last run
#   ./e2e.sh --real        the real Teams and Zoom, not the stand-ins (before a release)
# Quits a running SimpleMuteMac first, and opens that same copy again afterwards. It
# will not start while a microphone is in use (quitting unmutes): --force overrides that.
# Needs, once, for the terminal running it: Microphone and Accessibility.
set -uo pipefail
cd "$(dirname "$0")"

for arg in "$@"; do
    [[ "$arg" == "--list" ]] || continue
    swift run -q -c release SimpleMuteE2E --list
    exit 0
done

force=0
only=""
real=0
args=()
for arg in "$@"; do
    case "$arg" in
        --force) force=1 ;;
        --real) real=1; args+=("$arg") ;;
        --changed|--failed)
            [[ -z "$only" || "$only" == "$arg" ]] || { echo "Use --changed or --failed, not both."; exit 2; }
            only="$arg" ;;
        *) args+=("$arg") ;;
    esac
done

if [[ -n "$only" ]]; then
    for arg in ${args[@]+"${args[@]}"}; do
        [[ "$arg" == --* ]] || { echo "$only picks the scenarios itself: leave out \"$arg\", or run it on its own."; exit 2; }
    done
fi

swift build -q -c release --product SimpleMuteE2E || exit 2
RUNNER="$(swift build -c release --show-bin-path)/SimpleMuteE2E"

# Decided before anything is quit: there may be nothing to run.
if [[ "$only" == "--changed" ]]; then
    base="$(git merge-base origin/main HEAD)" || exit 2
    echo "Changed since main ($(git rev-parse --short "$base")):"
    # Both names of a renamed file, and files not added yet.
    changed="$(git diff --name-only --no-renames "$base" && git ls-files --others --exclude-standard)" || exit 2
    names="$("$RUNNER" --affected <<< "$changed")" || exit 2
    [[ -n "$names" ]] || { echo "Nothing here for the end-to-end tests."; exit 0; }
    echo "Running: $names"
    [[ "$names" == "all" ]] || read -r -a chosen <<< "$names"
elif [[ "$only" == "--failed" ]]; then
    failed=dist/e2e/failed.txt
    (( real )) && failed=dist/e2e/failed-real.txt
    names="$(cat "$failed" 2>/dev/null | tr '\n' ' ')"
    [[ -n "${names// }" ]] || { echo "Nothing failed when last run."; exit 0; }
    echo "Running: $names"
    read -r -a chosen <<< "$names"
fi
args+=(${chosen[@]+"${chosen[@]}"})

./build.sh --e2e | tail -1 || exit 2
if (( ! real )); then
    swift build -q -c release --product SimpleMuteStandIn || exit 2
    for app in teams zoom; do
        contents="dist/e2e/standins/$app.app/Contents"
        mkdir -p "$contents/MacOS" || exit 2
        cp "$(dirname "$RUNNER")/SimpleMuteStandIn" "$contents/MacOS/" || exit 2
        cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.syedmohdali121.simplemutemac.standin.$app</string>
<key>CFBundleExecutable</key><string>SimpleMuteStandIn</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
        codesign --force --sign - "${contents%/Contents}" 2>/dev/null || exit 2
    done
fi
if (( ! force )); then "$RUNNER" --preflight || exit 3; fi

# One SimpleMuteMac at a time: quit whichever is running, by its pid.
reopen=""
for pid in $(pgrep -f "SimpleMuteMac.app/Contents/MacOS/SimpleMuteMac$"); do
    app="$(ps -o comm= -p "$pid")"
    app="${app%/Contents/MacOS/SimpleMuteMac}"
    # Not a test build left over from a run cut short.
    [[ "$app" == *.app && "$app" != */dist/e2e/* ]] && reopen="$app"
    kill "$pid"
done
sleep 1

"$RUNNER" ${args[@]+"${args[@]}"}
status=$?

[[ -d "$reopen" ]] && open "$reopen"
exit $status
