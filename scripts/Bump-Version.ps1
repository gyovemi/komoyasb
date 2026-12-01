<#
.SYNOPSIS
    Single-source version synchronization and release tagging utility for komoyasb.
.DESCRIPTION
    Atomically updates version strings across all project manifests:
    - ui/package.json (top-level "version": "x.y.z")
    - ui/src-tauri/Cargo.toml (version = "x.y.z" under [package])
    - ui/src-tauri/tauri.conf.json (top-level "version": "x.y.z")
    - runner/Cargo.toml (version = "x.y.z" under [package])
    - CHANGELOG.md (transforms [Unreleased] header to [x.y.z] - YYYY-MM-DD if file exists)
    Optionally stages/commits modified manifests and creates an annotated Git release tag.
.PARAMETER Version
    Semantic version string (e.g. "1.0.0", "1.0.1-rc.1"). Must match regex ^\d+\.\d+\.\d+(-[a-zA-Z0-9.]+)?$.
.PARAMETER Commit
    Stages and commits modified manifests with commit message 'chore(release): v<Version>'.
.PARAMETER Tag
    Creates an annotated Git tag 'v<Version>'.
.PARAMETER DryRun
    Simulates modifications and Git operations without writing to disk.
.PARAMETER RepoRoot
    Optional explicit repository root path. Useful for isolated testing and scriptblock execution.
.EXAMPLE
    .\scripts\Bump-Version.ps1 -Version 1.0.0 -DryRun
.EXAMPLE
    .\scripts\Bump-Version.ps1 -Version 1.0.0
.EXAMPLE
    .\scripts\Bump-Version.ps1 -Version 1.0.0 -Commit -Tag
