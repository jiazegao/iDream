#!/bin/bash
# Exports a small game (tests/godot/game) with Godot itself and runs it through the loader on a Mac the way an iPad
# would: tl/tools/tlios refuses what iOS lacks, tests/test_tl_app is the iPad app's own way of starting it. Made for
# GitHub's Macs (.github/workflows/test-godot.yml): it downloads Godot and its export templates (over 1 GB) into WORK,
# and puts the templates where Godot looks for them. It deletes nothing.
#
# usage: tests/godot/run.sh VERSION WORK [OLD_TLIOS]
#   VERSION    as Godot's releases name it: 4.8, 4.4.1
#   WORK       a folder that does not exist yet
#   OLD_TLIOS  tlios from before the Godot changes, run as well to see what it did
# Fails if the game does not run without a window through tlios. Runs with a window only report: how much of Godot's
# drawing a virtual Mac's GPU can do is not ours to judge.
set -u -o pipefail
version=$1
old=${3:-}
[ ! -e "$2" ] || { echo "run.sh: $2 is there already" >&2; exit 2; }
mkdir -p "$2" && work=$(cd "$2" && pwd) || exit 2
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tlios=$root/tl/build/tlios
glue=$root/build/test_tl_app
release=https://github.com/godotengine/godot/releases/download/$version-stable
summary=${GITHUB_STEP_SUMMARY:-/dev/stdout}
logs=$work/logs
mkdir -p "$logs"
failed=0

die() { echo "run.sh: $*" >&2; exit 2; }
# SECONDS COMMAND...: stops the command (SIGALRM, code 142) when its time is up.
limit() { perl -e 'alarm shift; exec @ARGV or die "$ARGV[0]: $!\n"' "$@"; }
# A file of Godot's release, checked against the release's own list of sums.
fetch() {
    curl -fsSL --retry 3 -o "$work/$1" "$release/$1" || die "could not download $1"
    (cd "$work" && grep "  $1\$" SHA512-SUMS.txt | shasum -a 512 -c -) || die "$1 is not what Godot published"
}

