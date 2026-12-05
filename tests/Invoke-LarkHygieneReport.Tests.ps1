# Tests for runbooks/Invoke-LarkHygieneReport.ps1. MOCK: Azure calls are replaced (see TestHelpers.ps1).
BeforeAll {
    . "$PSScriptRoot/TestHelpers.ps1"
    $script:runbook = "$PSScriptRoot/../runbooks/Invoke-LarkHygieneReport.ps1"

    function global:New-HygieneResource([string]$Group, [string]$Type, [string]$Name, [bool]$Tagged = $true) {
        $r = @{ name = $Name; type = $Type; id = "/subscriptions/$(New-TestGuid 0)/resourceGroups/$Group/providers/$Type/$Name" }
        if ($Tagged) { $r.tags = @{ costCenter = 'CC-LARK-01' } }
        $r
    }
    function global:New-HygieneState {
        @{
            Groups    = @(
                @{ name = 'rg-lark-data'; tags = @{ costCenter = 'CC-LARK-01' } }
                @{ name = 'rg-lark-app'; tags = @{ costCenter = 'CC-LARK-01' } }
                @{ name = 'rg-lark-ops'; tags = @{ CostCenter = 'CC-LARK-01' } }
            )
            Resources = @(
                (New-HygieneResource 'rg-lark-data' 'Microsoft.Sql/servers' 'sql-lark-test')
                (New-HygieneResource 'rg-lark-ops' 'Microsoft.Automation/automationAccounts' 'aa-lark-ops')
            )
            Disks     = @()
            CanaryStatus = 200
            Ips       = @()
            Budgets   = @(
                @{ name = 'budget-larkspur-platform'; properties = @{ filter = @{ dimensions = @{ name = 'ResourceGroupName'; operator = 'In'; values = @('rg-lark-data', 'rg-lark-app', 'rg-lark-app-infra') } } } }
                @{ name = 'budget-az104-lab'; properties = @{ filter = @{} } }
            )
        }
    }
}
AfterAll {
    Remove-Item Function:\New-HygieneResource, Function:\New-HygieneState -ErrorAction SilentlyContinue
    Remove-Variable HygieneState -Scope Global -ErrorAction SilentlyContinue
    Remove-TestStandIns
}

