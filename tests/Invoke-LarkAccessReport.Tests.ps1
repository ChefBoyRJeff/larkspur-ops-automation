# Tests for runbooks/Invoke-LarkAccessReport.ps1. MOCK: Azure and Microsoft Graph calls are replaced
# (see TestHelpers.ps1). m2-03 is the Azure evidence (31 assignments, matching a manual listing).
BeforeAll {
    . "$PSScriptRoot/TestHelpers.ps1"
    $script:runbook = "$PSScriptRoot/../runbooks/Invoke-LarkAccessReport.ps1"

    # Role definition IDs and principal IDs, built at run time.
    $global:AccessRoles = @{ Owner = New-TestGuid 201; Reader = New-TestGuid 202; Uaa = New-TestGuid 203; Custom = New-TestGuid 204 }
    $global:AccessPeople = @{ Jeff = New-TestGuid 301; Ops = New-TestGuid 302; Gone = New-TestGuid 303; App = New-TestGuid 304; Foreign = New-TestGuid 305 }

    function global:New-AccessAssignment([string]$Scope, [string]$Role, [string]$Principal, [string]$Type) {
        @{ properties = @{ scope = $Scope; roleDefinitionId = "/subscriptions/x/providers/Microsoft.Authorization/roleDefinitions/$Role"; principalId = $Principal; principalType = $Type; createdOn = '2026-11-01T12:00:00Z' } }
    }
    function global:New-AccessState {
        $sub = '/subscriptions/' + (New-TestGuid 0)
        @{
            Definitions = @(
                @{ name = $global:AccessRoles.Owner; properties = @{ roleName = 'Owner' } }
                @{ name = $global:AccessRoles.Reader; properties = @{ roleName = 'Reader' } }
                @{ name = $global:AccessRoles.Uaa; properties = @{ roleName = 'User Access Administrator' } }
            )
            Assignments = @(
                (New-AccessAssignment $sub $global:AccessRoles.Owner $global:AccessPeople.Jeff 'User')
                (New-AccessAssignment "$sub/resourceGroups/rg-lark-ops" $global:AccessRoles.Reader $global:AccessPeople.Ops 'Group')
                (New-AccessAssignment $sub $global:AccessRoles.Reader $global:AccessPeople.App 'ServicePrincipal')
            )
            Directory = @(
                @{ id = $global:AccessPeople.Jeff; displayName = 'Test User' }
                @{ id = $global:AccessPeople.Ops; displayName = 'lark-ops' }
                @{ id = $global:AccessPeople.App; displayName = 'aa-lark-ops' }
            )
            GraphFails = $false
            PageSize = 100
            CanaryStatus = 200
        }
    }
}
AfterAll {
    Remove-Item Function:\New-AccessAssignment, Function:\New-AccessState -ErrorAction SilentlyContinue
    Remove-Variable AccessRoles, AccessPeople, AccessState -Scope Global -ErrorAction SilentlyContinue
    Remove-TestStandIns
}

