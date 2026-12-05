<#
.SYNOPSIS
Publishes runbooks/<Name>.ps1 (with the shared helpers inlined) to aa-lark-ops, linked to the PowerShell 7.6 runtime
environment rt-lark-ps76.

.DESCRIPTION
Azure Automation's source control integration does not support runbooks on PowerShell 7.4/7.6 runtime
environments, so the repository publishes its own runbooks with the documented REST API (api-version 2024-10-23):
  1. builds the publishable text with Build-LarkRunbookContent.ps1 (runbooks/shared/LarkOps.ps1 inlined, M6) and
     checks it: it parses as PowerShell, holds no GUIDs or email addresses, and no longer loads the shared file;
  2. creates the runbook (PUT) linked to the runtime environment, or updates an existing one's runtime
     environment, description and tags (PATCH), so an existing published version is never replaced by an empty one;
  3. uploads the built text as the draft (PUT draft/content, text/powershell) and waits until the draft equals it;
  4. publishes the draft (POST publish) and waits until the published content equals it;
  5. runs Sync-LarkJobSchedules.ps1 for the runbook: publishing replaces its schedule links under new IDs
     (m4-m5-02), so the links are checked (and created if missing, or de-duplicated) after every publish.
Nothing is published unless the draft matches the built text. Runs on the admin PC with the Azure CLI signed in (az login).
Uses az's {subscriptionId} placeholder, so the subscription ID is never typed or printed.

.EXAMPLE
./scripts/Publish-LarkRunbook.ps1 -Name Test-LarkIdentity -Description 'M1 hello world: identity, read, refused write'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9_-]{0,62}$')][string]$Name,
    [string]$Description = '',
    [string]$ResourceGroup = 'rg-lark-ops',
    [string]$AccountName = 'aa-lark-ops',
    [string]$RuntimeEnvironment = 'rt-lark-ps76',
    [string]$Location = 'eastus',
    [int]$TimeoutSeconds = 180
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$source = Join-Path $repo "runbooks/$Name.ps1"
$api = '?api-version=2024-10-23'
$aa = "https://management.azure.com/subscriptions/{subscriptionId}/resourceGroups/$ResourceGroup/providers/Microsoft.Automation/automationAccounts/$AccountName"
$rb = "$aa/runbooks/$Name"
# Runtime environments accept at most 3 tags (M1); runbooks get the same three.
$tags = @{ costCenter = 'CC-LARK-01'; project = 'larkspur-ops-automation'; owner = 'platform' }
$work = Join-Path ([IO.Path]::GetTempPath()) "lark-publish-$Name"
New-Item -ItemType Directory -Force -Path $work | Out-Null

function Write-Step([string]$Text) { "{0}  {1}" -f (Get-Date -Format 'hh:mm:ss tt'), $Text }
# az is az.cmd on Windows: bodies go through files (@path), never inline JSON, and every call checks the exit code.
function Invoke-AzRest {
    param([string]$Method, [string]$Url, [string]$BodyFile, [string]$ContentType = 'application/json', [string]$OutFile)
    $a = @('rest', '--method', $Method, '--url', $Url, '--only-show-errors')
    if ($BodyFile) { $a += @('--body', "@$BodyFile", '--headers', "Content-Type=$ContentType") }
    if ($OutFile) { $a += @('--output-file', $OutFile) }
    $out = & az @a 2>&1 | Out-String
    if ($LASTEXITCODE) {
        $msg = $out.Trim() -replace '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}', '<guid>'
        throw "az rest $Method failed: $msg"
    }
    $out
}
# Compare content ignoring line endings and trailing whitespace at the end (Azure stores what was sent).
function Get-ContentKey([string]$Path) {
    if (-not (Test-Path $Path)) { return $null }
    $t = ([IO.File]::ReadAllText($Path) -replace "`r`n", "`n").TrimEnd()
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($t))).ToLower()
}
function Wait-Content([string]$Url, [string]$Expected, [string]$What, [int]$Seconds) {
    $tmp = Join-Path $work "$What.ps1"
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        Remove-Item $tmp -ErrorAction SilentlyContinue
        # Not ready yet (for example the draft is still being written) is normal here: note it and poll again.
        try { Invoke-AzRest -Method get -Url $Url -OutFile $tmp | Out-Null } catch { Write-Verbose "$What not readable yet: $($_.Exception.Message)" }
        if ((Get-ContentKey $tmp) -eq $Expected) { return }
        Start-Sleep -Seconds 5
    } while ((Get-Date) -lt $deadline)
    throw "$What content did not match the built text within $Seconds s"
}

