# Sourced by run.sh and sim.sh, with Godot's version in $version and a folder that does not exist yet in $work: the test
# game (game/), exported with Godot itself. Made for GitHub's Macs: get_godot downloads Godot and its export templates
# (over 1 GB) into $work, and puts the templates where Godot looks for them. Nothing here deletes anything.
[ ! -e "$work" ] || { echo "$0: $work is there already" >&2; exit 2; }
mkdir -p "$work" && work=$(cd "$work" && pwd) || exit 2
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
release=https://github.com/godotengine/godot/releases/download/$version-stable
summary=${GITHUB_STEP_SUMMARY:-/dev/stdout}
logs=$work/logs
mkdir -p "$logs"

die() { echo "$(basename "$0"): $*" >&2; exit 2; }
# SECONDS COMMAND...: stops the command (SIGALRM, code 142) when its time is up.
limit() { perl -e 'alarm shift; exec @ARGV or die "$ARGV[0]: $!\n"' "$@"; }
# A file of Godot's release, checked against the release's own list of sums.
fetch() {
    curl -fsSL --retry 3 -o "$work/$1" "$release/$1" || die "could not download $1"
    (cd "$work" && grep "  $1\$" SHA512-SUMS.txt | shasum -a 512 -c -) || die "$1 is not what Godot published"
}

# $godot is then its program.
get_godot() {
    curl -fsSL --retry 3 -o "$work/SHA512-SUMS.txt" "$release/SHA512-SUMS.txt" || die "no Godot $version"
    local editor templates installed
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
}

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
