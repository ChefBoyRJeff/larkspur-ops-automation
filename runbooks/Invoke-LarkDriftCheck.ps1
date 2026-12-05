# Invoke-LarkDriftCheck: compares the live Larkspur app stack with the values the platform's Bicep sets
# (larkspur-ops-automation, M3). Read-only. Signs in with aa-lark-ops's system-assigned managed identity (Reader at
# subscription scope). Changes nothing.
#
# The app stack in rg-lark-app exists only during a session (deploy ... teardown). With no Container Apps or jobs
# there, the check reports session=none and stops: that is the normal state, not a failure.
# Expected values come from larkspur-azure-platform infra/app/modules/container-apps.bicep. Findings:
#   high    client-id         an AZURE_CLIENT_ID (or APP_IDENTITY_CLIENT_ID) that isn't the expected identity's (INC-008)
#   high    identity          the user-assigned identity attached isn't the expected one
#   medium  min-replicas      the API's minReplicas isn't 1 (INC-010: the fix for the keep-warm job)
#   medium  keepwarm          a container app or job whose name contains "keepwarm" (INC-010)
#   medium  missing           an expected app or job is absent during a session (a partial deploy)
#   low     unexpected        an app or job the template doesn't define
# Output, in the project's format:
#   LARK-FINDING check=drift severity=<low|medium|high> resource=<name> detail=<text>
#   LARK-SUMMARY check=drift findings=<n> checked=<n> session=<running|none>
# No IDs are written: a client ID is reported by the identity it belongs to ("id-lark-migrator") or as "unknown".
$ErrorActionPreference = 'Stop'
$appRg = 'rg-lark-app'
$dataRg = 'rg-lark-data'
$api = 'api-version=2024-03-01'
$guid = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'

# The template's identities and what each app or job must carry.
$identityNames = 'id-lark-tracking-api', 'id-lark-migrator'
$expected = [ordered]@{
    'ca-lark-tracking-api' = @{ Kind = 'containerApps'; Identity = 'id-lark-tracking-api'; Env = @{ AZURE_CLIENT_ID = 'id-lark-tracking-api' }; MinReplicas = 1 }
    'job-lark-migrate'     = @{ Kind = 'jobs'; Identity = 'id-lark-migrator'; Env = @{ AZURE_CLIENT_ID = 'id-lark-migrator'; APP_IDENTITY_CLIENT_ID = 'id-lark-tracking-api' } }
    'job-lark-drill'       = @{ Kind = 'jobs'; Identity = 'id-lark-migrator'; Env = @{ AZURE_CLIENT_ID = 'id-lark-migrator' } }
    'job-lark-dnscheck'    = @{ Kind = 'jobs'; Identity = $null; Env = @{} }
}

Connect-AzAccount -Identity | Out-Null
$sub = (Get-AzContext).Subscription.Id

# GET an ARM list, following nextLink pages. A missing resource group counts as an empty list.
function Get-ArmList([string]$Path) {
    $items = [Collections.Generic.List[object]]::new()
    $r = Invoke-AzRestMethod -Method GET -Path $Path
    while ($true) {
        if ($r.StatusCode -eq 404) { return , $items }
        if ($r.StatusCode -ne 200) { throw "GET $(($Path.Split('?')[0]) -replace $guid, '<id>') returned $($r.StatusCode)" }
        $page = $r.Content | ConvertFrom-Json
        foreach ($v in $page.value) { $items.Add($v) }
        if (-not $page.nextLink) { break }
        $r = Invoke-AzRestMethod -Method GET -Uri $page.nextLink
    }
    , $items
}

$found = @{}
foreach ($kind in 'containerApps', 'jobs') {
    foreach ($res in (Get-ArmList "/subscriptions/$sub/resourceGroups/$appRg/providers/Microsoft.App/$kind`?$api")) {
        $found[$res.name] = @{ Kind = $kind; Resource = $res }
    }
}
if ($found.Count -eq 0) {
    "LARK-SUMMARY check=drift findings=0 checked=0 session=none"
    return
}

# Client IDs of the template's identities (persistent, in rg-lark-data). If they can't be read the check can't
# judge anything, so it fails and the failed-job alert reports it.
$clientIdOwner = @{}
foreach ($n in $identityNames) {
    $r = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$sub/resourceGroups/$dataRg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$n`?api-version=2023-01-31"
    if ($r.StatusCode -ne 200) { throw "can't read identity $n (HTTP $($r.StatusCode))" }
    $clientIdOwner[(($r.Content | ConvertFrom-Json).properties.clientId).ToLowerInvariant()] = $n
}
function Get-Owner([string]$ClientId) {
    if (-not $ClientId) { return 'nothing (no value)' }
    $o = $clientIdOwner[$ClientId.ToLowerInvariant()]
    if ($o) { $o } else { 'an unknown client ID' }
}

$findingLines = [Collections.Generic.List[string]]::new()
$checked = 0
function Write-Finding([string]$Severity, [string]$Resource, [string]$Detail) {
    $line = "LARK-FINDING check=drift severity=$Severity resource=$Resource detail=$($Detail -replace $guid, '<id>')"
    $findingLines.Add($line)
    $line
}

foreach ($name in $expected.Keys) {
    $want = $expected[$name]
    $checked++
    if (-not $found.ContainsKey($name)) {
        Write-Finding medium $name "expected $($want.Kind -replace 's$', '') is missing during a session (partial deploy?)"
        continue
    }
    $res = $found[$name].Resource

    # Attached user-assigned identities, by name (the keys are resource IDs).
    $attached = @()
    if ($res.identity -and $res.identity.userAssignedIdentities) {
        $attached = @($res.identity.userAssignedIdentities.PSObject.Properties.Name | ForEach-Object { $_.Split('/')[-1] })
    }
    $wantIds = @($want.Identity | Where-Object { $_ })
    $idOk = ($attached.Count -eq $wantIds.Count) -and -not @($attached | Where-Object { $wantIds -notcontains $_ }).Count
    if (-not $idOk) {
        $has = if ($attached.Count) { $attached -join ', ' } else { 'none' }
        $should = if ($wantIds.Count) { $wantIds -join ', ' } else { 'none' }
        Write-Finding high $name "user-assigned identity is $has, expected $should"
    }

    # Environment variables that name an identity's client ID (first container, as the template defines one).
    $envs = @{}
    foreach ($e in @($res.properties.template.containers)[0].env) { $envs[$e.name] = $e.value }
    foreach ($var in $want.Env.Keys) {
        $owner = Get-Owner $envs[$var]
        if ($owner -ne $want.Env[$var]) {
            Write-Finding high $name "$var belongs to $owner, expected $($want.Env[$var])"
        }
    }

    if ($want.ContainsKey('MinReplicas')) {
        $min = $res.properties.template.scale.minReplicas
        if ($min -ne $want.MinReplicas) {
            Write-Finding medium $name "minReplicas is $(if ($null -eq $min) { 'not set' } else { $min }), expected $($want.MinReplicas)"
        }
    }
}

foreach ($name in ($found.Keys | Sort-Object)) {
    if ($expected.Contains($name)) { continue }
    $checked++
    if ($name -match 'keepwarm') {
        Write-Finding medium $name "keep-warm $($found[$name].Kind -replace 's$', '') present; it keeps the free SQL database from pausing (INC-010)"
    } else {
        Write-Finding low $name "$($found[$name].Kind -replace 's$', '') not defined by the platform template"
    }
}
"LARK-SUMMARY check=drift findings=$($findingLines.Count) checked=$checked session=running"
