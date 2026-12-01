<#
.SYNOPSIS
    Static analysis check verifying host safety and dry-run guardrails across repository PowerShell scripts.
.DESCRIPTION
    Parses all operational repository .ps1 and .psm1 scripts using [System.Management.Automation.Language.Parser].
    Verifies that dangerous mutating cmdlets, .NET/Win32 APIs, and mutating CLIs:
      - Cmdlets: Set-ItemProperty, New-ItemProperty, Stop-Process, Start-Process, Remove-Item, Copy-Item, New-Item, Set-Content
      - .NET/Win32 APIs: [System.IO.File]::Write*, [System.IO.Directory]::CreateDirectory/Delete,
        [System.Diagnostics.Process]::Start, NativeWallpaper::SystemParametersInfo, Win32PowerThrottlingNative::*
      - Mutating CLIs: git (pull/clone/add/commit/tag), winget (install/uninstall), komorebic (start/stop/reload-configuration)
    are either located inside DryRunContext.psm1 or guarded by branch-aware DryRun/WhatIf checks,
    Resolve-TargetPath shadow redirection, or Invoke-SystemAction.
.PARAMETER TargetDir
    Optional root directory of the repository to evaluate. Defaults to parent of tests.
.OUTPUTS
    Exit code 0 on PASS, 1 on FAIL.
.EXAMPLE
    .\verify-host-safety.ps1
.EXAMPLE
    .\verify-host-safety.ps1 -TargetDir "C:\Projects\komoyasb"
.NOTES
    Part of the komoyasb desktop automation suite.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$TargetDir = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($TargetDir)) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    if (-not $scriptDir) { $scriptDir = $PSScriptRoot }
    if (-not $scriptDir) { $scriptDir = (Get-Location).Path }
    $repoRoot = (Resolve-Path (Join-Path $scriptDir "..")).Path
} else {
    $repoRoot = (Resolve-Path $TargetDir).Path
}

Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  PowerShell AST Host-Safety Static Analysis Gate              " -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "Repository Root: $repoRoot" -ForegroundColor Gray

# Collect all operational PowerShell files, explicitly excluding only tests, harnesses,
# read-only widgets, sandbox launchers, and release build scripts.
$targetFiles = @(Get-ChildItem -Path $repoRoot -Recurse -Include "*.ps1", "*.psm1" | Where-Object {
    $fullName = $_.FullName
    $fullName -notmatch '\\node_modules\\' -and
    $fullName -notmatch '\\\.git\\' -and
    $fullName -notmatch '\\tests\\' -and
    $fullName -notmatch '\\scripts\\Test-[^\\]+\.ps1$' -and
    $fullName -notmatch '\\scripts\\Invoke-AllTests\.ps1$' -and
    $fullName -notmatch '\\scripts\\Start-InstallSandbox\.ps1$' -and
    $fullName -notmatch '\\scripts\\sandbox\\' -and
    $fullName -notmatch '\\build-release\.ps1$' -and
    $fullName -notmatch '\\configs\\yasb\\widgets\\'
})

$violations = [System.Collections.Generic.List[psobject]]::new()

$dryRunIdentPattern = '(?i)(\$DryRun|\$isDry|\$effectiveDry|Test-IsDryRun|Invoke-OsAction|Invoke-SystemAction|\$WhatIfPreference|\$PSBoundParameters\s*\[\s*[\x27\x22]WhatIf[\x27\x22]\s*\])'
$negatedDryRunPattern = '(?i)(-not\s*\(?\s*(\$DryRun|\$isDry|\$effectiveDry|Test-IsDryRun|Invoke-OsAction|Invoke-SystemAction|\$WhatIfPreference|\$PSBoundParameters\s*\[\s*[\x27\x22]WhatIf[\x27\x22]\s*\])|!\s*\(?\s*(\$DryRun|\$isDry|\$effectiveDry|Test-IsDryRun|Invoke-OsAction|Invoke-SystemAction|\$WhatIfPreference))'

function Test-AstContainsNode {
    param(
        [System.Management.Automation.Language.Ast]$Container,
        [System.Management.Automation.Language.Ast]$Target
    )
    if ($null -eq $Container -or $null -eq $Target) { return $false }
    $cur = $Target
    while ($null -ne $cur) {
        if ([object]::ReferenceEquals($cur, $Container)) {
            return $true
        }
        $cur = $cur.Parent
    }
    return $false
}

function Test-IsNegatedDryRunCondition {
    param([string]$ConditionText)
    return ($ConditionText -match $negatedDryRunPattern)
}

function Test-IsPositiveDryRunCondition {
    param([string]$ConditionText)
    return ($ConditionText -match $dryRunIdentPattern) -and (-not ($ConditionText -match $negatedDryRunPattern))
}

