#!/bin/bash
# Runs the test game on a simulated iPad, as the iPad app runs a Mac app (tests/test_tl_sim.m), and checks that its tone
# comes out. The simulator has iOS's own libraries, so this shows what run.sh cannot: a Mac has an AudioUnit library,
# iOS has none, and a game whose calls to it went unanswered was silent on an iPad alone.
# For GitHub's Macs (.github/workflows/test-godot-ipad.yml), like run.sh.
#
# usage: tests/godot/sim.sh VERSION WORK [BEFORE]
#   VERSION, WORK  as for run.sh
#   BEFORE         a copy of this repository without the sound fix, run as well: its game must be silent, or this test
#                  could not tell the two apart
set -u -o pipefail
version=$1 work=$2 before=${3:-}
. "$(dirname "$0")/common.sh"
cc="xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator"
frameworks="UIKit Foundation CoreFoundation CoreGraphics QuartzCore CoreText CoreImage CoreLocation CoreVideo ImageIO IOSurface \
  Metal Security GameController UniformTypeIdentifiers AudioToolbox AVFAudio AVFoundation"

# ROOT NAME: the iPad app's part that runs Mac apps, built from the sources in ROOT into the test app $work/NAME.app.
build() {
    local from=$1 name=$2 bundle=$work/$2.app link="" f
    for f in $frameworks; do link="$link -framework $f"; done
    make -C "$from" -j"$(sysctl -n hw.ncpu)" IB="$work/$name" IOS_CC="$cc" "$work/$name/libhengetl.a" || return 1
    mkdir "$bundle" && cat >"$bundle/Info.plist" <<END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>dev.henge.tl.$name</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array>
<key>CFBundleVersion</key><string>1</string>
<key>LSRequiresIPhoneOS</key><true/>
<key>MinimumOSVersion</key><string>17.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
</dict></plist>
END
    (cd "$from" && $cc -O1 -g -Wall -Wno-unused-parameter -fblocks -fobjc-arc -Icore -Ihost -Idevices -Iios/Henge/Native \
        "$root/tests/test_tl_sim.m" ios/Henge/Native/henge-tl-app.m ios/Henge/Native/henge-tl.c ios/Henge/Native/henge-godot.c \
        host/jit_region.c "$work/$name/libhengetl.a" -ObjC -lz -lbz2 -lcompression $link -o "$bundle/$name") || return 1
    codesign -f -s - "$bundle"
}
# PROCESS NAME: waits for the build of NAME, and says what went wrong if anything did.
built() {
    wait "$1" && return
    grep -nE "error|Undefined symbols|^ +\"_|referenced from|ld:|make: \*\*\*" "$logs/$2.log" | head -60
    die "could not build $2"
}

step() { echo "--- $(date +%T) $*"; }

# NAME APP...: runs the test app NAME on the simulated iPad until it quits, and prints what it said.
as_app=1
runs=0
launch() {
    local name=$1 said answer pid n
    runs=$((runs + 1))
    said=$logs/said-$runs-$name
    shift
    export SIMCTL_CHILD_HENGE_TL_EXTRA_ARGS="--headless --audio-driver CoreAudio -- --frames=60 --sound"
    if [ $as_app = 0 ]; then
        SIMCTL_CHILD_TEST_TL_BARE=1 limit 120 xcrun simctl spawn "$ipad" "$work/$name.app/$name" "$@" 2>&1
        return
    fi
    answer=$(limit 200 xcrun simctl launch --stdout="$said.txt" --stderr="$said-errors.txt" "$ipad" "dev.henge.tl.$name" "$@" 2>&1)
    pid=${answer##*: }
    case $pid in
    "" | *[!0-9]*) echo "simctl launch said: $answer" ;;
    *)
        for ((n = 0; n < 90; n++)); do
            kill -0 "$pid" 2>/dev/null || break
            sleep 1
        done
        if kill -0 "$pid" 2>/dev/null; then
            echo "$name is still running after $n seconds"
            sample "$pid" 2 -file "$logs/stuck-$name.txt" >/dev/null 2>&1
            sed -n '/^Call graph/,/^Total number/p' "$logs/stuck-$name.txt" 2>/dev/null | head -45 | cut -c1-200
            kill "$pid"
        fi
        ;;
    esac
    cat "$said-errors.txt" "$said.txt" 2>/dev/null
}

