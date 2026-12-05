# Invoke-LarkAccessReport: weekly review of Azure role assignments (larkspur-ops-automation, M2; shared helpers M6).
# Read-only. Signs in with aa-lark-ops's system-assigned managed identity (Reader at subscription scope for the
# assignments, Microsoft Graph Directory.Read.All for the principals). Changes nothing.
#
# Lists every role assignment that applies to the subscription: at the subscription, below it (resource groups,
# resources) and inherited from above (management groups, root). Findings:
#   high    privileged-role   Owner or User Access Administrator held by anyone
#   medium  deleted-principal the user, group or app no longer exists ("Identity not found" in the portal)
#   low     direct-user       a role given to a user directly instead of through a group
# Output: one line per finding, then one summary line, in the project's format:
#   LARK-FINDING check=access severity=<low|medium|high> resource=<scope> detail=<text>
#   LARK-SUMMARY check=access findings=<n> checked=<n> directory=<available|unavailable>
# No IDs or email addresses are written: principals appear by display name and type, scopes by name.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/shared/LarkOps.ps1"

$privileged = 'Owner', 'User Access Administrator'

# A readable name for a scope; never the subscription ID.
function Get-ScopeLabel([string]$Scope) {
    if ($Scope -eq '/') { return 'root' }
    if ($Scope -match '^/providers/Microsoft\.Management/managementGroups/([^/]+)$') { return 'management-group' }
    if ($Scope -match '^/subscriptions/[^/]+$') { return 'subscription' }
    if ($Scope -match '^/subscriptions/[^/]+/resourceGroups/([^/]+)$') { return "rg:$($Matches[1])" }
    if ($Scope -match '^/subscriptions/[^/]+/resourceGroups/([^/]+)/providers/(.+)/([^/]+)$') { return "rg:$($Matches[1])/$($Matches[3])" }
    return 'other-scope'
}

Invoke-LarkCheck -Check access -Body {
    param($Report)
    Connect-AzAccount -Identity | Out-Null
    $sub = (Get-AzContext).Subscription.Id
    Assert-LarkReadAccess -SubscriptionId $sub

    $roleName = @{}
    foreach ($d in (Get-LarkArmList -Path "/subscriptions/$sub/providers/Microsoft.Authorization/roleDefinitions?api-version=2022-04-01")) {
        $roleName[$d.name] = $d.properties.roleName
    }
    $assignments = Get-LarkArmList -Path "/subscriptions/$sub/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01"
    # Never true in a working setup: this identity's own role assignment is always in the list (m7-01).
    if (-not $assignments.Count) { throw 'no role assignments visible, not even this identity''s own: the list is filtered, so the identity has probably lost a read role' }

    # Resolve principals through Microsoft Graph (directoryObjects/getByIds, up to 1000 IDs per call).
    $principals = @{}
    $directory = 'available'
    try {
        $tok = (Get-AzAccessToken -ResourceUrl 'https://graph.microsoft.com').Token
        if ($tok -is [securestring]) { $tok = [System.Net.NetworkCredential]::new('', $tok).Password }
        $ids = @($assignments | ForEach-Object { $_.properties.principalId } | Sort-Object -Unique)
        for ($i = 0; $i -lt $ids.Count; $i += 1000) {
            $chunk = $ids[$i..([math]::Min($i + 999, $ids.Count - 1))]
            $body = @{ ids = @($chunk); types = @('user', 'group', 'servicePrincipal') } | ConvertTo-Json
            $res = Invoke-RestMethod -Method POST -Uri 'https://graph.microsoft.com/v1.0/directoryObjects/getByIds' `
                -Headers @{ Authorization = "Bearer $tok" } -ContentType 'application/json' -Body $body
            foreach ($o in $res.value) { $principals[$o.id] = $o }
        }
    } catch {
        $directory = 'unavailable'
        Write-LarkWarning -Report $Report -Detail "directory lookup failed, deleted principals not checked: $($_.Exception.Message)"
    } finally {
        Remove-Variable tok -ErrorAction SilentlyContinue
    }

    foreach ($a in $assignments) {
        $p = $a.properties
        $defId = $p.roleDefinitionId.Split('/')[-1]
        if (-not $roleName.ContainsKey($defId)) {
            # A custom role assignable only below the subscription is not in the subscription's list: read it directly.
            $r = Invoke-AzRestMethod -Method GET -Path "$($p.roleDefinitionId)?api-version=2022-04-01"
            $roleName[$defId] = if ($r.StatusCode -eq 200) { ($r.Content | ConvertFrom-Json).properties.roleName } else { 'unknown-role' }
        }
        $role = $roleName[$defId]
        $scope = Get-ScopeLabel $p.scope
        $obj = $principals[$p.principalId]
        $who = if ($obj) { "$($obj.displayName) ($($p.principalType))" } elseif ($directory -eq 'available') { "deleted $($p.principalType)" } else { "a $($p.principalType)" }

        if ($privileged -contains $role) {
            Write-LarkFinding -Report $Report -Severity high -Resource $scope -Detail "$role held by $who"
        }
        if ($directory -eq 'available' -and -not $obj -and $p.principalType -ne 'ForeignGroup') {
            Write-LarkFinding -Report $Report -Severity medium -Resource $scope -Detail "$role assigned to a $($p.principalType) that no longer exists (created $(([datetime]$p.createdOn).ToString('MM-dd-yyyy')))"
        }
        # A deleted user is already reported above; this rule is about live accounts.
        if ($p.principalType -eq 'User' -and ($obj -or $directory -ne 'available')) {
            $user = if ($obj) { $obj.displayName } else { 'a user' }
            Write-LarkFinding -Report $Report -Severity low -Resource $scope -Detail "$role assigned directly to $user instead of through a group"
        }
    }
    Write-LarkSummary -Report $Report -Checked $assignments.Count -Extra ([ordered]@{ directory = $directory })
}