Describe 'Invoke-LarkHygieneReport (mock)' {
    BeforeEach {
        $global:HygieneState = New-HygieneState
        Mock Invoke-AzRestMethod {
            $s = $global:HygieneState
            if ($Path -match '/automationAccounts/aa-lark-ops\?') { return New-ArmResponse $s.CanaryStatus @{ name = 'aa-lark-ops' } }
            if ($Path -match '/resourcegroups\?') { return New-ArmResponse 200 @{ value = @($s.Groups) } }
            if ($Path -match '/resources\?') { return New-ArmResponse 200 @{ value = @($s.Resources) } }
            if ($Path -match '/Microsoft\.Compute/disks\?') { return New-ArmResponse 200 @{ value = @($s.Disks) } }
            if ($Path -match '/Microsoft\.Network/publicIPAddresses\?') { return New-ArmResponse 200 @{ value = @($s.Ips) } }
            if ($Path -match '/Microsoft\.Consumption/budgets\?') { return New-ArmResponse 200 @{ value = @($s.Budgets) } }
            throw "unexpected call: $Path"
        }
    }

    It 'a tidy subscription: no findings (tag names are case-insensitive; rg-lark-app may be empty)' {
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -BeNullOrEmpty
        $r.Findings.Count | Should -Be 0
        $r.Summary | Should -Be 'LARK-SUMMARY check=hygiene findings=0 checked=2 groups=3 budgets=2'
    }
    It 'reports an unattached disk' {
        $global:HygieneState.Disks = @(@{ name = 'disk-old'; id = "/subscriptions/$(New-TestGuid 0)/resourceGroups/rg-lark-data/providers/Microsoft.Compute/disks/disk-old"; sku = @{ name = 'Standard_LRS' }; properties = @{ diskState = 'Unattached'; diskSizeGB = 32 } })
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=hygiene severity=medium resource=rg:rg-lark-data/disk-old detail=managed disk is Unattached (Standard_LRS, 32 GB); it keeps billing until deleted')
    }
    It 'does not report an attached disk' {
        $global:HygieneState.Disks = @(@{ name = 'disk-os'; id = '/x/resourceGroups/rg-lark-data/providers/Microsoft.Compute/disks/disk-os'; sku = @{ name = 'Premium_LRS' }; properties = @{ diskState = 'Attached'; diskSizeGB = 64 } })
        (Invoke-TestRunbook $script:runbook).Findings.Count | Should -Be 0
    }
    It 'reports a public IP attached to nothing, but not one in use' {
        $global:HygieneState.Ips = @(
            @{ name = 'pip-old'; id = '/x/resourceGroups/rg-lark-data/providers/Microsoft.Network/publicIPAddresses/pip-old'; sku = @{ name = 'Standard' }; properties = @{} }
            @{ name = 'pip-lb'; id = '/x/resourceGroups/rg-lark-data/providers/Microsoft.Network/publicIPAddresses/pip-lb'; sku = @{ name = 'Standard' }; properties = @{ ipConfiguration = @{ id = '/lb/frontend' } } }
            @{ name = 'pip-nat'; id = '/x/resourceGroups/rg-lark-data/providers/Microsoft.Network/publicIPAddresses/pip-nat'; sku = @{ name = 'Standard' }; properties = @{ natGateway = @{ id = '/nat' } } }
        )
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=hygiene severity=medium resource=rg:rg-lark-data/pip-old detail=public IP is not attached to anything (Standard); a Standard IP keeps billing until deleted')
    }
    It 'reports untagged resources once per group, listing at most 5 names' {
        $global:HygieneState.Resources += @(1..7 | ForEach-Object { New-HygieneResource 'rg-lark-data' 'Microsoft.Web/sites' "app-$_" $false })
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=hygiene severity=low resource=rg:rg-lark-data detail=no costCenter tag on 7 of 8 resources (app-1, app-2, app-3, app-4, app-5 and 2 more)')
    }
    It 'reports an untagged resource group' {
        $global:HygieneState.Groups[0].tags = $null
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=hygiene severity=low resource=rg:rg-lark-data detail=no costCenter tag on the group itself')
    }
    It 'reports an empty group that is not empty by design' {
        $global:HygieneState.Groups += @{ name = 'rg-old-lab'; tags = @{ costCenter = 'CC-1' } }
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=hygiene severity=low resource=rg:rg-old-lab detail=resource group has no resources; delete it if its project is finished')
    }
    It 'matches resources to groups case-insensitively' {
        $global:HygieneState.Resources += (New-HygieneResource 'RG-LARK-APP' 'Microsoft.Network/virtualNetworks' 'vnet-lark')
        $global:HygieneState.Groups += @{ name = 'rg-other'; tags = @{ costCenter = 'CC-1' } }
        $global:HygieneState.Resources += (New-HygieneResource 'Rg-Other' 'Microsoft.Storage/storageAccounts' 'stother')
        (Invoke-TestRunbook $script:runbook).Findings.Count | Should -Be 0
    }
    It 'reports a budget that watches only groups that no longer exist' {
        $global:HygieneState.Budgets += @{ name = 'budget-compute-hosting-lab'; properties = @{ filter = @{ dimensions = @{ name = 'ResourceGroupName'; operator = 'In'; values = @('rg-compute-lab') } } } }
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=hygiene severity=low resource=budget-compute-hosting-lab detail=budget watches only resource groups that no longer exist (rg-compute-lab); delete it if the project is finished')
    }
    It 'does not report a budget when some of its groups still exist (rg-lark-app-infra exists only during a session)' {
        (Invoke-TestRunbook $script:runbook).Lines -join "`n" | Should -Not -Match 'budget-larkspur-platform'
    }
    It 'reads resource group filters nested inside "and"' {
        $global:HygieneState.Budgets += @{ name = 'budget-nested'; properties = @{ filter = @{ and = @(@{ dimensions = @{ name = 'ResourceGroupName'; operator = 'In'; values = @('rg-gone') } }, @{ tags = @{ name = 'env' } }) } } }
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=hygiene severity=low resource=budget-nested detail=budget watches only resource groups that no longer exist (rg-gone); delete it if the project is finished')
    }
    It 'never prints an ID' {
        $global:HygieneState.Resources += @(1..2 | ForEach-Object { New-HygieneResource 'rg-lark-data' 'Microsoft.Web/sites' "app-$_" $false })
        ((Invoke-TestRunbook $script:runbook).Lines -join "`n") | Should -Not -Match '[0-9a-f]{8}-[0-9a-f]{4}-'
    }
    It 'fails (so the failed-job alert fires) when the identity has lost its read role (m7-01)' {
        $global:HygieneState.CanaryStatus = 403
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -Be 'check hygiene failed: the identity cannot read its own Automation account (HTTP 403): it has probably lost its Reader role, and list results would come back empty instead of failing (m7-01)'
        $r.Lines[-1] | Should -Be 'LARK-ERROR check=hygiene detail=the identity cannot read its own Automation account (HTTP 403): it has probably lost its Reader role, and list results would come back empty instead of failing (m7-01)'
        $r.Summary | Should -BeNullOrEmpty
    }
}