# What the crash reports say, if there are any.
crashes() {
    local f
    sleep 8 # one takes a moment to be written
    for f in "$HOME"/Library/Logs/DiagnosticReports/*.ips; do
        [ -f "$f" ] || continue
        cp "$f" "$logs/"
        python3 -I - "$f" <<'END'
import json, sys
text = open(sys.argv[1]).read()
body = json.loads(text[text.index("\n"):])
images = body.get("usedImages", [])
print("crash of", body.get("procName"), body.get("exception"), body.get("termination"), body.get("asi"))
for thread in body.get("threads", []):
    for frame in thread["frames"][:25] if thread.get("triggered") else []:
        image = images[frame["imageIndex"]].get("name") if frame.get("imageIndex", len(images)) < len(images) else None
        print("   ", image or "?", frame.get("symbol") or hex(frame.get("imageOffset", 0)))
END
    done
    xcrun simctl spawn "$ipad" log show --last 6m --style compact --predicate 'process == "now" OR process == "before"' >"$logs/system.log" 2>&1
    grep -iE "audio|error|fault" "$logs/system.log" | tail -25 | cut -c1-240
}

# NAME WHAT: the game in the test app NAME. 0 if its tone came out: mixed for the iPad's output, and not silent.
play() {
    local name=$1 what=$2 log=$logs/game-$1.log how
    launch "$name" "$app" >"$log"
    if grep -qE "GAME sound: CoreAudio, loudest -[0-9]{1,2}\." "$log"; then how="plays its tone"
    elif grep -q "GAME sound:" "$log"; then how="runs, but is silent"
    elif grep -q "GAME started" "$log"; then how="started, then stopped"
    else how="did not start"; fi
    echo "| $version | $what | $how |" >>"$summary"
    echo "=== $version, $what: $how"
    grep -E "GAME |test_tl_sim:|henge: tl:|called a missing symbol|sound:|crashed|ERROR|WARNING|at: |uncaught" "$log" | head -40
    [ "$how" = "plays its tone" ]
}

build "$root" now >"$logs/now.log" 2>&1 &
now=$!
if [ -n "$before" ]; then
    build "$before" before >"$logs/before.log" 2>&1 &
    earlier=$!
fi
get_godot
built $now now
[ -z "$before" ] || built $earlier before

step "both test apps are built"
export_game mobile
step "the game is exported"

# The newest iPad Pro with the iOS that this Mac's Xcode is made for.
sdk=$(xcrun --sdk iphonesimulator --show-sdk-version)
ipad=$(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
found = [([int(n) for n in runtime.split("iOS-")[1].split("-")], device["udid"])
         for runtime, devices in json.load(sys.stdin)["devices"].items() if "iOS-" + sys.argv[1] + "-" in runtime
         for device in devices if device["name"].startswith("iPad Pro")]
print(max(found)[1] if found else "")' "${sdk%%.*}")
[ -n "$ipad" ] || die "no iPad Pro with iOS ${sdk%%.*} to simulate here"
limit 600 xcrun simctl bootstatus "$ipad" -b >"$logs/boot.log" 2>&1 || { tail -20 "$logs/boot.log"; die "the simulated iPad did not start"; }
xcrun simctl install "$ipad" "$work/now.app" || die "could not install the test app"
[ -z "$before" ] || xcrun simctl install "$ipad" "$work/before.app" || die "could not install the test app without the sound fix"
step "the simulated iPad has started: $(xcrun simctl list devices | grep "$ipad")"
# One that has just started keeps this Mac busy for a while.
for ((n = 0; n < 12; n++)); do
    [ "$(sysctl -n vm.loadavg | awk '{print int($2)}')" -ge 8 ] || break
    sleep 10
done
step "load: $(sysctl -n vm.loadavg)"

printf '| Godot | On a simulated iPad | Result |\n| --- | --- | --- |\n' >>"$summary"
launch now >"$logs/own.log"
if ! grep -q "its own sound:" "$logs/own.log"; then
    step "the test app did not get to its end as an app; trying it as a lone program"
    cat "$logs/own.log"
    crashes
    as_app=0
    launch now >"$logs/own.log"
fi
grep "its own sound:" "$logs/own.log" | tee -a "$summary" || { cat "$logs/own.log"; crashes; die "the test app does not run"; }
audible=1
grep -qE "status 0, [1-9][0-9]* frames" "$logs/own.log" || audible=0
step "now the game"

failed=0
play now "the game" || failed=1
if [ -n "$before" ] && play before "without the sound fix"; then
    echo "::error::the game is heard without the sound fix as well: this test does not show what it fixes"
    failed=1
fi
[ $failed = 0 ] || crashes
if [ $audible = 0 ]; then
    echo "::warning::this Mac's simulated iPad has no sound of its own, so the game's sound says nothing"
fi
exit $failed
