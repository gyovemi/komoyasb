<#
.SYNOPSIS
    Unified test runner and code coverage aggregator for the komoyasb repository.
.DESCRIPTION
    Orchestrates execution and coverage aggregation across all four repository domains:
    1. PowerShell: Pester v5 test suite with JaCoCo line coverage enforcement.
    2. Rust: Tauri v2 backend cargo test and cargo-llvm-cov (when available).
    3. Frontend: React/TypeScript Vitest suite with V8 coverage enforcement.
    4. End-to-End: Full dry-run matrix, security & rootless checks, and AST safety gate.

    Enforces a mandatory coverage threshold (default: 90% line coverage).
    Outputs a unified markdown/ANSI report table and exits with code 1 if any domain
    falls below the threshold or fails any test.
.PARAMETER SkipPowerShell
    Skips the PowerShell Pester test suite and coverage collection.
.PARAMETER SkipRust
    Skips the Rust cargo test and coverage collection.
.PARAMETER SkipFrontend
    Skips the Frontend Vitest suite and coverage collection.
.PARAMETER SkipE2E
    Skips the End-to-End and Security test suites.
.PARAMETER CoverageThreshold
    Minimum percentage of line coverage required to pass the QA gate (default: 90).
.PARAMETER ReportPath
    Optional file path to write the markdown summary report.
.OUTPUTS
    Console formatted table and exit code (0 = all pass, 1 = failure or below threshold).
.EXAMPLE
    .\scripts\Invoke-AllTests.ps1
.EXAMPLE
    .\scripts\Invoke-AllTests.ps1 -CoverageThreshold 90 -SkipRust
.EXAMPLE
    .\scripts\Invoke-AllTests.ps1 -SkipFrontend -SkipRust
.NOTES
    Part of the komoyasb desktop automation suite.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [switch]$SkipPowerShell,

    [Parameter(Mandatory = $false)]
    [switch]$SkipRust,

    [Parameter(Mandatory = $false)]
    [switch]$SkipFrontend,

    [Parameter(Mandatory = $false)]
    [switch]$SkipE2E,

    [Parameter(Mandatory = $false)]
    [int]$CoverageThreshold = 90,

    [Parameter(Mandatory = $false)]
    [string]$ReportPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $scriptDir) { $scriptDir = $PSScriptRoot }
if (-not $scriptDir) { $scriptDir = (Get-Location).Path }
$repoRoot = (Resolve-Path (Join-Path $scriptDir "..")).Path

$coverageDir = Join-Path $repoRoot "coverage"
if (-not (Test-Path -LiteralPath $coverageDir)) {
    New-Item -ItemType Directory -Path $coverageDir -Force | Out-Null
}

Write-Host "========================================================================================" -ForegroundColor Cyan
Write-Host "                komoyasb Unified Test Runner & Coverage Aggregator Gate                 " -ForegroundColor Cyan
Write-Host "========================================================================================" -ForegroundColor Cyan
Write-Host "Repository Root   : $repoRoot" -ForegroundColor Gray
Write-Host "Coverage Threshold: $CoverageThreshold%" -ForegroundColor Gray
Write-Host "Coverage Dir      : $coverageDir" -ForegroundColor Gray
Write-Host "----------------------------------------------------------------------------------------" -ForegroundColor Gray

# Aggregated results state
$domainResults = [ordered]@{
    PowerShell = @{ Run = -not $SkipPowerShell; Status = "PENDING"; Passed = 0; Failed = 0; Total = 0; Coverage = $null; MetThreshold = $false; Details = "" }
    Rust       = @{ Run = -not $SkipRust;       Status = "PENDING"; Passed = 0; Failed = 0; Total = 0; Coverage = $null; MetThreshold = $false; Details = "" }
    Frontend   = @{ Run = -not $SkipFrontend;   Status = "PENDING"; Passed = 0; Failed = 0; Total = 0; Coverage = $null; MetThreshold = $false; Details = "" }
    E2E        = @{ Run = -not $SkipE2E;        Status = "PENDING"; Passed = 0; Failed = 0; Total = 0; Coverage = $null; MetThreshold = $true;  Details = "" }
}

