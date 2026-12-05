<#
.SYNOPSIS
Runs every repository check: PSScriptAnalyzer, the Pester tests (mocked Azure calls) and Bicep lint and build.

.DESCRIPTION
The same script runs in the GitHub "checks" workflow and on the admin PC, so both give the same answer.
  1. PSScriptAnalyzer on runbooks/ and scripts/ with PSScriptAnalyzerSettings.psd1: any error or warning fails.
  2. Pester on tests/: every Azure call is mocked (no sign-in, no cost); any failed test fails.
  3. Bicep: lint infra/main.bicep (bicepconfig.json sets the rules), build it and build infra/main.bicepparam.
     Uses a standalone bicep on PATH if there is one, otherwise the Azure CLI's (az bicep).
Exits 1 if anything failed. Needs Pester 5.5 or later and PSScriptAnalyzer 1.22 or later.

.EXAMPLE
./scripts/Invoke-LarkChecks.ps1
#>
[CmdletBinding()]
param(
    [switch]$SkipBicep
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$failed = [Collections.Generic.List[string]]::new()

# 1. PSScriptAnalyzer
Import-Module PSScriptAnalyzer -MinimumVersion 1.22.0
"PSScriptAnalyzer $((Get-Module PSScriptAnalyzer).Version)"
$settings = Join-Path $repo 'PSScriptAnalyzerSettings.psd1'
$diag = foreach ($dir in 'runbooks', 'scripts') {
    Invoke-ScriptAnalyzer -Path (Join-Path $repo $dir) -Recurse -Settings $settings
}
if ($diag) {
    $diag | ForEach-Object { '  {0}:{1} {2} {3}: {4}' -f (Split-Path $_.ScriptPath -Leaf), $_.Line, $_.Severity, $_.RuleName, $_.Message }
    $failed.Add("PSScriptAnalyzer: $(@($diag).Count) issue(s)")
} else {
    '  no errors or warnings'
}

# 2. Pester
Import-Module Pester -MinimumVersion 5.5.0
"Pester $((Get-Module Pester).Version)"
$config = New-PesterConfiguration
$config.Run.Path = Join-Path $repo 'tests'
$config.Run.PassThru = $true
$config.Output.Verbosity = 'Detailed'
$result = Invoke-Pester -Configuration $config
if ($result.Result -ne 'Passed') { $failed.Add("Pester: $($result.FailedCount) failed, $($result.PassedCount) passed") }
# The tests replace az and the Az cmdlets with global functions and must remove them; a leftover would shadow the
# real command for everything that runs after the tests (m4-m5-02: a leftover az broke the Bicep step).
$leaked = @(Get-Command -CommandType Function -Name az, Connect-AzAccount, Get-AzContext, Invoke-AzRestMethod, Get-AzAccessToken -ErrorAction SilentlyContinue)
if ($leaked) { $failed.Add("tests left stand-in function(s) behind: $(($leaked.Name) -join ', ')") }

# 3. Bicep
if (-not $SkipBicep) {
    $bicep = Get-Command bicep -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $steps = @(
        @{ Name = 'lint infra/main.bicep'; Args = @('lint', (Join-Path $repo 'infra/main.bicep')) }
        @{ Name = 'build infra/main.bicep'; Args = @('build', (Join-Path $repo 'infra/main.bicep'), '--stdout') }
        @{ Name = 'build infra/main.bicepparam'; Args = @('build-params', (Join-Path $repo 'infra/main.bicepparam'), '--stdout') }
    )
    foreach ($s in $steps) {
        if ($bicep) {
            $out = & $bicep.Source @($s.Args) 2>&1 | Out-String
        } else {
            # az bicep takes the file as --file. Call the az program itself, never a function of the same name.
            $az = Get-Command az -CommandType Application -ErrorAction Stop | Select-Object -First 1
            $azArgs = @('bicep', $s.Args[0], '--file', $s.Args[1]) + @($s.Args | Select-Object -Skip 2)
            $out = & $az.Source @azArgs 2>&1 | Out-String
        }
        if ($LASTEXITCODE) {
            "  bicep $($s.Name): FAILED"
            $out.Trim() -split "`r?`n" | Select-Object -First 20 | ForEach-Object { "    $_" }
            $failed.Add("bicep $($s.Name)")
        } else {
            "  bicep $($s.Name): ok"
        }
    }
}

if ($failed.Count) {
    "CHECKS FAILED: $($failed -join '; ')"
    exit 1
}
'ALL CHECKS PASSED'