function Test-IsGuardedByDryRun {
    <#
    .SYNOPSIS
        Evaluates whether an AST node is properly guarded by branch-aware dry-run / WhatIf checks
        or shadow path redirection (Resolve-TargetPath).
    .PARAMETER Node
        The target AST element representing the mutating invocation.
    .PARAMETER RootAst
        The root ScriptBlockAst of the file being inspected.
    .OUTPUTS
        [bool] True if the statement is guarded, false if unprotected.
    #>
    param(
        [System.Management.Automation.Language.Ast]$Node,
        [System.Management.Automation.Language.ScriptBlockAst]$RootAst
    )

    # 1. Check enclosing AST hierarchy (branch-aware IfStatementAst, FunctionDefinitionAst)
    $currentNode = $Node.Parent
    while ($null -ne $currentNode) {
        if ($currentNode -is [System.Management.Automation.Language.IfStatementAst]) {
            $hasPositiveDryClause = $false
            foreach ($singleClause in $currentNode.Clauses) {
                $conditionText = $singleClause.Item1.Extent.Text
                $clauseBody = $singleClause.Item2

                if (Test-IsNegatedDryRunCondition -ConditionText $conditionText) {
                    # Mutating op is inside `if (-not $DryRun) { ... }`
                    if (Test-AstContainsNode -Container $clauseBody -Target $Node) {
                        return $true
                    }
                } elseif (Test-IsPositiveDryRunCondition -ConditionText $conditionText) {
                    $hasPositiveDryClause = $true
                    # Inside `if ($DryRun) { ... }`: NOT a valid guard for live mutations
                    # unless the operation itself writes to a shadow path resolved by Resolve-TargetPath
                }
            }

            # Mutating op is inside the `else { ... }` branch of `if ($DryRun) { ... } else { ... }`
            if ($hasPositiveDryClause -and $null -ne $currentNode.ElseClause) {
                if (Test-AstContainsNode -Container $currentNode.ElseClause -Target $Node) {
                    return $true
                }
            }
        }

        if ($currentNode -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
            $enclosingFunctionName = $currentNode.Name
            # Functions inherently part of interception/mocking/package management/template rendering
            if ($enclosingFunctionName -match '(?i)(Invoke-SystemAction|Initialize-ShadowContext|Export-ShadowLedger|Install-WingetPackage)') {
                return $true
            }
        }

        $currentNode = $currentNode.Parent
    }

    # 2. Check preceding statements in enclosing blocks for:
    #    a) positive early-exit dry-run guards: if ($DryRun ...) { ... return / continue / break / exit }
    #    b) shadow path resolution via Resolve-TargetPath in the same block/function
    $currentBlock = $Node
    while ($null -ne $currentBlock) {
        $statements = $null
        if ($currentBlock -is [System.Management.Automation.Language.StatementBlockAst]) {
            $statements = $currentBlock.Statements
        } elseif ($currentBlock -is [System.Management.Automation.Language.NamedBlockAst]) {
            $statements = $currentBlock.Statements
        } elseif ($currentBlock -is [System.Management.Automation.Language.ScriptBlockAst] -and $currentBlock.EndBlock) {
            $statements = $currentBlock.EndBlock.Statements
        }

        if ($null -ne $statements) {
            $nodeLine = $Node.Extent.StartLineNumber
            foreach ($statementItem in $statements) {
                if ($statementItem.Extent.EndLineNumber -ge $nodeLine) {
                    break
                }

                # Check for preceding Resolve-TargetPath assignment in the same scope
                if ($statementItem.Extent.Text -match '(?i)\bResolve-TargetPath\b') {
                    return $true
                }

                if ($statementItem -is [System.Management.Automation.Language.IfStatementAst]) {
                    foreach ($singleClause in $statementItem.Clauses) {
                        $conditionText = $singleClause.Item1.Extent.Text
                        if (Test-IsPositiveDryRunCondition -ConditionText $conditionText) {
                            $bodyText = $singleClause.Item2.Extent.Text
                            if ($bodyText -match '(?i)\b(return|continue|break|exit)\b') {
                                return $true
                            }
                        }
                    }
                }
            }
        }
        $currentBlock = $currentBlock.Parent
    }

    # 3. Check if the node's own expression directly calls Resolve-TargetPath
    if ($Node.Extent.Text -match '(?i)\bResolve-TargetPath\b') {
        return $true
    }

    return $false
}

$dangerousCmdlets = @(
    'Set-ItemProperty',
    'New-ItemProperty',
    'Stop-Process',
    'Start-Process',
    'Remove-Item',
    'Copy-Item',
    'New-Item',
    'Set-Content'
)

$mutatingCliSubcommands = @{
    'git'       = @('pull', 'clone', 'add', 'commit', 'tag')
    'winget'    = @('install', 'uninstall')
    'komorebic' = @('start', 'stop', 'reload-configuration')
}

