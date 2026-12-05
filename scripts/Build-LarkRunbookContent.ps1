<#
.SYNOPSIS
Returns the text that gets published for runbooks/<Name>.ps1: the runbook with its shared-helpers line replaced by
runbooks/shared/LarkOps.ps1.

.DESCRIPTION
A runbook that uses the shared helpers has exactly one line
    . "$PSScriptRoot/shared/LarkOps.ps1"
which works in tests. An Automation runtime environment can only add modules from a package in a storage account, so
before publishing that line is replaced by the shared file's text between two marker comments. A runbook without the
line is returned unchanged. Line endings in the result are LF. Used by Publish-LarkRunbook.ps1 and by the tests.

.EXAMPLE
./scripts/Build-LarkRunbookContent.ps1 -Name Invoke-LarkDriftCheck
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9_-]{0,62}$')][string]$Name
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$file = Join-Path $repo "runbooks/$Name.ps1"
$shared = Join-Path $repo 'runbooks/shared/LarkOps.ps1'
$loadLine = '. "$PSScriptRoot/shared/LarkOps.ps1"'

if (-not (Test-Path $file)) { throw "no runbook file: runbooks/$Name.ps1" }
$lines = [IO.File]::ReadAllText($file) -replace "`r`n", "`n" -split "`n"
$hits = @($lines | Where-Object { $_.Trim() -eq $loadLine }).Count
if ($hits -gt 1) { throw "runbooks/$Name.ps1 loads the shared helpers $hits times; expected at most 1" }
if ($hits -eq 0) { return ($lines -join "`n") }

$sharedText = ([IO.File]::ReadAllText($shared) -replace "`r`n", "`n").TrimEnd()
$out = foreach ($line in $lines) {
    if ($line.Trim() -eq $loadLine) {
        '# ---- begin runbooks/shared/LarkOps.ps1 (inlined by scripts/Build-LarkRunbookContent.ps1) ----'
        $sharedText
        '# ---- end runbooks/shared/LarkOps.ps1 ----'
    } else {
        $line
    }
}
$out -join "`n"
