#!/bin/sh
# Writes releases/loadstone-release.json, the release manifest the Loadstone mod manager reads:
# Loadstone's `package` command freezes loadstone-packages/non-visual-calculus.json for this
# version and hashes both mod zips (Windows and macOS, each tagged with its platform). The release
# notes are the version's CHANGELOG.md section, plus the same section of each translated changelog
# CHANGELOG.<language>.md (a BCP 47 tag such as fr or pt-BR) as that language's notes. Run on a
# Mac after build_release.ps1 and build_release.sh have filled releases/, then check the result
# with verify-release.sh. Loadstone is a checkout beside this repo (../loadstone), or wherever
# LOADSTONE_DIR points.
#
# Usage: package-release.sh [version]. The version, if given, must equal Directory.Build.props.
# RELEASES_DIR reads the zips from and writes the manifest to another folder instead of releases/.
set -eu

repo="$(cd "$(dirname "$0")" && pwd)"
loadstone="${LOADSTONE_DIR:-$(dirname "$repo")/loadstone}"
version="$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' "$repo/Directory.Build.props" | head -1)"
[ -n "$version" ] || { echo "Could not read Version from Directory.Build.props" >&2; exit 1; }
if [ $# -gt 0 ] && [ "${1#v}" != "$version" ]; then
    echo "Asked to package ${1#v}, but Directory.Build.props says $version" >&2
    exit 1
fi
[ -f "$loadstone/Cargo.toml" ] || {
    echo "Loadstone checkout not found: $loadstone (clone github.com/bradjrenshaw/loadstone beside this repo or set LOADSTONE_DIR)" >&2
    exit 1
}

releases="${RELEASES_DIR:-$repo/releases}"
win_zip="$releases/NonVisualCalculus-v$version.zip"
mac_zip="$releases/NonVisualCalculus-macOS-v$version.zip"
out="$releases/loadstone-release.json"
for required in "$win_zip" "$mac_zip"; do
    [ -f "$required" ] || { echo "Release artifact not found: $required" >&2; exit 1; }
done
# A manifest from an earlier run must not survive a failure here and be published.
rm -f "$out"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The section between "## V<version>" and the next "##" heading, as create-release.ps1 reads it.
section() {
    awk -v heading="## V$version" '
        $0 == heading { found = 1; next }
        found && /^##[ \t]/ { exit }
        found { print }
    ' "$1" > "$2"
    grep -q '[^[:space:]]' "$2" || { echo "$1 has no non-empty '## V$version' section" >&2; exit 1; }
}

section "$repo/CHANGELOG.md" "$work/notes.md"
set -- --notes-file "$work/notes.md"
for translated in "$repo"/CHANGELOG.*.md; do
    [ -f "$translated" ] || continue
    language="${translated##*/CHANGELOG.}"
    language="${language%.md}"
    section "$translated" "$work/notes.$language.md"
    set -- "$@" --notes-file "$language=$work/notes.$language.md"
done

# The committed manifest plus a packaging block naming this version's zips: the CLI's --artifact
# flag cannot attach the platform condition each zip needs.
python3 -I - "$repo/loadstone-packages/non-visual-calculus.json" "$work/non-visual-calculus.json" \
    "$win_zip" "$mac_zip" <<'PY'
import json, sys
source, out, win_zip, mac_zip = sys.argv[1:]
with open(source, encoding="utf-8") as f:
    manifest = json.load(f)
manifest["packaging"] = {"artifacts": [
    {"file": win_zip, "when": {"platform": "windows"}},
    {"file": mac_zip, "when": {"platform": "macos"}},
]}
with open(out, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2, ensure_ascii=False)
PY

(cd "$loadstone" && cargo build -q --release -p loadstone-cli)
cli="$loadstone/target/release/loadstone"
"$cli" package --manifest "$work/non-visual-calculus.json" --scope "$repo/loadstone-packages" \
    --version "v$version" "$@" --out "$out"
"$cli" validate --scope "$repo/loadstone-packages" "$out"