.NOTES
    Part of the komoyasb desktop automation suite.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidatePattern('^\d+\.\d+\.\d+(-[a-zA-Z0-9.]+)?$')]
    [string]$Version,

    [Parameter(Mandatory = $false)]
    [switch]$Commit,

    [Parameter(Mandatory = $false)]
    [switch]$Tag,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [string]$RepoRoot = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Update-CargoPackageVersion {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [Parameter(Mandatory = $true)]
        [string]$NewVersion
    )

    $cargoRaw = [System.IO.File]::ReadAllText($FilePath, [System.Text.Encoding]::UTF8)
    $lines = $cargoRaw -split "\r?\n"
    $inPackage = $false
    $replacedCargo = $false
    $currentCargoVersion = "unknown"
    $newCargoLines = @()
    foreach ($line in $lines) {
        if ($line -match '^\s*\[package\]\s*$') {
            $inPackage = $true
            $newCargoLines += $line
            continue
        }
        if ($inPackage -and $line -match '^\s*\[.*\]\s*$') {
            $inPackage = $false
        }
        if ($inPackage -and (-not $replacedCargo) -and $line -match '^\s*version\s*=\s*"([^"]+)"') {
            $currentCargoVersion = $Matches[1]
            $newCargoLines += ($line -replace 'version\s*=\s*"[^"]+"', "version = `"$NewVersion`"")
            $replacedCargo = $true
            continue
        }
        $newCargoLines += $line
    }
    if (-not $replacedCargo) {
        throw "Failed to locate 'version = ...' under [package] in $FilePath"
    }
    return @{
        CurrentVersion = $currentCargoVersion
        UpdatedContent = ($newCargoLines -join [System.Environment]::NewLine)
    }
}

function Update-JsonTopLevelVersion {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [Parameter(Mandatory = $true)]
        [string]$NewVersion
    )

    $raw = [System.IO.File]::ReadAllText($FilePath, [System.Text.Encoding]::UTF8)
    $rx = [regex]::new('(?m)^([ \t]*"version"\s*:\s*)"([^"]+)"')
    $match = $rx.Match($raw)
    if (-not $match.Success) {
        throw "Failed to locate top-level `"version`" property in $FilePath"
    }
    $currentVersion = $match.Groups[2].Value
    $updated = $rx.Replace($raw, "`$1`"$NewVersion`"", 1)
    return @{
        CurrentVersion = $currentVersion
        UpdatedContent = $updated
    }
}

# Determine repository root
if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
    $resolvedRepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
} else {
    $scriptDir = $PSScriptRoot
    if ($scriptDir -and (Test-Path -LiteralPath (Join-Path $scriptDir "..\ui\package.json"))) {
        $resolvedRepoRoot = (Resolve-Path (Join-Path $scriptDir "..")).Path
    } elseif ($scriptDir -and (Test-Path -LiteralPath (Join-Path $scriptDir "ui\package.json"))) {
        $resolvedRepoRoot = (Resolve-Path $scriptDir).Path
    } else {
        $resolvedRepoRoot = (Get-Location).Path
    }
}

$pkgJsonPath         = Join-Path $resolvedRepoRoot "ui\package.json"
$cargoTomlPath       = Join-Path $resolvedRepoRoot "ui\src-tauri\Cargo.toml"
$tauriConfPath       = Join-Path $resolvedRepoRoot "ui\src-tauri\tauri.conf.json"
$runnerCargoTomlPath = Join-Path $resolvedRepoRoot "runner\Cargo.toml"
$changelogPath       = Join-Path $resolvedRepoRoot "CHANGELOG.md"

if (-not (Test-Path -LiteralPath $pkgJsonPath)) {
    throw "Manifest not found: $pkgJsonPath"
}
if (-not (Test-Path -LiteralPath $cargoTomlPath)) {
    throw "Manifest not found: $cargoTomlPath"
}
if (-not (Test-Path -LiteralPath $tauriConfPath)) {
    throw "Manifest not found: $tauriConfPath"
}
if (-not (Test-Path -LiteralPath $runnerCargoTomlPath)) {
    throw "Manifest not found: $runnerCargoTomlPath"
}

# 1. Update ui/package.json (top-level "version" only)
$pkgResult = Update-JsonTopLevelVersion -FilePath $pkgJsonPath -NewVersion $Version
$currentPkgVersion = $pkgResult.CurrentVersion
$newPkgJsonRaw = $pkgResult.UpdatedContent

# 2. Update ui/src-tauri/Cargo.toml (only under [package])
$cargoResult = Update-CargoPackageVersion -FilePath $cargoTomlPath -NewVersion $Version
$currentCargoVersion = $cargoResult.CurrentVersion
$newCargoRaw = $cargoResult.UpdatedContent

# 3. Update ui/src-tauri/tauri.conf.json (top-level "version" only)
$tauriResult = Update-JsonTopLevelVersion -FilePath $tauriConfPath -NewVersion $Version
$currentTauriVersion = $tauriResult.CurrentVersion
$newTauriRaw = $tauriResult.UpdatedContent

# 4. Update runner/Cargo.toml (only under [package])
$runnerCargoResult = Update-CargoPackageVersion -FilePath $runnerCargoTomlPath -NewVersion $Version
$currentRunnerCargoVersion = $runnerCargoResult.CurrentVersion
$newRunnerCargoRaw = $runnerCargoResult.UpdatedContent

# 5. Update CHANGELOG.md (if present)
$changelogUpdated = $false
$newChangelogRaw = $null
$hasChangelog = Test-Path -LiteralPath $changelogPath
if ($hasChangelog) {
    $changelogRaw = [System.IO.File]::ReadAllText($changelogPath, [System.Text.Encoding]::UTF8)
    $today = (Get-Date).ToString("yyyy-MM-dd")
    if ($changelogRaw -match "\[$([regex]::Escape($Version))\]") {
        $newChangelogRaw = $changelogRaw
    } elseif ($changelogRaw -match '(?m)^##\s+\[Unreleased\]') {
        $newChangelogRaw = $changelogRaw -replace '(?m)^##\s+\[Unreleased\]', "## [Unreleased]`r`n`r`n## [$Version] - $today"
        $changelogUpdated = $true
    } else {
        $newChangelogRaw = $changelogRaw + "`r`n`r`n## [$Version] - $today`r`n"
        $changelogUpdated = $true
    }
}

# Display planned / applied updates
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  Komoyasb Version Synchronization Engine                      " -ForegroundColor White
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "Target Version : $Version" -ForegroundColor Green
Write-Host "DryRun Mode    : $DryRun" -ForegroundColor Yellow
Write-Host "----------------------------------------------------------------"
Write-Host "  ui/package.json           : $currentPkgVersion -> $Version" -ForegroundColor $(if ($currentPkgVersion -eq $Version) { "DarkGray" } else { "Yellow" })
Write-Host "  ui/src-tauri/Cargo.toml   : $currentCargoVersion -> $Version" -ForegroundColor $(if ($currentCargoVersion -eq $Version) { "DarkGray" } else { "Yellow" })
Write-Host "  ui/src-tauri/tauri.conf   : $currentTauriVersion -> $Version" -ForegroundColor $(if ($currentTauriVersion -eq $Version) { "DarkGray" } else { "Yellow" })
Write-Host "  runner/Cargo.toml         : $currentRunnerCargoVersion -> $Version" -ForegroundColor $(if ($currentRunnerCargoVersion -eq $Version) { "DarkGray" } else { "Yellow" })
if ($hasChangelog) {
    $clMsg = if ($changelogUpdated) { "Updated header for [$Version]" } else { "Already contains entry for [$Version]" }
    Write-Host "  CHANGELOG.md              : $clMsg" -ForegroundColor $(if ($changelogUpdated) { "Yellow" } else { "DarkGray" })
} else {
    Write-Host "  CHANGELOG.md              : (File not found, skipping)" -ForegroundColor DarkGray
}

if ($DryRun) {
    Write-Host "`n[DRY-RUN] Zero files modified on disk." -ForegroundColor Green
    if ($Commit) {
        Write-Host "[DRY-RUN] Would execute: git add ui/package.json ui/src-tauri/Cargo.toml ui/src-tauri/tauri.conf.json runner/Cargo.toml" -ForegroundColor DarkCyan
        if ($hasChangelog) {
            Write-Host "[DRY-RUN] Would execute: git add CHANGELOG.md" -ForegroundColor DarkCyan
        }
        Write-Host "[DRY-RUN] Would execute: git commit -m `"chore(release): v$Version`"" -ForegroundColor DarkCyan
    }
    if ($Tag) {
        Write-Host "[DRY-RUN] Would execute: git tag -a `"v$Version`" -m `"Release v$Version`"" -ForegroundColor DarkCyan
    }
} else {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($pkgJsonPath, $newPkgJsonRaw, $utf8NoBom)
    [System.IO.File]::WriteAllText($cargoTomlPath, $newCargoRaw, $utf8NoBom)
    [System.IO.File]::WriteAllText($tauriConfPath, $newTauriRaw, $utf8NoBom)
    [System.IO.File]::WriteAllText($runnerCargoTomlPath, $newRunnerCargoRaw, $utf8NoBom)
    if ($changelogUpdated -and ($null -ne $newChangelogRaw)) {
        [System.IO.File]::WriteAllText($changelogPath, $newChangelogRaw, $utf8NoBom)
    }
    Write-Host "`n[SUCCESS] Manifest files synchronized to $Version." -ForegroundColor Green

    $hasGit = Test-Path -LiteralPath (Join-Path $resolvedRepoRoot ".git")
    if ($Commit) {
        if ($hasGit) {
            Push-Location $resolvedRepoRoot
            try {
                & git add ui/package.json ui/src-tauri/Cargo.toml ui/src-tauri/tauri.conf.json runner/Cargo.toml
                if ($LASTEXITCODE -ne 0) {
                    throw "git add failed with exit code $LASTEXITCODE"
                }
                if ($hasChangelog) {
                    & git add CHANGELOG.md
                    if ($LASTEXITCODE -ne 0) {
                        throw "git add CHANGELOG.md failed with exit code $LASTEXITCODE"
                    }
                }
                & git commit -m "chore(release): v$Version"
                if ($LASTEXITCODE -ne 0) {
                    throw "git commit failed with exit code $LASTEXITCODE"
                }
                Write-Host "  [+] Committed version bump v$Version" -ForegroundColor Green
            } finally {
                Pop-Location
            }
        } else {
            Write-Warning "Cannot commit: Git repository (.git) not initialized."
        }
    }

    if ($Tag) {
        if ($hasGit) {
            Push-Location $resolvedRepoRoot
            try {
                & git tag -a "v$Version" -m "Release v$Version"
                if ($LASTEXITCODE -ne 0) {
                    throw "git tag failed with exit code $LASTEXITCODE"
                }
                Write-Host "  [+] Created git tag v$Version" -ForegroundColor Green
            } finally {
                Pop-Location
            }
        } else {
            Write-Warning "Cannot tag: Git repository (.git) not initialized."
        }
    }
}
