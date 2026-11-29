---
name: release
description: Cut and publish a mod release end to end - set the version, promote the changelog's Unreleased section, test, build the Windows and macOS zips and loadstone-release.json, verify them, commit, tag, push, publish the GitHub release, verify the published release installs through Loadstone and meets the update-check contract, delete the staged artifacts, redeploy the Debug build to the local game. Use when asked to release version X.Y.Z. Not for rebuilding artifacts without publishing - that is build_release.ps1 / build_release.sh directly.
argument-hint: <version>
---

A release ships both platforms: the Windows zip is built by the PowerShell script on Windows, the macOS zip and the release manifest by the shell scripts on an Apple Silicon Mac (the macOS zip compiles against `BepInEx/interop` generated from the Mac game, which differs from the Windows one). Players install through the Loadstone mod manager (CLAUDE.md, Loadstone), which reads the release's `loadstone-release.json` asset and nothing else: a release without it, or with one whose hashes do not match the zips, cannot be installed or updated by anyone. The release manifest needs the Loadstone checkout beside this repo. The mod ships no installer of its own. The repo folder is shared between the Mac and the Windows VM, so both write into the same `releases/`. When this session runs on the Mac, run each `.ps1` below in the VM with `vmps <script>.ps1 [args]` from the repo root (the `parallels` skill); when it runs on Windows, build the macOS zip on the Mac or ask the user to.

Publish the release whose version is given as the argument. The argument is a bare three-part version like `1.2.0`; strip a leading `v` if one was typed. Work through the phases in order; each is a gate for the next, and everything before Phase 4 leaves nothing public, so a failure there just stops.

## Phase 0 - preconditions

- The version must match `\d+\.\d+\.\d+` exactly. This is a hard contract, not a style rule: installers from before Loadstone, still on players' machines, identify the mod zip asset by the name pattern `NonVisualCalculus-v<maj>.<min>.<patch>.zip` and parse that version with semver, Loadstone parses the tag with semver, and the mod's launch update check parses the release tag with `System.Version` (`src/NonVisualCalculus.Core/Updates/UpdateCheck.cs`). A two-part or suffixed version publishes a release they cannot consume, and because the installers read `releases/latest`, that breaks every new install immediately, not just the new version.
- The version must be strictly greater than the newest existing `v*` tag (semver order; no tags at all is fine). An equal or lower version makes the update check silently stop announcing to players on newer builds.
- On `main`, working tree clean, `main` not behind `origin/main` (`git fetch origin` and compare), and `gh auth status` succeeds.
- The Loadstone checkout is at `../loadstone` (or `LOADSTONE_DIR` points at one) and `cargo build --release -p loadstone-cli` succeeds there. Without it there is no `loadstone-release.json`, so stop rather than publish without one.
- The game may stay running until the final Debug redeploy in Phase 5: everything else builds Release, which never deploys, so no game DLL is touched before then.

## Phase 1 - version and changelog

- Set `<Version>` in `Directory.Build.props` to the target (skip the edit if already set). This is the single version source: `build_release.ps1` names the zip from it, and the same value is compiled into `BuildVersion.Value`, which is what the running mod compares against the release tag.
- `CHANGELOG.md`: if a `## V<version>` section already exists with content, use it as is. Otherwise retitle the `## Unreleased` section to `## V<version>`. The retitle is the only changelog edit that never needs approval; every change to entry text does. Check `git log v<previous>..HEAD` for player-facing changes the section is missing, but never add, reword, delete, or draft entries without showing the user the exact proposed text and getting their approval first: this text becomes the published GitHub release notes verbatim.
- Leave a fresh empty `## Unreleased` heading at the top so future work has its standing slot.
- The heading format is `## V<version>` with a capital V. `create-release.ps1` extracts the notes by finding exactly that heading and fails on a missing or empty section.
- Translated changelogs, if the repo has any, are `CHANGELOG.<language>.md` beside `CHANGELOG.md` (a BCP 47 tag such as `fr` or `pt-BR`). Give each the same retitle, and each needs a non-empty `## V<version>` section, translated from the English one with the same approval rule: `package-release.sh` passes them to Loadstone as that language's release notes and fails on a missing section.

## Phase 2 - test and build

