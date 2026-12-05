<#
.SYNOPSIS
Makes sure each runbook is linked exactly once to each schedule that infra/job-schedules.psd1 lists for it.

.DESCRIPTION
Publishing a runbook replaces its job schedule links under new IDs (controlled test in m4-m5-02), so links can't be
kept by Bicep under fixed names: a stale name would make the next deploy link the runbook a second time. This script
keeps them instead, through the Automation REST API (api-version 2024-10-23):
  - no link for a listed runbook and schedule: creates one (a new GUID name), if the schedule is deployed;
  - more than one: deletes the extra links, keeping one, so the runbook runs once per schedule;
  - exactly one: leaves it alone;
  - a link the data file doesn't list: reported, never changed.
Publish-LarkRunbook.ps1 runs it for the runbook it published. Run it with no -Name after a deploy that adds a
schedule. Runs on the admin PC with the Azure CLI signed in; IDs are masked in everything printed.

.EXAMPLE
./scripts/Sync-LarkJobSchedules.ps1
./scripts/Sync-LarkJobSchedules.ps1 -Name Invoke-LarkCostGuard
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z][A-Za-z0-9_-]{0,62}$')][string]$Name,
    [string]$ResourceGroup = 'rg-lark-ops',
    [string]$AccountName = 'aa-lark-ops'
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$map = Import-PowerShellDataFile (Join-Path $repo 'infra/job-schedules.psd1')
$api = '?api-version=2024-10-23'
$aa = "https://management.azure.com/subscriptions/{subscriptionId}/resourceGroups/$ResourceGroup/providers/Microsoft.Automation/automationAccounts/$AccountName"
$guid = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
$work = Join-Path ([IO.Path]::GetTempPath()) 'lark-sync-links'
New-Item -ItemType Directory -Force -Path $work | Out-Null

function Write-Step([string]$Text) { "{0}  {1}" -f (Get-Date -Format 'hh:mm:ss tt'), ($Text -replace $guid, '<guid>') }
# az is az.cmd on Windows: bodies go through files (@path) and every call checks the exit code.
function Invoke-AzRest {
    param([string]$Method, [string]$Url, [string]$BodyFile)
    $a = @('rest', '--method', $Method, '--url', $Url, '--only-show-errors')
    if ($BodyFile) { $a += @('--body', "@$BodyFile", '--headers', 'Content-Type=application/json') }
    $out = & az @a 2>&1 | Out-String
    if ($LASTEXITCODE) { throw "az rest $Method failed: $($out.Trim() -replace $guid, '<guid>')" }
    $out
}

if ($Name -and -not $map.ContainsKey($Name)) {
    Write-Step "links: $Name has no schedule in infra/job-schedules.psd1, nothing to link"
    return
}
$names = if ($Name) { @($Name) } else { @($map.Keys | Sort-Object) }
$links = @((Invoke-AzRest -Method get -Url "$aa/jobSchedules$api" | ConvertFrom-Json).value)
$deployed = @((Invoke-AzRest -Method get -Url "$aa/schedules$api" | ConvertFrom-Json).value | ForEach-Object { $_.name })
$waiting = 0

foreach ($rb in $names) {
    foreach ($sch in @($map[$rb])) {
        $mine = @($links | Where-Object { $_.properties.runbook.name -eq $rb -and $_.properties.schedule.name -eq $sch })
        if ($mine.Count -eq 1) {
            Write-Step "links: $rb <-> $sch linked once (ok)"
        } elseif ($mine.Count -gt 1) {
            foreach ($extra in ($mine | Select-Object -Skip 1)) {
                Invoke-AzRest -Method delete -Url "$aa/jobSchedules/$($extra.properties.jobScheduleId)$api" | Out-Null
            }
            Write-Step "links: $rb <-> $sch was linked $($mine.Count) times; removed $($mine.Count - 1) extra link(s)"
        } elseif ($deployed -notcontains $sch) {
            Write-Step "links: WARNING schedule $sch is not deployed yet; deploy infra/main.bicep, then run scripts/Sync-LarkJobSchedules.ps1"
            $waiting++
        } else {
            $body = Join-Path $work 'link.json'
            @{ properties = @{ runbook = @{ name = $rb }; schedule = @{ name = $sch }; runOn = ''; parameters = @{} } } | ConvertTo-Json -Depth 5 | Set-Content $body
            Invoke-AzRest -Method put -Url "$aa/jobSchedules/$([guid]::NewGuid())$api" -BodyFile $body | Out-Null
            Write-Step "links: $rb <-> $sch created"
        }
    }
}

# Links the data file doesn't list (for the runbooks checked): reported only.
foreach ($l in $links) {
    $rb = $l.properties.runbook.name; $sch = $l.properties.schedule.name
    if ($names -contains $rb -and @($map[$rb]) -notcontains $sch) {
        Write-Step "links: NOTE $rb <-> $sch is not in infra/job-schedules.psd1; left unchanged"
    }
}
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
if ($waiting) { Write-Step "links: $waiting link(s) wait for their schedule" }
