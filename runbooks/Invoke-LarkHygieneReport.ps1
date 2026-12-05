# Invoke-LarkHygieneReport: weekly check for untagged and leftover resources across the subscription
# (larkspur-ops-automation, M5). Read-only. Signs in with aa-lark-ops's system-assigned managed identity (Reader and
# Cost Management Reader at subscription scope). Changes nothing: every finding is a decision for a person.
#
# Findings:
#   medium  unattached-disk   a managed disk with diskState Unattached (it keeps billing)
#   medium  unused-public-ip  a public IP with no IP configuration and no NAT gateway (a Standard IP keeps billing)
#   low     missing-tag       resources or a resource group without the costCenter tag (one finding per group)
#   low     empty-group       a resource group with no resources, except groups that are empty by design (below)
#   low     orphan-budget     a budget whose resource group filter names only groups that no longer exist
# Output:
#   LARK-FINDING check=hygiene severity=<low|medium|high> resource=<name> detail=<text>
#   LARK-SUMMARY check=hygiene findings=<n> checked=<resources> groups=<n> budgets=<n>
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/shared/LarkOps.ps1"

$requiredTag = 'costCenter'
# Empty by design: rg-lark-app holds the platform's policy and RBAC assignments and is rebuilt every session.
$emptyByDesign = @{ 'rg-lark-app' = 'empty between Larkspur sessions by design' }

function Test-HasTag($Tags, [string]$Name) {
    if (-not $Tags) { return $false }
    # Tag names are case-insensitive in Azure; -contains is case-insensitive too.
    @($Tags.PSObject.Properties.Name) -contains $Name
}

# The resource group names a budget's filter lists (a single dimension, or dimensions inside "and").
function Get-BudgetGroup($Budget) {
    $f = $Budget.properties.filter
    $dims = @()
    if ($f.dimensions) { $dims += $f.dimensions }
    if ($f.and) { $dims += @($f.and | ForEach-Object { $_.dimensions } | Where-Object { $_ }) }
    @($dims | Where-Object { $_.name -eq 'ResourceGroupName' } | ForEach-Object { $_.values } | Where-Object { $_ })
}

Invoke-LarkCheck -Check hygiene -Body {
    param($Report)
    Connect-AzAccount -Identity | Out-Null
    $sub = (Get-AzContext).Subscription.Id
    Assert-LarkReadAccess -SubscriptionId $sub

    # Get-LarkArmList returns its list as one object: assign, then count or pipe the variable.
    $groups = Get-LarkArmList -Path "/subscriptions/$sub/resourcegroups?api-version=2021-04-01"
    $resources = Get-LarkArmList -Path "/subscriptions/$sub/resources?api-version=2021-04-01"
    $groupNames = @{}
    foreach ($g in $groups) { $groupNames[$g.name.ToLowerInvariant()] = $g.name }

    # Resource group of each resource, from its ID (case-insensitive, as Azure treats group names).
    $byGroup = @{}
    foreach ($r in $resources) {
        if ($r.id -match '/resourceGroups/([^/]+)/') {
            $key = $Matches[1].ToLowerInvariant()
            if (-not $byGroup.ContainsKey($key)) { $byGroup[$key] = [Collections.Generic.List[object]]::new() }
            $byGroup[$key].Add($r)
        }
    }

    # 1. Unattached managed disks
    $disks = Get-LarkArmList -Path "/subscriptions/$sub/providers/Microsoft.Compute/disks?api-version=2023-04-02"
    foreach ($d in ($disks | Where-Object { $_.properties.diskState -eq 'Unattached' } | Sort-Object name)) {
        $rg = if ($d.id -match '/resourceGroups/([^/]+)/') { $Matches[1] } else { '?' }
        Write-LarkFinding -Report $Report -Severity medium -Resource "rg:$rg/$($d.name)" -Detail "managed disk is Unattached ($($d.sku.name), $($d.properties.diskSizeGB) GB); it keeps billing until deleted"
    }

    # 2. Public IPs not attached to anything
    $ips = Get-LarkArmList -Path "/subscriptions/$sub/providers/Microsoft.Network/publicIPAddresses?api-version=2023-09-01"
    foreach ($ip in ($ips | Where-Object { -not $_.properties.ipConfiguration -and -not $_.properties.natGateway } | Sort-Object name)) {
        $rg = if ($ip.id -match '/resourceGroups/([^/]+)/') { $Matches[1] } else { '?' }
        Write-LarkFinding -Report $Report -Severity medium -Resource "rg:$rg/$($ip.name)" -Detail "public IP is not attached to anything ($($ip.sku.name)); a Standard IP keeps billing until deleted"
    }

    # 3 and 4. Missing costCenter tags (per group) and empty groups
    foreach ($g in ($groups | Sort-Object name)) {
        $key = $g.name.ToLowerInvariant()
        $members = if ($byGroup.ContainsKey($key)) { $byGroup[$key] } else { @() }
        $untagged = @($members | Where-Object { -not (Test-HasTag $_.tags $requiredTag) } | ForEach-Object name | Sort-Object)
        $groupUntagged = -not (Test-HasTag $g.tags $requiredTag)
        if ($untagged.Count -or $groupUntagged) {
            $parts = @()
            if ($groupUntagged) { $parts += 'the group itself' }
            if ($untagged.Count) {
                $shown = ($untagged | Select-Object -First 5) -join ', '
                $more = if ($untagged.Count -gt 5) { " and $($untagged.Count - 5) more" } else { '' }
                $parts += "$($untagged.Count) of $(@($members).Count) resources ($shown$more)"
            }
            Write-LarkFinding -Report $Report -Severity low -Resource "rg:$($g.name)" -Detail "no $requiredTag tag on $($parts -join ' and ')"
        }
        if (-not @($members).Count) {
            if ($emptyByDesign.ContainsKey($g.name)) { continue }
            Write-LarkFinding -Report $Report -Severity low -Resource "rg:$($g.name)" -Detail 'resource group has no resources; delete it if its project is finished'
        }
    }

    # 5. Budgets that watch only resource groups that no longer exist
    $budgets = Get-LarkArmList -Path "/subscriptions/$sub/providers/Microsoft.Consumption/budgets?api-version=2023-05-01"
    foreach ($b in ($budgets | Sort-Object name)) {
        $watched = @(Get-BudgetGroup $b)
        if (-not $watched.Count) { continue }
        $missing = @($watched | Where-Object { -not $groupNames.ContainsKey($_.ToLowerInvariant()) })
        if ($missing.Count -eq $watched.Count) {
            Write-LarkFinding -Report $Report -Severity low -Resource $b.name -Detail "budget watches only resource groups that no longer exist ($($watched -join ', ')); delete it if the project is finished"
        }
    }

    Write-LarkSummary -Report $Report -Checked @($resources).Count -Extra ([ordered]@{ groups = @($groups).Count; budgets = @($budgets).Count })
}
