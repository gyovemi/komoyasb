Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe "YASB Widgets Unit Tests (MED-06)" {
    BeforeAll {
        $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
        $gpuScript = Join-Path $repoRoot "configs\yasb\widgets\Get-GpuMetrics.ps1"
        $komoScript = Join-Path $repoRoot "configs\yasb\widgets\Get-KomorebiStatus.ps1"
    }

    Context "Get-GpuMetrics.ps1 StrictMode & Fallback" {
        It "Declares Set-StrictMode -Version Latest" {
            $content = Get-Content -LiteralPath $gpuScript -Raw
            $content | Should -Match 'Set-StrictMode -Version Latest'
        }

        It "Outputs valid JSON under StrictMode Latest" {
            $sb = [scriptblock]::Create((Get-Content -LiteralPath $gpuScript -Raw))
            $output = & $sb -Format "json"
            $output | Should -Not -BeNullOrEmpty
            $parsed = $output | ConvertFrom-Json
            $parsed.load | Should -BeOfType [int]
            $parsed.temp | Should -BeOfType [int]
            $parsed.name | Should -Not -BeNullOrEmpty
        }

        It "Outputs valid string format under StrictMode Latest" {
            $sb = [scriptblock]::Create((Get-Content -LiteralPath $gpuScript -Raw))
            $output = & $sb -Format "string"
            $output | Should -Not -BeNullOrEmpty
            $output | Should -Match '%\s*\('
        }

        It "Uses DateTimeOffset UTC with RoundtripKind for cache TTL (AUD-037)" {
            $content = Get-Content -LiteralPath $gpuScript -Raw
            $content | Should -Match '\[DateTimeOffset\]::UtcNow'
            $content | Should -Match '\[DateTimeOffset\]::Parse\('
            $content | Should -Match 'RoundtripKind'

            $cacheFile = Join-Path ([System.IO.Path]::GetTempPath()) "komoyasb_gpu_metrics_cache.json"
            $payload = [PSCustomObject]@{
                load = 42
                temp = 61
                name = "TestGPU"
                Timestamp = [DateTimeOffset]::UtcNow.ToString("o")
            }
            $payload | ConvertTo-Json -Compress | Set-Content -LiteralPath $cacheFile -Force

            $output = & $gpuScript -Format "json" -SkipIfThrottled
            $parsed = $output | ConvertFrom-Json
            $parsed.cached | Should -BeTrue
            $parsed.load | Should -Be 42
            $parsed.temp | Should -Be 61
            $parsed.name | Should -Be "TestGPU"
        }
    }

    Context "Get-KomorebiStatus.ps1 StrictMode & Fallback" {
        It "Declares Set-StrictMode -Version Latest" {
            $content = Get-Content -LiteralPath $komoScript -Raw
            $content | Should -Match 'Set-StrictMode -Version Latest'
        }

        It "Guards against negative focused indices and avoids exit 0 in-process (AUD-062)" {
            $content = Get-Content -LiteralPath $komoScript -Raw
            $content | Should -Not -Match '\bexit\s+0\b'
            $content | Should -Match '\$focusedIdx\s+-ge\s+0'
            $content | Should -Match '\$wsFocused\s+-ge\s+0'
        }

        It "Outputs valid JSON when komorebic is offline or state is empty" {
            $sb = [scriptblock]::Create((Get-Content -LiteralPath $komoScript -Raw))
            $output = & $sb
            $output | Should -Not -BeNullOrEmpty
            $parsed = $output | ConvertFrom-Json
            $parsed.status | Should -Not -BeNullOrEmpty
            $parsed.layout | Should -Not -BeNullOrEmpty
            $parsed.focused_index | Should -BeOfType [int]
            $parsed.window_count | Should -BeOfType [int]
            $parsed.icon | Should -Not -BeNullOrEmpty
        }
    }
}