Describe 'Invoke-LarkAccessReport (mock)' {
    BeforeEach {
        $global:AccessState = New-AccessState
        Mock Invoke-AzRestMethod {
            $s = $global:AccessState
            if ($Path -match '/automationAccounts/aa-lark-ops\?') { return New-ArmResponse $s.CanaryStatus @{ name = 'aa-lark-ops' } }
            if ($Path -match '/providers/Microsoft\.Authorization/roleDefinitions\?') { return New-ArmResponse 200 @{ value = @($s.Definitions) } }
            if ($Path -match '/providers/Microsoft\.Authorization/roleDefinitions/') {
                if ($Path -like "*$($global:AccessRoles.Custom)*") { return New-ArmResponse 200 @{ properties = @{ roleName = 'Larkspur Custom' } } }
                return New-ArmResponse 404
            }
            $all = @($s.Assignments)
            if ($Path -match '/providers/Microsoft\.Authorization/roleAssignments\?') {
                $page = @($all | Select-Object -First $s.PageSize)
                $body = @{ value = $page }
                if ($all.Count -gt $s.PageSize) { $body.nextLink = 'https://management.azure.com/next-page' }
                return New-ArmResponse 200 $body
            }
            if ($Uri -eq 'https://management.azure.com/next-page') { return New-ArmResponse 200 @{ value = @($all | Select-Object -Skip $s.PageSize) } }
            throw "unexpected call: $Path$Uri"
        }
        Mock Get-AzAccessToken { [pscustomobject]@{ Token = 'test-token' } }
        Mock Invoke-RestMethod -ParameterFilter { $Uri -like '*/directoryObjects/getByIds' } {
            if ($global:AccessState.GraphFails) { throw 'Insufficient privileges to complete the operation.' }
            $ids = ($Body | ConvertFrom-Json).ids
            [pscustomobject]@{ value = @($global:AccessState.Directory | Where-Object { $ids -contains $_.id } | ForEach-Object { [pscustomobject]$_ }) }
        }
    }

    It 'reports Owner held by a user as high, and the direct user assignment as low' {
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -BeNullOrEmpty
        $r.Findings | Should -Be @(
            'LARK-FINDING check=access severity=high resource=subscription detail=Owner held by Test User (User)'
            'LARK-FINDING check=access severity=low resource=subscription detail=Owner assigned directly to Test User instead of through a group'
        )
        $r.Summary | Should -Be 'LARK-SUMMARY check=access findings=2 checked=3 directory=available'
    }
    It 'reports a deleted principal as medium, once' {
        $global:AccessState.Assignments += (New-AccessAssignment "/subscriptions/$(New-TestGuid 0)/resourceGroups/rg-lark-ops" $global:AccessRoles.Reader $global:AccessPeople.Gone 'Group')
        $r = Invoke-TestRunbook $script:runbook
        $r.Findings | Should -Contain 'LARK-FINDING check=access severity=medium resource=rg:rg-lark-ops detail=Reader assigned to a Group that no longer exists (created 11-01-2026)'
        $r.Summary | Should -Be 'LARK-SUMMARY check=access findings=3 checked=4 directory=available'
    }
    It 'reports a deleted user as medium only (not also as a direct user)' {
        $global:AccessState.Assignments += (New-AccessAssignment "/subscriptions/$(New-TestGuid 0)" $global:AccessRoles.Reader $global:AccessPeople.Gone 'User')
        $r = Invoke-TestRunbook $script:runbook
        @($r.Findings | Where-Object { $_ -like '*Reader*' }) | Should -Be @('LARK-FINDING check=access severity=medium resource=subscription detail=Reader assigned to a User that no longer exists (created 11-01-2026)')
    }
    It 'does not report a ForeignGroup as deleted' {
        $global:AccessState.Assignments += (New-AccessAssignment "/subscriptions/$(New-TestGuid 0)" $global:AccessRoles.Reader $global:AccessPeople.Foreign 'ForeignGroup')
        (Invoke-TestRunbook $script:runbook).Summary | Should -Be 'LARK-SUMMARY check=access findings=2 checked=4 directory=available'
    }
    It 'warns and keeps reporting Azure roles when the directory lookup fails' {
        $global:AccessState.GraphFails = $true
        $global:AccessState.Assignments += (New-AccessAssignment "/subscriptions/$(New-TestGuid 0)" $global:AccessRoles.Reader $global:AccessPeople.Gone 'Group')
        $r = Invoke-TestRunbook $script:runbook
        $r.Lines | Should -Contain 'LARK-WARN check=access detail=directory lookup failed, deleted principals not checked: Insufficient privileges to complete the operation.'
        $r.Findings | Should -Be @(
            'LARK-FINDING check=access severity=high resource=subscription detail=Owner held by a User'
            'LARK-FINDING check=access severity=low resource=subscription detail=Owner assigned directly to a user instead of through a group'
        )
        $r.Summary | Should -Be 'LARK-SUMMARY check=access findings=2 checked=4 directory=unavailable'
    }
    It 'labels root, management-group and resource scopes, and reads a custom role directly' {
        $global:AccessState.Assignments = @(
            (New-AccessAssignment '/' $global:AccessRoles.Uaa $global:AccessPeople.Ops 'Group')
            (New-AccessAssignment '/providers/Microsoft.Management/managementGroups/mg-test' $global:AccessRoles.Owner $global:AccessPeople.Ops 'Group')
            (New-AccessAssignment "/subscriptions/$(New-TestGuid 0)/resourceGroups/rg-lark-data/providers/Microsoft.KeyVault/vaults/kv-test" $global:AccessRoles.Custom $global:AccessPeople.App 'ServicePrincipal')
        )
        $r = Invoke-TestRunbook $script:runbook
        $r.Findings | Should -Be @(
            'LARK-FINDING check=access severity=high resource=root detail=User Access Administrator held by lark-ops (Group)'
            'LARK-FINDING check=access severity=high resource=management-group detail=Owner held by lark-ops (Group)'
        )
        $r.Summary | Should -Be 'LARK-SUMMARY check=access findings=2 checked=3 directory=available'
    }
    It 'follows nextLink pages of role assignments' {
        $global:AccessState.PageSize = 1
        (Invoke-TestRunbook $script:runbook).Summary | Should -Be 'LARK-SUMMARY check=access findings=2 checked=3 directory=available'
    }
    It 'never prints an ID' {
        $global:AccessState.Assignments += (New-AccessAssignment "/subscriptions/$(New-TestGuid 0)/resourceGroups/rg-x" $global:AccessRoles.Owner $global:AccessPeople.Gone 'ServicePrincipal')
        ((Invoke-TestRunbook $script:runbook).Lines -join "`n") | Should -Not -Match '[0-9a-f]{8}-[0-9a-f]{4}-'
    }
    It 'fails with a masked LARK-ERROR when role assignments cannot be listed' {
        Mock Invoke-AzRestMethod -ParameterFilter { $Path -match '/roleAssignments\?' } { New-ArmResponse 403 }
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -Be 'check access failed: GET /subscriptions/<id>/providers/Microsoft.Authorization/roleAssignments returned 403'
        $r.Lines[-1] | Should -Be 'LARK-ERROR check=access detail=GET /subscriptions/<id>/providers/Microsoft.Authorization/roleAssignments returned 403'
    }
    It 'fails (so the failed-job alert fires) when the identity has lost its read role (m7-01)' {
        $global:AccessState.CanaryStatus = 403
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -Be 'check access failed: the identity cannot read its own Automation account (HTTP 403): it has probably lost its Reader role, and list results would come back empty instead of failing (m7-01)'
        $r.Lines[-1] | Should -Be 'LARK-ERROR check=access detail=the identity cannot read its own Automation account (HTTP 403): it has probably lost its Reader role, and list results would come back empty instead of failing (m7-01)'
        $r.Summary | Should -BeNullOrEmpty
    }
    It 'fails when no role assignments are visible at all (a filtered list, m7-01)' {
        $global:AccessState.Assignments = @()
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -BeLike 'check access failed: no role assignments visible*'
        $r.Summary | Should -BeNullOrEmpty
    }
}
