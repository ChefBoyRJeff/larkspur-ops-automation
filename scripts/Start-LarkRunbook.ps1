<#
.SYNOPSIS
Starts a published aa-lark-ops runbook as a cloud job, waits for it, and prints its status and output.

.DESCRIPTION
Uses the documented REST API (api-version 2024-10-23): PUT jobs/<new GUID> with the runbook name (the job inherits the
runbook's runtime environment), polls the job until it ends, then reads its output. GUIDs are masked in everything
printed. The exit code is 0 only when the job Completed. Runs on the admin PC with the Azure CLI signed in.

.EXAMPLE
./scripts/Start-LarkRunbook.ps1 -Name Test-LarkIdentity
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9_-]{0,62}$')][string]$Name,
    [hashtable]$Parameters = @{},
    [string]$ResourceGroup = 'rg-lark-ops',
    [string]$AccountName = 'aa-lark-ops',
    [int]$TimeoutSeconds = 1800   # Azure Automation SLA: 99.9% of jobs start within 30 minutes; queue waits of 512 s and 908 s seen (m3-04, m7-02)
)
$ErrorActionPreference = 'Stop'
$api = '?api-version=2024-10-23'
$aa = "https://management.azure.com/subscriptions/{subscriptionId}/resourceGroups/$ResourceGroup/providers/Microsoft.Automation/automationAccounts/$AccountName"
$work = Join-Path ([IO.Path]::GetTempPath()) "lark-job-$Name"
New-Item -ItemType Directory -Force -Path $work | Out-Null
$guid = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'

function Write-Step([string]$Text) { "{0}  {1}" -f (Get-Date -Format 'hh:mm:ss tt'), ($Text -replace $guid, '<guid>') }
function Invoke-AzRest {
    param([string]$Method, [string]$Url, [string]$BodyFile, [string]$OutFile)
    $a = @('rest', '--method', $Method, '--url', $Url, '--only-show-errors')
    if ($BodyFile) { $a += @('--body', "@$BodyFile", '--headers', 'Content-Type=application/json') }
    if ($OutFile) { $a += @('--output-file', $OutFile) }
    $out = & az @a 2>&1 | Out-String
    if ($LASTEXITCODE) { throw "az rest $Method failed: $($out.Trim() -replace $guid, '<guid>')" }
    $out
}

$jobName = [guid]::NewGuid().ToString()
$job = "$aa/jobs/$jobName"
$body = Join-Path $work 'job.json'
@{ properties = @{ runbook = @{ name = $Name }; parameters = $Parameters; runOn = '' } } | ConvertTo-Json -Depth 5 | Set-Content $body
$start = Get-Date
Invoke-AzRest -Method put -Url "$job$api" -BodyFile $body | Out-Null
Write-Step "job started for $Name"

$final = 'Completed', 'Failed', 'Stopped', 'Suspended'
$status = ''
do {
    Start-Sleep -Seconds 10
    $p = (Invoke-AzRest -Method get -Url "$job$api" | ConvertFrom-Json).properties
    if ($p.status -ne $status) { $status = $p.status; Write-Step "status: $status" }
} while ($final -notcontains $status -and ((Get-Date) - $start).TotalSeconds -lt $TimeoutSeconds)

# The job resource does not report its runtime environment (checked 12-04-2026); it inherits the runbook's.
Write-Step ("ended: {0} after {1:N0} s" -f $status, ((Get-Date) - $start).TotalSeconds)
if ($p.exception) { Write-Step "exception: $($p.exception)" }
$outFile = Join-Path $work 'output.txt'
Invoke-AzRest -Method get -Url "$job/output$api" -OutFile $outFile | Out-Null
'--- job output ---'
Get-Content $outFile | Where-Object { $_.Trim() } | ForEach-Object { $_ -replace $guid, '<guid>' }
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
if ($status -ne 'Completed') { exit 1 }