foreach ($file in $targetFiles) {
    $relPath = $file.FullName.Substring($repoRoot.Length).TrimStart('\', '/')
    $isDryRunContext = ($relPath -replace '\\', '/') -match 'scripts/lib/DryRunContext\.psm1$'

    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)

    if ($errors -and $errors.Count -gt 0) {
        Write-Warning "Parser syntax errors in $relPath : $($errors[0].Message)"
    }

    # 1. Search for CommandAst: dangerous cmdlets and mutating CLIs
    $commandAsts = $ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.CommandAst]
    }, $true)

    foreach ($cmdAst in $commandAsts) {
        $cmdName = $cmdAst.GetCommandName()
        if (-not $cmdName) { continue }
        $cmdNameLower = $cmdName.ToLowerInvariant()

        if ($dangerousCmdlets -contains $cmdName) {
            if ($isDryRunContext) { continue }

            $isGuarded = Test-IsGuardedByDryRun -Node $cmdAst -RootAst $ast
            if (-not $isGuarded) {
                $violations.Add([PSCustomObject]@{
                    File       = $relPath
                    Line       = $cmdAst.Extent.StartLineNumber
                    Column     = $cmdAst.Extent.StartColumnNumber
                    Expression = $cmdAst.Extent.Text
                    Reason     = "Unguarded call to dangerous cmdlet '$cmdName'"
                })
            }
            continue
        }

        if ($mutatingCliSubcommands.ContainsKey($cmdNameLower)) {
            if ($isDryRunContext) { continue }

            $subcommands = $mutatingCliSubcommands[$cmdNameLower]
            $cmdText = $cmdAst.Extent.Text
            $matchedSub = $null
            foreach ($sub in $subcommands) {
                if ($cmdText -match "(?i)\b$([regex]::Escape($sub))\b") {
                    $matchedSub = $sub
                    break
                }
            }
            if ($matchedSub) {
                $isGuarded = Test-IsGuardedByDryRun -Node $cmdAst -RootAst $ast
                if (-not $isGuarded) {
                    $violations.Add([PSCustomObject]@{
                        File       = $relPath
                        Line       = $cmdAst.Extent.StartLineNumber
                        Column     = $cmdAst.Extent.StartColumnNumber
                        Expression = $cmdText
                        Reason     = "Unguarded call to mutating CLI '$cmdName $matchedSub'"
                    })
                }
            }
        }
    }

    # 2. Search for MemberExpressionAst / InvokeMemberExpressionAst for dangerous .NET/Win32 APIs
    $memberAsts = $ast.FindAll({
        param($node)
        ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) -or
        ($node -is [System.Management.Automation.Language.MemberExpressionAst])
    }, $true)

    foreach ($memAst in $memberAsts) {
        $text = $memAst.Extent.Text
        $isViolation = $false
        $reason = ""

        if ($text -match '(?i)\[System\.IO\.File\]\s*::\s*Write') {
            if (-not $isDryRunContext) {
                if (-not (Test-IsGuardedByDryRun -Node $memAst -RootAst $ast)) {
                    $isViolation = $true
                    $reason = "Direct call to [System.IO.File]::Write* outside DryRunContext"
                }
            }
        }
        elseif ($text -match '(?i)\[System\.IO\.Directory\]\s*::\s*(CreateDirectory|Delete)') {
            if (-not $isDryRunContext) {
                if (-not (Test-IsGuardedByDryRun -Node $memAst -RootAst $ast)) {
                    $isViolation = $true
                    $reason = "Direct call to [System.IO.Directory]::CreateDirectory/Delete outside DryRunContext"
                }
            }
        }
        elseif ($text -match '(?i)\[System\.Diagnostics\.Process\]\s*::\s*Start') {
            if (-not $isDryRunContext) {
                if (-not (Test-IsGuardedByDryRun -Node $memAst -RootAst $ast)) {
                    $isViolation = $true
                    $reason = "Direct call to [System.Diagnostics.Process]::Start outside DryRunContext"
                }
            }
        }
        elseif ($text -match '(?i)\[NativeWallpaper\]\s*::\s*SystemParametersInfo|NativeWallpaper::SystemParametersInfo') {
            if (-not $isDryRunContext) {
                if (-not (Test-IsGuardedByDryRun -Node $memAst -RootAst $ast)) {
                    $isViolation = $true
                    $reason = "Direct invocation of NativeWallpaper::SystemParametersInfo"
                }
            }
        }
        elseif ($text -match '(?i)\[Win32PowerThrottlingNative\]\s*::|Win32PowerThrottlingNative::') {
            if (-not $isDryRunContext) {
                if (-not (Test-IsGuardedByDryRun -Node $memAst -RootAst $ast)) {
                    $isViolation = $true
                    $reason = "Direct invocation of Win32PowerThrottlingNative::*"
                }
            }
        }

        if ($isViolation) {
            $violations.Add([PSCustomObject]@{
                File       = $relPath
                Line       = $memAst.Extent.StartLineNumber
                Column     = $memAst.Extent.StartColumnNumber
                Expression = $text
                Reason     = $reason
            })
        }
    }
}

Write-Host "Checked $($targetFiles.Count) PowerShell files across repository." -ForegroundColor Cyan

if ($violations.Count -eq 0) {
    Write-Host "[PASS] Zero host-safety violations detected. All mutating operations are guarded or encapsulated." -ForegroundColor Green
    exit 0
} else {
    Write-Host "[FAIL] Found $($violations.Count) host-safety violation(s):" -ForegroundColor Red
    foreach ($v in $violations) {
        Write-Host "  - $($v.File):$($v.Line):$($v.Column) -> $($v.Reason)" -ForegroundColor Yellow
        Write-Host "    Code: $($v.Expression)" -ForegroundColor DarkGray
    }
    exit 1
}