curl -fsSL --retry 3 -o "$work/SHA512-SUMS.txt" "$release/SHA512-SUMS.txt" || die "no Godot $version"
editor=$(grep -oE "Godot_v$version-stable_macos\.(arm64|universal)\.zip" "$work/SHA512-SUMS.txt" | sort -u | head -1)
templates=Godot_v$version-stable_export_templates.tpz
[ -n "$editor" ] || die "no Mac editor for Godot $version"
fetch "$editor"
fetch "$templates"
ditto -x -k "$work/$editor" "$work/editor" || die "could not unpack $editor"
godot=$(ls "$work"/editor/*.app/Contents/MacOS/Godot) || die "no editor in $editor"
unzip -q "$work/$templates" templates/macos.zip templates/version.txt -d "$work" || die "could not unpack $templates"
installed="$HOME/Library/Application Support/Godot/export_templates/$(tr -d '[:space:]' <"$work/templates/version.txt")"
mkdir -p "$installed" && cp "$work"/templates/* "$installed" || die "could not install the templates"

# RENDERER: exports the game for it; $app and $exe are then the game and its program.
export_game() {
    local out=$work/$1
    mkdir "$out" && cp -R "$here/game" "$out/project" || die "could not copy the game"
    sed -i '' "s|^renderer/rendering_method=.*|renderer/rendering_method=\"$1\"|" "$out/project/project.godot"
    limit 300 "$godot" --headless --path "$out/project" --import >"$logs/$1-import.log" 2>&1
    limit 300 "$godot" --headless --path "$out/project" --export-release macOS "$out/game.zip" >"$logs/$1-export.log" 2>&1
    [ -s "$out/game.zip" ] || { tail -20 "$logs/$1-import.log" "$logs/$1-export.log"; die "Godot did not export the game"; }
    ditto -x -k "$out/game.zip" "$out" || die "could not unpack the game"
    app=$(ls -d "$out"/*.app)
    exe=$(ls "$app"/Contents/MacOS/*)
}

# NAME WHAT COMMAND...: runs the game one way and reports whether it got to its last frame. 0 if so.
run() {
    local name=$1 what=$2 log=$logs/$1.log code how
    shift 2
    limit 60 "$@" >"$log" 2>&1
    code=$?
    if grep -q "GAME finished" "$log"; then how="ran to the end"
    elif grep -q "Couldn't load project data" "$log"; then how="did not find its data"
    elif [ $code -eq 142 ]; then how="still going after a minute"
    elif grep -q "GAME started" "$log"; then how="started, then stopped (code $code)"
    else how="stopped before it started (code $code)"; fi
    echo "| $version | $what | $how |" >>"$summary"
    echo "=== $version, $what: $how"
    grep -E "GAME |henge: tl: a Godot|called a missing symbol|not implemented|crashed|ERROR|FATAL|NSAlert|uncaught" "$log" | sort | uniq -c | sort -rn | head -25
    grep -q "GAME finished" "$log"
}

printf '| Godot | Run | Result |\n| --- | --- | --- |\n' >>"$summary"

# Without a window: finding the game's data, the certificates, the main loop.
export_game mobile
python3 -I "$root/tl/tools/tl_ios_gap.py" --deny "$work/deny.txt" "$app" >"$logs/ios-gap.txt" || die "could not work out what iOS lacks"
echo "=== what iOS lacks that Godot $version asks for:"
cat "$logs/ios-gap.txt"
run native-headless "on the Mac itself, no window" "$exe" --headless -- --frames=60 || echo "::warning::the exported game does not run on this Mac at all"
if [ -n "$old" ]; then
    run old-headless "before the changes, no window" "$old" -deny "$work/deny.txt" "$exe" --headless -- --frames=60
    # A second copy with its data under the name Godot looked for then, to see what comes after that.
    mkdir "$work/renamed" && cp -R "$app" "$work/renamed/" || die "could not copy the exported game"
    renamed=$work/renamed/$(basename "$app")
    cp "$renamed"/Contents/Resources/*.pck "$renamed/Contents/Resources/tlios.pck"
    run old-headless-data "before the changes, no window, data put where it looked" "$old" -deny "$work/deny.txt" \
        "$renamed/Contents/MacOS/$(basename "$exe")" --headless -- --frames=60
fi
run new-headless "as on an iPad, no window" "$tlios" -deny "$work/deny.txt" "$exe" --headless -- --frames=60 || failed=1

# With a window, in both of Godot's ways of drawing on a Mac. tlios gets the options the iPad app would add
# (henge_godot_options); test_tl_app adds them itself.
case $version in
4.[0-4] | 4.[0-4].*) compatibility=(--rendering-method mobile) ;;
*) compatibility=(--rendering-driver opengl3_angle) ;;
esac
as_on_ipad() { # NAME WHAT OPTION...
    local name=$1 what=$2
    shift 2
    run "$name" "$what" "$tlios" -deny "$work/deny.txt" -screen 1180x820 -snap "$work/pictures-$name" -every 2 "$exe" "$@" -- --frames=300
}
for renderer in mobile gl_compatibility; do
    [ $renderer = mobile ] || export_game $renderer
    run "$renderer-native" "on the Mac itself, $renderer" "$exe" -- --frames=300
    if [ $renderer = mobile ]; then
        as_on_ipad mobile-tlios "as on an iPad, mobile"
        as_on_ipad mobile-full "as on an iPad, mobile, full screen" --fullscreen
    else
        as_on_ipad gl_compatibility-tlios "as on an iPad, gl_compatibility" "${compatibility[@]}"
    fi
    [ -x "$glue" ] && HENGE_TL_EXTRA_ARGS="-- --frames=300" run "$renderer-app" "started by the iPad app's code, $renderer" "$glue" "$app" "$work/pictures-$renderer-app" 2
done
exit $failed