# =============================================================================
# DOMAIN 1: POWERSHELL / PESTER SUITE
# =============================================================================
if (-not $SkipPowerShell) {
    Write-Host "`n>>> [1/4] Running PowerShell Pester Test Suite with JaCoCo Code Coverage..." -ForegroundColor Yellow
    $psCoverageXml = Join-Path $coverageDir "powershell-coverage.xml"
    $psTestDir = if (Test-Path -LiteralPath (Join-Path $repoRoot "tests\powershell")) {
        Join-Path $repoRoot "tests\powershell"
    } else {
        Join-Path $repoRoot "tests\unit"
    }

    $pester5Mod = Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version -ge [version]'5.0.0' } | Select-Object -First 1

    if ($pester5Mod) {
        if (Test-Path -LiteralPath $psCoverageXml) {
            Remove-Item -LiteralPath $psCoverageXml -Force -ErrorAction SilentlyContinue
        }
        $psRunnerScript = @"
Import-Module '$($pester5Mod.Path -replace '\\', '/')' -Force
`$config = [PesterConfiguration]::Default
`$config.Run.Path = '$($psTestDir -replace '\\', '/')'
`$config.Run.PassThru = `$true
`$config.CodeCoverage.Enabled = `$true
`$config.CodeCoverage.Path = @(
    'scripts/lib/DryRunContext.psm1',
    'scripts/lib/Environment.psm1',
    'scripts/lib/TemplateEngine.psm1',
    'scripts/sync-theme.ps1',
    'scripts/Set-PerformanceProfile.ps1',
    'scripts/Set-OsPerformance.ps1',
    'scripts/apply-windhawk-mods.ps1',
    'scripts/watchdog.ps1',
    'scripts/sync-wallpaper.ps1',
    'install.ps1',
    'uninstall.ps1'
)
`$config.CodeCoverage.OutputFormat = 'JaCoCo'
`$config.CodeCoverage.OutputPath = '$($psCoverageXml -replace '\\', '/')'
`$config.Output.Verbosity = 'Normal'
`$res = Invoke-Pester -Configuration `$config
Write-Host "P_RES:PASSED=`$(`$res.PassedCount):FAILED=`$(`$res.FailedCount):TOTAL=`$(`$res.TotalCount)"
if (`$res.FailedCount -gt 0) { exit 1 } else { exit 0 }
"@
        $psOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command $psRunnerScript
        $psExitCode = $LASTEXITCODE

        $psPassed = 0; $psFailed = 0; $psTotal = 0
        foreach ($line in ($psOutput -split "`r?`n")) {
            if ($line -match 'P_RES:PASSED=(\d+):FAILED=(\d+):TOTAL=(\d+)') {
                $psPassed = [int]$matches[1]
                $psFailed = [int]$matches[2]
                $psTotal  = [int]$matches[3]
            }
        }
        $domainResults.PowerShell.Passed = $psPassed
        $domainResults.PowerShell.Failed = $psFailed
        $domainResults.PowerShell.Total  = $psTotal

        # Parse JaCoCo XML for line coverage if generated by this run
        $psCoveragePct = $null
        if (Test-Path -LiteralPath $psCoverageXml) {
            try {
                [xml]$jacoco = Get-Content -LiteralPath $psCoverageXml -Raw
                $lineNode = $jacoco.SelectSingleNode('/report/counter[@type=''LINE'']')
                if ($lineNode) {
                    $covered = [double]$lineNode.GetAttribute('covered')
                    $missed  = [double]$lineNode.GetAttribute('missed')
                    $total   = $covered + $missed
                    if ($total -gt 0) {
                        $psCoveragePct = [math]::Round(($covered / $total) * 100, 2)
                    }
                }
            } catch {
                Write-Warning "Failed to parse PowerShell JaCoCo coverage XML: $_"
            }
        }

        $domainResults.PowerShell.Coverage = $psCoveragePct

        if ($psExitCode -eq 0 -and $domainResults.PowerShell.Failed -eq 0 -and $domainResults.PowerShell.Total -gt 0) {
            if ($null -ne $psCoveragePct) {
                $met = $psCoveragePct -ge $CoverageThreshold
                $domainResults.PowerShell.MetThreshold = $met
                $domainResults.PowerShell.Status = if ($met) { "PASS" } else { "FAIL (Coverage)" }
                $domainResults.PowerShell.Details = "Line coverage: $psCoveragePct% (Threshold: $CoverageThreshold%)"
            } else {
                $domainResults.PowerShell.MetThreshold = $false
                $domainResults.PowerShell.Status = "FAIL (No Coverage)"
                $domainResults.PowerShell.Details = "All $($domainResults.PowerShell.Total) tests passed, but JaCoCo coverage XML was not generated"
            }
        } else {
            $domainResults.PowerShell.Status = "FAIL"
            $domainResults.PowerShell.MetThreshold = $false
            $domainResults.PowerShell.Details = if ($domainResults.PowerShell.Total -eq 0) { "No PowerShell tests executed (exit code: $psExitCode)" } else { "$($domainResults.PowerShell.Failed) tests failed" }
        }
    } else {
        $foundPesterVer = (Get-Module -ListAvailable Pester | Select-Object -First 1).Version
        $verNote = if ($foundPesterVer) { "found v$foundPesterVer" } else { "not installed" }
        Write-Host "ERROR: Pester v5+ is required ($verNote). PowerShell suite cannot be executed." -ForegroundColor Red
        $domainResults.PowerShell.Passed = 0
        $domainResults.PowerShell.Total  = 0
        $domainResults.PowerShell.Failed = 0
        $domainResults.PowerShell.Coverage = $null
        $domainResults.PowerShell.MetThreshold = $false
        $domainResults.PowerShell.Status = "ERROR (Missing Pester v5+)"
        $domainResults.PowerShell.Details = "Pester v5+ not found ($verNote)"
    }

    Write-Host "PowerShell Result: $($domainResults.PowerShell.Status) (Passed: $($domainResults.PowerShell.Passed), Failed: $($domainResults.PowerShell.Failed), Coverage: $(if ($null -ne $domainResults.PowerShell.Coverage) { "$($domainResults.PowerShell.Coverage)%" } else { 'N/A' }))" -ForegroundColor $(if ($domainResults.PowerShell.Status -eq "PASS") { "Green" } else { "Red" })
} else {
    $domainResults.PowerShell.Status = "SKIPPED"
    $domainResults.PowerShell.Details = "Skipped by parameter"
}

# =============================================================================
# DOMAIN 2: RUST / TAURI V2 SUITE
# =============================================================================
if (-not $SkipRust) {
    Write-Host "`n>>> [2/4] Running Rust / Tauri v2 Test Suite & Coverage..." -ForegroundColor Yellow
    $cargoCmd = Get-Command "cargo" -ErrorAction SilentlyContinue
    $rustDir = $repoRoot
    $rustLcov = Join-Path $coverageDir "rust-coverage.lcov"

    if ($cargoCmd) {
        Push-Location $rustDir
        try {
            if (Test-Path -LiteralPath $rustLcov) {
                Remove-Item -LiteralPath $rustLcov -Force -ErrorAction SilentlyContinue
            }
            Write-Host "Executing: cargo test --workspace --all-features..."
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            $cargoOut = & cargo test --workspace --all-features 2>&1
            $cargoExitCode = $LASTEXITCODE
            $ErrorActionPreference = $prevEap

            $rustPassed = 0; $rustFailed = 0
            foreach ($line in ($cargoOut -split "`r?`n")) {
                if ($line -match 'test result: .*\. (\d+) passed; (\d+) failed;') {
                    $rustPassed += [int]$matches[1]
                    $rustFailed += [int]$matches[2]
                }
            }
            $domainResults.Rust.Passed = $rustPassed
            $domainResults.Rust.Failed = $rustFailed
            $domainResults.Rust.Total  = $rustPassed + $rustFailed

            $llvmCovCmd = Get-Command "cargo-llvm-cov" -ErrorAction SilentlyContinue
            if ($llvmCovCmd) {
                Write-Host "Executing cargo llvm-cov..."
                $covOut = & cargo llvm-cov --all-features --workspace --lcov --output-path $rustLcov 2>&1
            }

            $rustCoveragePct = $null
            if (Test-Path -LiteralPath $rustLcov) {
                $linesFound = 0; $linesHit = 0
                foreach ($line in (Get-Content -LiteralPath $rustLcov)) {
                    if ($line -match '^LF:(\d+)') { $linesFound += [int]$matches[1] }
                    elseif ($line -match '^LH:(\d+)') { $linesHit += [int]$matches[1] }
                }
                if ($linesFound -gt 0) {
                    $rustCoveragePct = [math]::Round(($linesHit / $linesFound) * 100, 2)
                }
            }
            $domainResults.Rust.Coverage = $rustCoveragePct

            if ($cargoExitCode -eq 0 -and $rustFailed -eq 0) {
                if ($null -ne $rustCoveragePct) {
                    $met = $rustCoveragePct -ge $CoverageThreshold
                    $domainResults.Rust.MetThreshold = $met
                    $domainResults.Rust.Status = if ($met) { "PASS" } else { "FAIL (Coverage)" }
                } else {
                    $domainResults.Rust.MetThreshold = $true
                    $domainResults.Rust.Status = "PASS"
                }
                $domainResults.Rust.Details = "Cargo workspace tests passed ($rustPassed total)"
            } else {
                $domainResults.Rust.Status = "FAIL"
                $domainResults.Rust.MetThreshold = $false
                $domainResults.Rust.Details = "$rustFailed tests failed (exit code: $cargoExitCode)"
            }
        } finally {
            Pop-Location
        }
    } else {
        $domainResults.Rust.Passed = 0
        $domainResults.Rust.Failed = 0
        $domainResults.Rust.Total = 0
        $domainResults.Rust.Coverage = $null
        $domainResults.Rust.Status = "SKIPPED (No Cargo)"
        $domainResults.Rust.MetThreshold = $false
        $domainResults.Rust.Details = "Cargo toolchain not found in PATH"
        Write-Host "ERROR: Cargo toolchain not found in PATH. Rust workspace suite cannot be executed." -ForegroundColor Red
    }
    Write-Host "Rust Result: $($domainResults.Rust.Status) (Passed: $($domainResults.Rust.Passed), Failed: $($domainResults.Rust.Failed), Details: $($domainResults.Rust.Details))" -ForegroundColor $(if ($domainResults.Rust.Status -eq "PASS") { "Green" } else { "Red" })
} else {
    $domainResults.Rust.Status = "SKIPPED"
    $domainResults.Rust.Details = "Skipped by parameter"
}

# =============================================================================
# DOMAIN 3: FRONTEND / VITEST SUITE
# =============================================================================
if (-not $SkipFrontend) {
    Write-Host "`n>>> [3/4] Running Frontend Vitest Suite with V8 Code Coverage..." -ForegroundColor Yellow
    $feSummaryJson = Join-Path $coverageDir "frontend\coverage-summary.json"
    $uiDir = Join-Path $repoRoot "ui"
    $vitestCli = Join-Path $uiDir "node_modules\vitest\vitest.mjs"

    $feRan = $false
    $feExitCode = -1
    $nodeCmd = Get-Command "node" -ErrorAction SilentlyContinue
    if ($nodeCmd -and (Test-Path -LiteralPath $vitestCli)) {
        if (Test-Path -LiteralPath $feSummaryJson) {
            Remove-Item -LiteralPath $feSummaryJson -Force -ErrorAction SilentlyContinue
        }
        Push-Location $uiDir
        try {
            Write-Host "Executing: node node_modules/vitest/vitest.mjs run --coverage..."
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            $feOut = & node "node_modules/vitest/vitest.mjs" run --coverage 2>&1
            $feExitCode = $LASTEXITCODE
            $ErrorActionPreference = $prevEap
            $feRan = $true
            $feOutText = ($feOut | Out-String)
            # Strip ANSI escape sequences for reliable regex matching
            $feOutClean = $feOutText -replace '\x1b\[[0-9;]*[a-zA-Z]', ''
            $fePassed = 0
            $feFailed = 0
            if ($feOutClean -match '(?m)^\s*Tests\s+.*$') {
                $testsLine = $matches[0]
                if ($testsLine -match '(\d+)\s+passed') { $fePassed = [int]$matches[1] }
                if ($testsLine -match '(\d+)\s+failed') { $feFailed = [int]$matches[1] }
            }
            $domainResults.Frontend.Passed = $fePassed
            $domainResults.Frontend.Failed = $feFailed
            $domainResults.Frontend.Total  = $fePassed + $feFailed
        } finally {
            Pop-Location
        }
    } else {
        $missingReason = if (-not $nodeCmd) { "Node.js not found in PATH" } else { "Vitest CLI not found at $vitestCli" }
        Write-Host "ERROR: $missingReason. Frontend suite cannot be executed." -ForegroundColor Red
        $domainResults.Frontend.Status = "ERROR (Missing Vitest)"
        $domainResults.Frontend.MetThreshold = $false
        $domainResults.Frontend.Details = $missingReason
    }

    if ($feRan) {
        if ($feExitCode -eq 0 -and $domainResults.Frontend.Failed -eq 0) {
            if (Test-Path -LiteralPath $feSummaryJson) {
                try {
                    $covJson = Get-Content -LiteralPath $feSummaryJson -Raw | ConvertFrom-Json
                    $feLinePct = [double]$covJson.total.lines.pct
                    $domainResults.Frontend.Coverage = $feLinePct
                    $met = $feLinePct -ge $CoverageThreshold
                    $domainResults.Frontend.MetThreshold = $met
                    $domainResults.Frontend.Status = if ($met) { "PASS" } else { "FAIL (Coverage)" }
                    $domainResults.Frontend.Details = "Line coverage: $feLinePct% (Threshold: $CoverageThreshold%)"
                } catch {
                    Write-Warning "Could not parse Frontend coverage summary: $_"
                    $domainResults.Frontend.MetThreshold = $false
                    $domainResults.Frontend.Status = "FAIL (Coverage Parse Error)"
                    $domainResults.Frontend.Details = "Failed to parse coverage-summary.json: $_"
                }
            } else {
                $domainResults.Frontend.MetThreshold = $false
                $domainResults.Frontend.Status = "FAIL (No Coverage)"
                $domainResults.Frontend.Details = "Vitest passed ($($domainResults.Frontend.Passed) tests) but coverage-summary.json was not generated"
            }
        } else {
            $domainResults.Frontend.MetThreshold = $false
            $domainResults.Frontend.Status = "FAIL"
            $domainResults.Frontend.Details = "Vitest failed (exit code: $feExitCode, failed: $($domainResults.Frontend.Failed))"
        }
    }

    Write-Host "Frontend Result: $($domainResults.Frontend.Status) (Passed: $($domainResults.Frontend.Passed), Failed: $($domainResults.Frontend.Failed), Coverage: $(if ($null -ne $domainResults.Frontend.Coverage) { "$($domainResults.Frontend.Coverage)%" } else { 'N/A' }))" -ForegroundColor $(if ($domainResults.Frontend.Status -eq "PASS") { "Green" } else { "Red" })
} else {
    $domainResults.Frontend.Status = "SKIPPED"
    $domainResults.Frontend.Details = "Skipped by parameter"
}

# =============================================================================
# DOMAIN 4: END-TO-END & SECURITY SUITE
# =============================================================================
if (-not $SkipE2E) {
    Write-Host "`n>>> [4/4] Running End-to-End, Security & Safety Gate Suites..." -ForegroundColor Yellow

    $e2ePassedCount = 0
    $e2eFailedCount = 0

    # 4A: Security and Rootless Gate
    Write-Host "  -> Running Test-SecurityAndRootless.ps1..." -ForegroundColor Cyan
    $secScript = Join-Path $repoRoot "scripts\Test-SecurityAndRootless.ps1"
    $secOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $secScript
    $secExit = $LASTEXITCODE
    $secOutText = ($secOut | Out-String)
    $secRunCount = 0; $secPassedCount = 0; $secFailedCount = 0
    if ($secOutText -match 'Tests Run\s*:\s*(\d+)') { $secRunCount = [int]$matches[1] }
    if ($secOutText -match 'Tests Passed\s*:\s*(\d+)') { $secPassedCount = [int]$matches[1] }
    if ($secOutText -match 'Tests Failed\s*:\s*(\d+)') { $secFailedCount = [int]$matches[1] }
    if ($secExit -eq 0 -and $secFailedCount -eq 0) {
        $secEffectivePassed = if ($secPassedCount -gt 0) { $secPassedCount } else { 1 }
        $secEffectiveTotal  = if ($secRunCount -gt 0) { $secRunCount } else { $secEffectivePassed }
        $e2ePassedCount += $secEffectivePassed
        Write-Host "     Security & Rootless Gate: PASS ($secEffectivePassed/$secEffectiveTotal rules)" -ForegroundColor Green
    } else {
        $e2ePassedCount += $secPassedCount
        $e2eFailedCount += if ($secFailedCount -gt 0) { $secFailedCount } else { 1 }
        $secSummary = if ($secRunCount -gt 0) { "$secPassedCount/$secRunCount rules, " } else { "" }
        Write-Host "     Security & Rootless Gate: FAIL (${secSummary}Exit Code: $secExit)" -ForegroundColor Red
    }

    # 4B: AST Static Host-Safety Gate
    Write-Host "  -> Running verify-host-safety.ps1..." -ForegroundColor Cyan
    $safetyScript = Join-Path $repoRoot "tests\verify-host-safety.ps1"
    $safetyOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $safetyScript
    $safetyExit = $LASTEXITCODE
    if ($safetyExit -eq 0) {
        $e2ePassedCount++
        Write-Host "     AST Host-Safety Gate: PASS" -ForegroundColor Green
    } else {
        $e2eFailedCount++
        Write-Host "     AST Host-Safety Gate: FAIL (Exit Code: $safetyExit)" -ForegroundColor Red
    }

    # 4C: Full Dry-Run Matrix Harness
    Write-Host "  -> Running Test-FullDryRun.ps1 (Matrix across all profiles, themes & flags)..." -ForegroundColor Cyan
    $dryRunHarness = Join-Path $repoRoot "scripts\Test-FullDryRun.ps1"
    $dryRunOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $dryRunHarness
    $dryRunExit = $LASTEXITCODE
    $dryRunOutText = ($dryRunOut | Out-String)
    $dryRunStageMatches = [regex]::Matches($dryRunOutText, '>>>\s+(?:Step|Stage)\s+\d+:')
    $dryRunStagesCount = $dryRunStageMatches.Count
    if ($dryRunExit -eq 0) {
        $effectiveStages = if ($dryRunStagesCount -gt 0) { $dryRunStagesCount } else { 1 }
        $e2ePassedCount += $effectiveStages
        Write-Host "     Full Dry-Run Matrix: PASS ($effectiveStages/$effectiveStages stages)" -ForegroundColor Green
    } else {
        $e2eFailedCount++
        Write-Host "     Full Dry-Run Matrix: FAIL ($dryRunStagesCount stages reached, Exit Code: $dryRunExit)" -ForegroundColor Red
    }

    $domainResults.E2E.Passed = $e2ePassedCount
    $domainResults.E2E.Failed = $e2eFailedCount
    $domainResults.E2E.Total  = $e2ePassedCount + $e2eFailedCount
    $domainResults.E2E.Status = if ($e2eFailedCount -eq 0) { "PASS" } else { "FAIL" }
    $domainResults.E2E.MetThreshold = ($e2eFailedCount -eq 0)
    $domainResults.E2E.Details = "$e2ePassedCount checks passed, $e2eFailedCount failed"

    Write-Host "E2E Result: $($domainResults.E2E.Status) ($e2ePassedCount checks passed)" -ForegroundColor $(if ($domainResults.E2E.Status -eq "PASS") { "Green" } else { "Red" })
} else {
    $domainResults.E2E.Status = "SKIPPED"
    $domainResults.E2E.Details = "Skipped by parameter"
}

# =============================================================================
# SUMMARY REPORT & QA GATE EVALUATION
# =============================================================================
$overallPassed = $true
foreach ($d in $domainResults.Keys) {
    $res = $domainResults[$d]
    if (-not $res.Run) { continue }
    if ($res.Status -like "FAIL*" -or $res.Status -like "ERROR*" -or $res.Status -like "SKIPPED*" -or -not $res.MetThreshold -or $res.Failed -gt 0) {
        $overallPassed = $false
    }
}

Write-Host "`n========================================================================================" -ForegroundColor Cyan
Write-Host "                        komoyasb Unified Test & Coverage Gate Report                    " -ForegroundColor Cyan
Write-Host "========================================================================================" -ForegroundColor Cyan
$header = "{0,-14} {1,-16} {2,-14} {3,-14} {4,-12} {5,-10} {6,-6}" -f "Domain", "Status", "Tests Passed", "Tests Failed", "Coverage %", "Threshold", "Met?"
Write-Host $header -ForegroundColor Yellow
Write-Host ("-" * 88) -ForegroundColor Gray

foreach ($domain in $domainResults.Keys) {
    $r = $domainResults[$domain]
    $covStr = if ($null -ne $r.Coverage) { "$($r.Coverage)%" } else { "N/A" }
    $threshStr = if ($domain -eq "E2E") { "N/A" } else { "$CoverageThreshold%" }
    $metStr = if (-not $r.Run) { "SKIP" } elseif ($r.MetThreshold) { "YES" } else { "NO" }
    $line = "{0,-14} {1,-16} {2,-14} {3,-14} {4,-12} {5,-10} {6,-6}" -f $domain, $r.Status, $r.Passed, $r.Failed, $covStr, $threshStr, $metStr
    $color = if (-not $r.Run) { "Gray" } elseif ($r.Status -like "PASS*") { "Green" } else { "Red" }
    Write-Host $line -ForegroundColor $color
}

Write-Host ("-" * 88) -ForegroundColor Gray
if ($overallPassed) {
    Write-Host "OVERALL QA GATE: PASSED (All active suites passed)" -ForegroundColor Green
    $finalExitCode = 0
} else {
    Write-Host "OVERALL QA GATE: FAILED (One or more suites failed or fell below threshold)" -ForegroundColor Red
    $finalExitCode = 1
}
Write-Host "========================================================================================" -ForegroundColor Cyan

# Write Markdown report if requested or default to coverage/test-summary.md
$mdReportPath = if ($ReportPath) { $ReportPath } else { Join-Path $coverageDir "test-summary.md" }
$mdBuilder = [System.Text.StringBuilder]::new()
[void]$mdBuilder.AppendLine("# komoyasb Unified Test & Coverage Report")
[void]$mdBuilder.AppendLine("")
[void]$mdBuilder.AppendLine("**Generated:** $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss UTC')")
[void]$mdBuilder.AppendLine("**Coverage Threshold:** $CoverageThreshold%")
[void]$mdBuilder.AppendLine("**QA Gate Status:** $(if ($overallPassed) { '✅ **PASSED**' } else { '❌ **FAILED**' })")
[void]$mdBuilder.AppendLine("")
[void]$mdBuilder.AppendLine("| Domain | Status | Tests Passed | Tests Failed | Coverage % | Threshold | Gate | Details |")
[void]$mdBuilder.AppendLine("|---|---|---|---|---|---|---|---|")

foreach ($domain in $domainResults.Keys) {
    $r = $domainResults[$domain]
    $covStr = if ($null -ne $r.Coverage) { "$($r.Coverage)%" } else { "N/A" }
    $threshStr = if ($domain -eq "E2E") { "N/A" } else { "$CoverageThreshold%" }
    $gateStr = if (-not $r.Run) { "SKIPPED" } elseif ($r.MetThreshold) { "PASS" } else { "FAIL" }
    [void]$mdBuilder.AppendLine("| $domain | $($r.Status) | $($r.Passed) | $($r.Failed) | $covStr | $threshStr | $gateStr | $($r.Details) |")
}

Set-Content -LiteralPath $mdReportPath -Value $mdBuilder.ToString() -Encoding UTF8
Write-Host "Markdown report written to: $mdReportPath" -ForegroundColor Gray

exit $finalExitCode
