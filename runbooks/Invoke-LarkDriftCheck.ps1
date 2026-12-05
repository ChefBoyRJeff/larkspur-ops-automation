# Invoke-LarkDriftCheck: compares the live Larkspur app stack with the values the platform's Bicep sets
# (larkspur-ops-automation, M3; shared helpers M6). Read-only. Signs in with aa-lark-ops's system-assigned managed
# identity (Reader at subscription scope). Changes nothing.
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
. "$PSScriptRoot/shared/LarkOps.ps1"

$appRg = 'rg-lark-app'
$dataRg = 'rg-lark-data'
$api = 'api-version=2024-03-01'

# The template's identities and what each app or job must carry.
$identityNames = 'id-lark-tracking-api', 'id-lark-migrator'
$expected = [ordered]@{
    'ca-lark-tracking-api' = @{ Kind = 'containerApps'; Identity = 'id-lark-tracking-api'; Env = @{ AZURE_CLIENT_ID = 'id-lark-tracking-api' }; MinReplicas = 1 }
    'job-lark-migrate'     = @{ Kind = 'jobs'; Identity = 'id-lark-migrator'; Env = @{ AZURE_CLIENT_ID = 'id-lark-migrator'; APP_IDENTITY_CLIENT_ID = 'id-lark-tracking-api' } }
    'job-lark-drill'       = @{ Kind = 'jobs'; Identity = 'id-lark-migrator'; Env = @{ AZURE_CLIENT_ID = 'id-lark-migrator' } }
    'job-lark-dnscheck'    = @{ Kind = 'jobs'; Identity = $null; Env = @{} }
}

# Which identity a client ID belongs to, by name; never the ID itself.
function Get-ClientIdOwner([hashtable]$Owners, [string]$ClientId) {
    if (-not $ClientId) { return 'nothing (no value)' }
    $o = $Owners[$ClientId.ToLowerInvariant()]
    if ($o) { $o } else { 'an unknown client ID' }
}

Invoke-LarkCheck -Check drift -Body {
    param($Report)
    Connect-AzAccount -Identity | Out-Null
    $sub = (Get-AzContext).Subscription.Id
    Assert-LarkReadAccess -SubscriptionId $sub

    $found = @{}
    foreach ($kind in 'containerApps', 'jobs') {
        foreach ($res in (Get-LarkArmList -Path "/subscriptions/$sub/resourceGroups/$appRg/providers/Microsoft.App/$kind`?$api" -AllowNotFound)) {
            $found[$res.name] = @{ Kind = $kind; Resource = $res }
        }
    }
    if ($found.Count -eq 0) {
        Write-LarkSummary -Report $Report -Checked 0 -Extra ([ordered]@{ session = 'none' })
        return
    }

    # Client IDs of the template's identities (persistent, in rg-lark-data). If they can't be read the check can't
    # judge anything, so it fails and the failed-job alert reports it.
    $owners = @{}
    foreach ($n in $identityNames) {
        try {
            $id = Get-LarkArmObject -Path "/subscriptions/$sub/resourceGroups/$dataRg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$n`?api-version=2023-01-31"
        } catch {
            throw "can't read identity ${n}: $($_.Exception.Message)"
        }
        $owners[$id.properties.clientId.ToLowerInvariant()] = $n
    }

    $checked = 0
    foreach ($name in $expected.Keys) {
        $want = $expected[$name]
        $checked++
        if (-not $found.ContainsKey($name)) {
            Write-LarkFinding -Report $Report -Severity medium -Resource $name -Detail "expected $($want.Kind -replace 's$', '') is missing during a session (partial deploy?)"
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
            Write-LarkFinding -Report $Report -Severity high -Resource $name -Detail "user-assigned identity is $has, expected $should"
        }

        # Environment variables that name an identity's client ID (first container, as the template defines one).
        $envs = @{}
        foreach ($e in @($res.properties.template.containers)[0].env) { $envs[$e.name] = $e.value }
        foreach ($var in $want.Env.Keys) {
            $owner = Get-ClientIdOwner -Owners $owners -ClientId $envs[$var]
            if ($owner -ne $want.Env[$var]) {
                Write-LarkFinding -Report $Report -Severity high -Resource $name -Detail "$var belongs to $owner, expected $($want.Env[$var])"
            }
        }

        if ($want.ContainsKey('MinReplicas')) {
            $min = $res.properties.template.scale.minReplicas
            if ($min -ne $want.MinReplicas) {
                Write-LarkFinding -Report $Report -Severity medium -Resource $name -Detail "minReplicas is $(if ($null -eq $min) { 'not set' } else { $min }), expected $($want.MinReplicas)"
            }
        }
    }

    foreach ($name in ($found.Keys | Sort-Object)) {
        if ($expected.Contains($name)) { continue }
        $checked++
        $what = $found[$name].Kind -replace 's$', ''
        if ($name -match 'keepwarm') {
            Write-LarkFinding -Report $Report -Severity medium -Resource $name -Detail "keep-warm $what present; it keeps the free SQL database from pausing (INC-010)"
        } else {
            Write-LarkFinding -Report $Report -Severity low -Resource $name -Detail "$what not defined by the platform template"
        }
    }
    Write-LarkSummary -Report $Report -Checked $checked -Extra ([ordered]@{ session = 'running' })
}
