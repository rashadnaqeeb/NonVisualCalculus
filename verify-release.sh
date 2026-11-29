#!/bin/sh
# Checks that a release is complete for the Loadstone mod manager. Run on a Mac.
#
#   verify-release.sh <version>              the staged release in releases/ (or RELEASES_DIR),
#                                            before publishing
#   verify-release.sh --published <version>  the published GitHub release, after publishing
#
# Both check that loadstone-release.json is this version's, names exactly the Windows and macOS
# zips with their platform conditions, and carries the hash of the zip files beside it; that each
# zip holds the files the install steps rely on; that Loadstone validates the manifest; and that
# Loadstone installs the macOS zip into a scratch game folder (a folder holding an empty disco.app).
# The published check runs these on the assets downloaded from the release, after confirming the
# release is the latest and that the manifest at releases/latest/download (what Loadstone fetches)
# is the same file, then installs once more the way a player does: through the registry, with
# Loadstone downloading the release itself.
set -eu

repo="$(cd "$(dirname "$0")" && pwd)"
loadstone="${LOADSTONE_DIR:-$(dirname "$repo")/loadstone}"
cli="$loadstone/target/release/loadstone"
github_repo="rashadnaqeeb/NonVisualCalculus"
registry="github:rashadnaqeeb/loadstone-registry"

fail() { echo "verify-release: $*" >&2; exit 1; }

published=0
if [ "${1:-}" = "--published" ]; then
    published=1
    shift
fi
[ $# -eq 1 ] || fail "usage: verify-release.sh [--published] <version>"
version="${1#v}"
echo "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || fail "version must be three numbers, like 1.3.0"
[ -x "$cli" ] || fail "Loadstone CLI not found: $cli (run package-release.sh, or cargo build --release -p loadstone-cli in $loadstone)"

win_name="NonVisualCalculus-v$version.zip"
mac_name="NonVisualCalculus-macOS-v$version.zip"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if [ "$published" = 1 ]; then
    dir="$work/release"
    mkdir -p "$dir"
    latest="$(gh api "repos/$github_repo/releases/latest" --jq .tag_name)"
    [ "$latest" = "v$version" ] || fail "the latest release is $latest, not v$version"
    assets="$(gh release view "v$version" -R "$github_repo" --json assets --jq '.assets[].name')"
    for name in "$win_name" "$mac_name" loadstone-release.json; do
        printf '%s\n' "$assets" | grep -qxF "$name" || fail "release v$version has no asset $name"
    done
    gh release download "v$version" -R "$github_repo" -D "$dir" \
        -p "$win_name" -p "$mac_name" -p loadstone-release.json
    curl -fsSL "https://github.com/$github_repo/releases/latest/download/loadstone-release.json" \
        -o "$work/latest.json" || fail "releases/latest/download/loadstone-release.json did not download"
    cmp -s "$work/latest.json" "$dir/loadstone-release.json" \
        || fail "releases/latest/download/loadstone-release.json differs from the v$version asset"
else
    dir="${RELEASES_DIR:-$repo/releases}"
fi
json="$dir/loadstone-release.json"
[ -f "$json" ] || fail "not found: $json (write it with package-release.sh)"

python3 -I - "$json" "$version" "$dir" "$win_name" "$mac_name" <<'PY'
import hashlib, json, os, sys, zipfile
path, version, folder, win_name, mac_name = sys.argv[1:]
problems = []
with open(path, encoding="utf-8") as f:
    release = json.load(f)
if release.get("id") != "non-visual-calculus":
    problems.append(f"id is {release.get('id')!r}, not 'non-visual-calculus'")
if release.get("version") != version:
    problems.append(f"version is {release.get('version')!r}, not {version!r}")
if not release.get("releaseNotes"):
    problems.append("no releaseNotes")
expected = [(win_name, {"platform": "windows"}), (mac_name, {"platform": "macos"})]
artifacts = release.get("artifacts", [])
listed = [(a.get("file"), a.get("when")) for a in artifacts]
if listed != expected:
    problems.append(f"artifacts are {listed}, expected {expected}")
for artifact in artifacts:
    file = os.path.join(folder, artifact.get("file", ""))
    if not os.path.isfile(file):
        problems.append(f"artifact file not found: {file}")
        continue
    digest = hashlib.sha256()
    with open(file, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    if digest.hexdigest() != artifact.get("sha256"):
        problems.append(f"{artifact['file']}: sha256 {digest.hexdigest()} does not match the manifest's {artifact.get('sha256')}")

# What the install steps extract and expect, per zip (Loadstone reads backslash names as slashes).
plugin = "BepInEx/plugins/NonVisualCalculus/"
required = {
    win_name: ["winhttp.dll", "doorstop_config.ini", "prism.dll", "dotnet/coreclr.dll",
               "BepInEx/core/BepInEx.Unity.IL2CPP.dll",
               plugin + "NonVisualCalculus.dll", plugin + "NonVisualCalculus.Core.dll",
               plugin + "NonVisualCalculus.Module.dll"],
    mac_name: ["game/libdoorstop.dylib", "game/dotnet/libcoreclr.dylib",
               "game/BepInEx/core/BepInEx.Unity.IL2CPP.dll", "game/BepInEx/core/libdobby.dylib",
               "game/" + plugin + "NonVisualCalculus.dll", "game/" + plugin + "NonVisualCalculus.Core.dll",
               "game/" + plugin + "NonVisualCalculus.Module.dll", "game/" + plugin + "libprism.dylib",
               "game/" + plugin + "NAudio.Core.dll", "game/run-modded.sh",
               "game/NonVisualCalculus.app/Contents/Info.plist"],
}
for name, files in required.items():
    file = os.path.join(folder, name)
    if not os.path.isfile(file):
        continue
    with zipfile.ZipFile(file) as z:
        names = {n.replace("\\", "/") for n in z.namelist()}
    for needed in files:
        if needed not in names:
            problems.append(f"{name} is missing {needed}")
    if name == mac_name:
        extra = sorted(n for n in names if n.startswith("game/" + plugin + "NAudio.") and not n.endswith("/NAudio.Core.dll"))
        if extra:
            problems.append(f"{name} carries Windows-only NAudio assemblies: {extra}")

if problems:
    for p in problems:
        print(f"verify-release: {p}", file=sys.stderr)
    sys.exit(1)
print(f"{os.path.basename(path)}: version {version}, both zips present and hashed, zip contents complete")
PY

"$cli" validate --scope "$repo/loadstone-packages" "$json"

# Installs into a scratch game folder and checks the mod landed. $1 names the run; the rest are
# the install arguments that pick where the release comes from.
install_test() {
    label="$1"
    shift
    game="$work/$label/Disco Elysium"
    mkdir -p "$game/disco.app"
    "$cli" install non-visual-calculus --game-dir "$game" --state-dir "$work/$label/state" \
        --user-data "$work/$label/user-data" --yes "$@"
    for landed in BepInEx/plugins/NonVisualCalculus/NonVisualCalculus.dll BepInEx/core/BepInEx.Unity.IL2CPP.dll \
        libdoorstop.dylib run-modded.sh NonVisualCalculus.app/Contents/Info.plist; do
        [ -e "$game/$landed" ] || fail "$label install did not write $landed"
    done
    echo "$label install: OK"
}

install_test local --scope "$repo/loadstone-packages" --local-release "$json"
if [ "$published" = 1 ]; then
    install_test registry --registry "$registry"
fi
echo "verify-release: v$version is complete for Loadstone"