# 1. Build the publishable text (shared helpers inlined) and check it
if (-not (Test-Path $source)) { throw "no runbook file: $source" }
$text = & (Join-Path $PSScriptRoot 'Build-LarkRunbookContent.ps1') -Name $Name
$file = Join-Path $work "$Name.ps1"
[IO.File]::WriteAllText($file, $text)
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$errors)
if ($errors.Count) { throw "$Name.ps1 (built) does not parse: line $($errors[0].Extent.StartLineNumber): $($errors[0].Message)" }
if ($text -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}') { throw "$Name.ps1 contains a GUID; runbooks must not hold IDs" }
if ($text -match '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}') { throw "$Name.ps1 contains an email address" }
if ($text -match '(?m)^\s*\.\s+"\$PSScriptRoot/shared/') { throw "$Name.ps1 still loads the shared helpers from a file after the build" }
$key = Get-ContentKey $file
$inlined = if ($text -match 'begin runbooks/shared/LarkOps\.ps1') { 'shared helpers inlined' } else { 'no shared helpers' }
Write-Step "built ok: runbooks/$Name.ps1 ($inlined), $([Text.Encoding]::UTF8.GetByteCount($text)) bytes, sha256 $($key.Substring(0, 12))"

# 2. Create or update the runbook resource
$exists = $true
try { Invoke-AzRest -Method get -Url "$rb$api" | Out-Null } catch { if ($_.Exception.Message -match 'NotFound|ResourceNotFound|404') { $exists = $false } else { throw } }
$body = Join-Path $work 'runbook.json'
if ($exists) {
    @{ properties = @{ runtimeEnvironment = $RuntimeEnvironment; description = $Description }; tags = $tags } | ConvertTo-Json -Depth 5 | Set-Content $body
    Invoke-AzRest -Method patch -Url "$rb$api" -BodyFile $body | Out-Null
    Write-Step "updated runbook $Name (runtime environment $RuntimeEnvironment)"
} else {
    @{ location = $Location; tags = $tags; properties = @{ runbookType = 'PowerShell'; runtimeEnvironment = $RuntimeEnvironment; description = $Description; logProgress = $false; logVerbose = $false } } |
        ConvertTo-Json -Depth 5 | Set-Content $body
    Invoke-AzRest -Method put -Url "$rb$api" -BodyFile $body | Out-Null
    Write-Step "created runbook $Name (runtime environment $RuntimeEnvironment)"
}

# 3. Upload the draft and wait until it matches the built text
Invoke-AzRest -Method put -Url "$rb/draft/content$api" -BodyFile $file -ContentType 'text/powershell' | Out-Null
Wait-Content -Url "$rb/draft/content$api" -Expected $key -What 'draft' -Seconds $TimeoutSeconds
Write-Step 'draft uploaded and matches the built text'

# 4. Publish and wait until the published content matches the built text
Invoke-AzRest -Method post -Url "$rb/publish$api" | Out-Null
Wait-Content -Url "$rb/content$api" -Expected $key -What 'published' -Seconds $TimeoutSeconds
$state = (Invoke-AzRest -Method get -Url "$rb$api" | ConvertFrom-Json).properties
Write-Step "published: state $($state.state), runtime environment $($state.runtimeEnvironment), published content sha256 $($key.Substring(0, 12)) matches the built text"
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue

# 5. Schedule links (publishing replaces them under new IDs)
& (Join-Path $PSScriptRoot 'Sync-LarkJobSchedules.ps1') -Name $Name -ResourceGroup $ResourceGroup -AccountName $AccountName
