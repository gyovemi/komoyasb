Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe "Bump-Version.ps1 Unit Tests (HIGH-07 / FIX-PS-07)" {
    BeforeAll {
        $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
        $bumpScript = Join-Path $repoRoot "scripts\Bump-Version.ps1"
    }

    Context "Git Exit Code Enforcement & Isolation" {
        It "Script source validates `$LASTEXITCODE -ne 0 and throws on git failures" {
            $content = Get-Content -LiteralPath $bumpScript -Raw
            $content | Should -Match '(?s)git add.*?\$LASTEXITCODE -ne 0.*?throw'
            $content | Should -Match '(?s)git commit.*?\$LASTEXITCODE -ne 0.*?throw'
            $content | Should -Match '(?s)git tag.*?\$LASTEXITCODE -ne 0.*?throw'
        }

        It "Throws when git commit returns non-zero exit code without touching live repo" {
            $testDir = Join-Path ([System.IO.Path]::GetTempPath()) ("komoyasb-bump-test-" + [System.Guid]::NewGuid().ToString("N"))
            New-Item -ItemType Directory -Path (Join-Path $testDir ".git") -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $testDir "ui\src-tauri") -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $testDir "runner") -Force | Out-Null

            # Create minimal manifest files in isolated temp directory
            Set-Content -Path (Join-Path $testDir "ui\package.json") -Value "{`n  `"name`": `"ui`",`n  `"version`": `"1.0.0`"`n}" -Encoding UTF8
            Set-Content -Path (Join-Path $testDir "ui\src-tauri\Cargo.toml") -Value "[package]`nname = `"komoyasb-control-center`"`nversion = `"1.0.0`"" -Encoding UTF8
            Set-Content -Path (Join-Path $testDir "ui\src-tauri\tauri.conf.json") -Value "{`n  `"version`": `"1.0.0`"`n}" -Encoding UTF8
            Set-Content -Path (Join-Path $testDir "runner\Cargo.toml") -Value "[package]`nname = `"komoyasb-run`"`nversion = `"1.0.0`"" -Encoding UTF8

            Push-Location $testDir
            try {
                # Mock git function to simulate commit failure
                function global:git {
                    param([Parameter(ValueFromRemainingArguments)]$args)
                    if ($args -contains "commit") {
                        $global:LASTEXITCODE = 1
                        return "fatal: commit failed"
                    }
                    $global:LASTEXITCODE = 0
                }

                { & $bumpScript -Version "1.0.1" -Commit -RepoRoot $testDir } | Should -Throw
            } finally {
                Pop-Location
                Remove-Item -Path function:\global:git -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath $testDir) {
                    Remove-Item -LiteralPath $testDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It "Updates ui/package.json, ui/src-tauri/Cargo.toml, tauri.conf.json, and runner/Cargo.toml in isolated RepoRoot" {
            $testDir = Join-Path ([System.IO.Path]::GetTempPath()) ("komoyasb-bump-sync-" + [System.Guid]::NewGuid().ToString("N"))
            New-Item -ItemType Directory -Path (Join-Path $testDir "ui\src-tauri") -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $testDir "runner") -Force | Out-Null

            Set-Content -Path (Join-Path $testDir "ui\package.json") -Value "{`n  `"name`": `"ui`",`n  `"version`": `"1.0.0`",`n  `"nested`": { `"version`": `"0.0.1`" }`n}" -Encoding UTF8
            Set-Content -Path (Join-Path $testDir "ui\src-tauri\Cargo.toml") -Value "[package]`nname = `"komoyasb-control-center`"`nversion = `"1.0.0`"`n[dependencies]`nserde = { version = `"1.0`" }" -Encoding UTF8
            Set-Content -Path (Join-Path $testDir "ui\src-tauri\tauri.conf.json") -Value "{`n  `"version`": `"1.0.0`"`n}" -Encoding UTF8
            Set-Content -Path (Join-Path $testDir "runner\Cargo.toml") -Value "[package]`nname = `"komoyasb-run`"`nversion = `"1.0.0`"`n[dependencies]`nserde = { version = `"1.0`" }" -Encoding UTF8

            Push-Location $testDir
            try {
                & $bumpScript -Version "2.3.4" -RepoRoot $testDir

                $pkg = Get-Content -LiteralPath (Join-Path $testDir "ui\package.json") -Raw
                $pkg | Should -Match '"version"\s*:\s*"2\.3\.4"'
                $pkg | Should -Match '"nested":\s*\{\s*"version":\s*"0\.0\.1"\s*\}'

                $tauriCargo = Get-Content -LiteralPath (Join-Path $testDir "ui\src-tauri\Cargo.toml") -Raw
                $tauriCargo | Should -Match 'version = "2\.3\.4"'
                $tauriCargo | Should -Match 'serde = \{ version = "1\.0" \}'

                $tauriConf = Get-Content -LiteralPath (Join-Path $testDir "ui\src-tauri\tauri.conf.json") -Raw
                $tauriConf | Should -Match '"version"\s*:\s*"2\.3\.4"'

                $runnerCargo = Get-Content -LiteralPath (Join-Path $testDir "runner\Cargo.toml") -Raw
                $runnerCargo | Should -Match 'version = "2\.3\.4"'
                $runnerCargo | Should -Match 'serde = \{ version = "1\.0" \}'
            } finally {
                Pop-Location
                if (Test-Path -LiteralPath $testDir) {
                    Remove-Item -LiteralPath $testDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
}