- `dotnet test NonVisualCalculus.slnx` must be green.
- `powershell.exe -NoProfile -File build_release.ps1`, producing `releases\NonVisualCalculus-v<version>.zip`. The project settings allow exactly this invocation, run from the repo root: no `cd &&` or environment-variable prefix, or the permission rule won't match.
- If the script still cannot be run (the allow rules were removed, or a different environment), perform its steps directly with allowed tools instead, reading the script first so the replication stays faithful: for the zip, `dotnet build -c Release`, stage the BepInEx zip contents plus plugin DLLs, audio assets, lang files, descriptions, and prism.dll exactly as build_release.ps1 lays them out, and zip with clean forward-slash relative paths (python zipfile works).
- `./build_release.sh` on the Mac, producing `releases/NonVisualCalculus-macOS-v<version>.zip`. Keep the asset name `NonVisualCalculus-macOS-v<maj>.<min>.<patch>.zip`; the Windows zip pattern above does not match it. The zip must hold `install.sh`, `README.md` and `game/` with `libdoorstop.dylib`, `dotnet/libcoreclr.dylib`, `BepInEx/core/BepInEx.Unity.IL2CPP.dll`, `BepInEx/core/libdobby.dylib`, `BepInEx/plugins/NonVisualCalculus/` (plugin, module, `libprism.dylib`, `NAudio.Core.dll` and no other NAudio assembly, assets, lang, descriptions), `run-modded.sh` and `NonVisualCalculus.app`.
- `sh package-release.sh <version>` on the Mac, last, once both zips are in `releases/`: it refuses a version other than `Directory.Build.props`'s, writes `releases/loadstone-release.json` (the version's changelog section as notes, plus each translated changelog's, the install steps frozen, both zips hashed with their platform conditions) and validates it. Run the repo's shell scripts with `sh`, since git does not record their executable bit. A validation warning about `releaseNotes` translations (not translated at all, or some languages missing) is expected while the changelogs are not translated into every language; any other warning or error stops the release. Any artifact rebuilt afterwards needs this re-run, or the hashes no longer match and Loadstone refuses the download.
- `sh verify-release.sh <version>` on the Mac must end with `v<version> is complete for Loadstone`. It checks the manifest's version, that it names exactly the two zips with their platforms and hashes, that each zip holds the files the install steps need, validates it, and installs the macOS zip through Loadstone into a scratch game folder. The Windows zip's install can only be checked by its contents on the Mac.
- Build before committing or tagging, so a failed build pushes nothing. At this point the tree holds exactly the release edits, so the artifacts match the commit about to be made.

## Phase 3 - commit, tag, push

- One commit with the version and changelog edits (plus anything else this release session prepared), message `Release <version>`. If nothing changed (a re-run), skip the commit.
- `git tag v<version>`, then `git push origin main v<version>`.

## Phase 4 - publish

- Re-run `sh verify-release.sh <version>` on the Mac first, so a zip rebuilt since Phase 2 cannot ship against a stale manifest.
- `powershell.exe -NoProfile -File create-release.ps1 v<version>` (same allowed invocation form as Phase 2). It re-verifies the tag exists locally and on origin, finds the three artifacts, refuses a `loadstone-release.json` whose version or zip hashes do not match, extracts the changelog section, and runs `gh release create` with the Windows zip, macOS zip and loadstone-release.json attached.
- If PowerShell is blocked (same as Phase 2), or the session runs on the Mac where `gh` is authenticated, replicate: extract the lines between `## V<version>` and the next `##` heading into a notes file, then `gh release create v<version> releases/NonVisualCalculus-v<version>.zip releases/NonVisualCalculus-macOS-v<version>.zip releases/loadstone-release.json --title "V<version>" --notes-file <notes>`. All three files go in this one command; never publish without `loadstone-release.json`, because `releases/latest` moves to the new release the moment it is created and every Loadstone install fails until the manifest is there.

## Phase 5 - verify and clean up

- `sh verify-release.sh --published <version>` on the Mac must end with `v<version> is complete for Loadstone`. It confirms `releases/latest` is `v<version>` (what the update check announces from), that the assets `NonVisualCalculus-v<version>.zip` (what pre-Loadstone installers' name pattern must match), `NonVisualCalculus-macOS-v<version>.zip` and `loadstone-release.json` are attached, that the manifest at `releases/latest/download/loadstone-release.json` (what Loadstone fetches) is that asset, then runs the Phase 2 checks on the downloaded assets and installs once more the way a player does, through the registry with Loadstone downloading the release itself. Tell the user the result.
- If it fails because `loadstone-release.json` is missing or wrong but the zips are right, attach the Phase 2 manifest with `gh release upload v<version> releases/loadstone-release.json --clobber` and run the check again; this replaces only the manifest, never a zip. If a zip is wrong, see the re-run notes below.
- Only after the published check passes, delete `releases\NonVisualCalculus-v<version>.zip`, `releases/NonVisualCalculus-macOS-v<version>.zip` and `releases/loadstone-release.json`. `create-release.ps1` and `verify-release.sh` check that the files agree with each other, not that they were freshly built, so a set left behind can be republished stale by a future run that skipped a build.
- Finish with `dotnet build NonVisualCalculus.slnx -c Debug` on each machine whose game carries a dev build (the Mac, and the Windows VM if it is in use), so the deployed local game build carries the released version (only Debug deploys, so until this runs the game still loads the pre-bump build and its update check compares against the wrong version). If the running game holds the DLLs locked and the deploy is skipped (`MSB3021`), carry the cycle per CLAUDE.md: close the game, rebuild, relaunch through Steam.

## Failure and re-run notes

- Every phase is re-runnable. If publish fails after the tag was pushed, fix the cause and re-run `create-release.ps1` - the tag and artifacts are still valid.
- If the release was created without `loadstone-release.json`, it is the latest release and Loadstone cannot install the mod at all, so attach the manifest (Phase 5) before anything else.
- If the release was created wrong, `gh release delete v<version>` removes the release and its assets but keeps the tag; re-run Phase 4. Delete and re-push the tag only if the tagged commit itself is wrong.
- Do not edit a published release's zip by re-uploading under the same name unless the version is bumped: installs in the wild key on the asset digest and version name, and a silently different artifact under an already-announced version is exactly the stale-data failure this mod exists to avoid.
