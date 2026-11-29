# Publish a GitHub release for an existing, pushed tag: uploads the Windows and macOS mod zips and
# loadstone-release.json from releases\ with notes taken from the tag's CHANGELOG.md section. Run
# build_release.ps1 first, then on a Mac build_release.sh (the macOS zip compiles against interop
# generated from the Mac game) and package-release.sh, which hashes both zips into
# loadstone-release.json. Refuses to publish unless that manifest is this version's and its hashes
# match the zips.

param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string]$VersionTag
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Fail {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    [Console]::Error.WriteLine($Message)
    exit 1
}

function Invoke-Checked {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Description,

        [Parameter(Mandatory = $true)]
        [scriptblock]$Command
    )

    & $Command
    if ($LASTEXITCODE -ne 0) {
        Fail "$Description failed with exit code $LASTEXITCODE."
    }
}

function Get-ChangelogSection {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ChangelogPath,

        [Parameter(Mandatory = $true)]
        [string]$ReleaseTitle
    )

    $lines = Get-Content -LiteralPath $ChangelogPath
    $heading = "## $ReleaseTitle"
    $startIndex = -1

    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -eq $heading) {
            $startIndex = $i
            break
        }
    }

    if ($startIndex -lt 0) {
        Fail "Could not find changelog section '$heading' in $ChangelogPath."
    }

    $endIndex = $lines.Count
    for ($i = $startIndex + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^##\s+') {
            $endIndex = $i
            break
        }
    }

    $sectionLines = @()
    if ($endIndex -gt ($startIndex + 1)) {
        $sectionLines = $lines[($startIndex + 1)..($endIndex - 1)]
    }

    $section = ($sectionLines -join [Environment]::NewLine).Trim()
    if ([string]::IsNullOrWhiteSpace($section)) {
        Fail "Changelog section '$heading' is empty."
    }

    return $section
}

function Assert-LoadstoneRelease {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ManifestPath,

        [Parameter(Mandatory = $true)]
        [string]$Version,

        [Parameter(Mandatory = $true)]
        [string[]]$Artifacts
    )

    $release = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $rerun = "re-run package-release.sh on a Mac"
    if ($release.version -ne $Version) {
        Fail "$ManifestPath is for version '$($release.version)', not '$Version'; $rerun."
    }

    $listed = @($release.artifacts | ForEach-Object { $_.file })
    $expected = @($Artifacts | ForEach-Object { Split-Path -Leaf $_ })
    if (($listed -join "|") -ne ($expected -join "|")) {
        Fail "$ManifestPath lists artifacts '$($listed -join ", ")', expected '$($expected -join ", ")'; $rerun."
    }

    foreach ($artifact in $release.artifacts) {
        $file = Join-Path (Split-Path -Parent $ManifestPath) $artifact.file
        $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne $artifact.sha256) {
            Fail "$($artifact.file) does not match the sha256 in $ManifestPath; $rerun."
        }
    }
}

# Installers from before Loadstone find the mod zip by the asset name pattern
# NonVisualCalculus-v<maj>.<min>.<patch>.zip and parse that version with semver, and the mod's update
# check parses the tag, so only a strict three-part tag produces a release they can consume.
if ($VersionTag -notmatch '^v\d+\.\d+\.\d+$') {
    Fail "Version tag must be lowercase 'v' plus a three-part version, for example v1.0.0."
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$releaseDir = Join-Path $scriptDir "releases"
$changelogPath = Join-Path $scriptDir "CHANGELOG.md"
$zipPath = Join-Path $releaseDir "NonVisualCalculus-$VersionTag.zip"
$macZipPath = Join-Path $releaseDir "NonVisualCalculus-macOS-$VersionTag.zip"
$loadstoneReleasePath = Join-Path $releaseDir "loadstone-release.json"
$releaseTitle = "V$($VersionTag.Substring(1))"

Push-Location $scriptDir
try {
    $null = & git rev-parse --verify --quiet "refs/tags/$VersionTag"
    if ($LASTEXITCODE -ne 0) {
        Fail "Tag '$VersionTag' does not exist in the local repository."
    }

    if (-not (Test-Path -LiteralPath $zipPath -PathType Leaf)) {
        Fail "Release zip not found: $zipPath"
    }

    if (-not (Test-Path -LiteralPath $macZipPath -PathType Leaf)) {
        Fail "macOS zip not found: $macZipPath (build it with build_release.sh on a Mac)"
    }

    if (-not (Test-Path -LiteralPath $loadstoneReleasePath -PathType Leaf)) {
        Fail "Release manifest not found: $loadstoneReleasePath (write it with package-release.sh on a Mac)"
    }

    # The manifest must be this version's and hash these very zips, or Loadstone refuses the
    # download; a zip rebuilt after package-release.sh ran fails here.
    Assert-LoadstoneRelease -ManifestPath $loadstoneReleasePath -Version $VersionTag.Substring(1) `
        -Artifacts @($zipPath, $macZipPath)

    $null = & git ls-remote --exit-code --tags origin "refs/tags/$VersionTag"
    if ($LASTEXITCODE -ne 0) {
        Fail "Tag '$VersionTag' does not exist on remote 'origin'."
    }

    $releaseNotes = Get-ChangelogSection -ChangelogPath $changelogPath -ReleaseTitle $releaseTitle
    $notesFile = Join-Path ([System.IO.Path]::GetTempPath()) "NonVisualCalculus-$VersionTag-release-notes.md"
    Set-Content -LiteralPath $notesFile -Value $releaseNotes -Encoding UTF8

    try {
        # gh.exe by extension: a bare 'gh' can resolve to the extensionless Git Bash
        # wrapper in ~/bin, which PowerShell ShellExecutes as a silent no-op with exit 0.
        if ($null -eq (Get-Command gh.exe -ErrorAction SilentlyContinue)) {
            Fail "GitHub CLI executable 'gh.exe' was not found on PATH."
        }

        Invoke-Checked "GitHub release creation" {
            & gh.exe release create $VersionTag $zipPath $macZipPath $loadstoneReleasePath --title $releaseTitle --notes-file $notesFile
        }
    }
    finally {
        if (Test-Path -LiteralPath $notesFile) {
            Remove-Item -LiteralPath $notesFile -Force
        }
    }
}
finally {
    Pop-Location
}
