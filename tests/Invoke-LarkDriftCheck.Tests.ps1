# Tests for runbooks/Invoke-LarkDriftCheck.ps1. MOCK: Azure calls are replaced (see TestHelpers.ps1).
# The same cases were checked by hand before M3's real session (m3-04 is the Azure evidence).
BeforeAll {
    . "$PSScriptRoot/TestHelpers.ps1"
    $script:runbook = "$PSScriptRoot/../runbooks/Invoke-LarkDriftCheck.ps1"
    $global:DriftApiCid = New-TestGuid 101
    $global:DriftMigCid = New-TestGuid 102

    function global:New-DriftApp([string]$Name, [string]$Identity, [System.Collections.IDictionary]$Env, $Min = 1) {
        $o = @{ name = $Name; properties = @{ template = @{ containers = @(@{ name = 'c'; env = @($Env.GetEnumerator() | ForEach-Object { @{ name = $_.Key; value = $_.Value } }) }) } } }
        if ($Identity) { $o.identity = @{ type = 'UserAssigned'; userAssignedIdentities = @{ "/subscriptions/x/resourcegroups/rg-lark-data/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$Identity" = @{} } } }
        if ($null -ne $Min) { $o.properties.template.scale = @{ minReplicas = $Min; maxReplicas = 1 } }
        $o
    }
    function global:New-DriftState {
        @{
            Rg   = $true
            Apps = @(New-DriftApp 'ca-lark-tracking-api' 'id-lark-tracking-api' ([ordered]@{ SQL_SERVER = 'x'; AZURE_CLIENT_ID = $global:DriftApiCid }))
            Jobs = @(
                (New-DriftApp 'job-lark-migrate' 'id-lark-migrator' ([ordered]@{ AZURE_CLIENT_ID = $global:DriftMigCid; APP_IDENTITY_NAME = 'id-lark-tracking-api'; APP_IDENTITY_CLIENT_ID = $global:DriftApiCid }) $null)
                (New-DriftApp 'job-lark-drill' 'id-lark-migrator' ([ordered]@{ AZURE_CLIENT_ID = $global:DriftMigCid }) $null)
                (New-DriftApp 'job-lark-dnscheck' $null ([ordered]@{}) $null)
            )
            IdentityStatus = 200
            CanaryStatus = 200
        }
    }
}
AfterAll {
    Remove-Item Function:\New-DriftApp, Function:\New-DriftState -ErrorAction SilentlyContinue
    Remove-Variable DriftApiCid, DriftMigCid, DriftState -Scope Global -ErrorAction SilentlyContinue
    Remove-TestStandIns
}

Describe 'Invoke-LarkDriftCheck (mock)' {
    BeforeEach {
        $global:DriftState = New-DriftState
        Mock Invoke-AzRestMethod {
            $s = $global:DriftState
            if ($Path -match '/automationAccounts/aa-lark-ops\?') { return New-ArmResponse $s.CanaryStatus @{ name = 'aa-lark-ops' } }
            if ($Path -match '/Microsoft\.App/(containerApps|jobs)\?') {
                if (-not $s.Rg) { return New-ArmResponse 404 @{ error = @{ code = 'ResourceGroupNotFound' } } }
                $list = if ($Matches[1] -eq 'containerApps') { $s.Apps } else { $s.Jobs }
                return New-ArmResponse 200 @{ value = @($list) }
            }
            if ($Path -match 'userAssignedIdentities/(id-lark-[a-z-]+)\?') {
                if ($s.IdentityStatus -ne 200) { return New-ArmResponse $s.IdentityStatus }
                $cid = @{ 'id-lark-tracking-api' = $global:DriftApiCid; 'id-lark-migrator' = $global:DriftMigCid }[$Matches[1]]
                return New-ArmResponse 200 @{ properties = @{ clientId = $cid } }
            }
            throw "unexpected call: $Path"
        }
    }

    It 'no session: rg-lark-app does not exist' {
        $global:DriftState.Rg = $false
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -BeNullOrEmpty
        $r.Summary | Should -Be 'LARK-SUMMARY check=drift findings=0 checked=0 session=none'
        $r.Findings.Count | Should -Be 0
    }
    It 'no session: rg-lark-app is empty' {
        $global:DriftState.Apps = @(); $global:DriftState.Jobs = @()
        (Invoke-TestRunbook $script:runbook).Summary | Should -Be 'LARK-SUMMARY check=drift findings=0 checked=0 session=none'
    }
    It 'clean deploy: no findings' {
        $r = Invoke-TestRunbook $script:runbook
        $r.Summary | Should -Be 'LARK-SUMMARY check=drift findings=0 checked=4 session=running'
        $r.Findings.Count | Should -Be 0
    }
    It 'INC-008: the API AZURE_CLIENT_ID belongs to the migrator' {
        $global:DriftState.Apps = @(New-DriftApp 'ca-lark-tracking-api' 'id-lark-tracking-api' ([ordered]@{ AZURE_CLIENT_ID = $global:DriftMigCid }))
        $r = Invoke-TestRunbook $script:runbook
        $r.Findings | Should -Be @('LARK-FINDING check=drift severity=high resource=ca-lark-tracking-api detail=AZURE_CLIENT_ID belongs to id-lark-migrator, expected id-lark-tracking-api')
        $r.Summary | Should -Be 'LARK-SUMMARY check=drift findings=1 checked=4 session=running'
    }
    It 'an unknown client ID is reported without printing it' {
        $global:DriftState.Apps = @(New-DriftApp 'ca-lark-tracking-api' 'id-lark-tracking-api' ([ordered]@{ AZURE_CLIENT_ID = (New-TestGuid 999) }))
        $r = Invoke-TestRunbook $script:runbook
        $r.Findings | Should -Be @('LARK-FINDING check=drift severity=high resource=ca-lark-tracking-api detail=AZURE_CLIENT_ID belongs to an unknown client ID, expected id-lark-tracking-api')
        ($r.Lines -join "`n") | Should -Not -Match '[0-9a-f]{8}-[0-9a-f]{4}-'
    }
    It 'INC-010: minReplicas 0' {
        $global:DriftState.Apps = @(New-DriftApp 'ca-lark-tracking-api' 'id-lark-tracking-api' ([ordered]@{ AZURE_CLIENT_ID = $global:DriftApiCid }) 0)
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=drift severity=medium resource=ca-lark-tracking-api detail=minReplicas is 0, expected 1')
    }
    It 'INC-010: a keep-warm job is present' {
        $global:DriftState.Jobs += (New-DriftApp 'job-lark-keepwarm' $null ([ordered]@{}) $null)
        $r = Invoke-TestRunbook $script:runbook
        $r.Findings | Should -Be @('LARK-FINDING check=drift severity=medium resource=job-lark-keepwarm detail=keep-warm job present; it keeps the free SQL database from pausing (INC-010)')
        $r.Summary | Should -Be 'LARK-SUMMARY check=drift findings=1 checked=5 session=running'
    }
    It 'an app the template does not define' {
        $global:DriftState.Apps += (New-DriftApp 'ca-demo' $null ([ordered]@{}))
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=drift severity=low resource=ca-demo detail=containerApp not defined by the platform template')
    }
    It 'partial deploy: the drill job is missing' {
        $global:DriftState.Jobs = @($global:DriftState.Jobs | Where-Object { $_.name -ne 'job-lark-drill' })
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=drift severity=medium resource=job-lark-drill detail=expected job is missing during a session (partial deploy?)')
    }
    It 'the wrong identity is attached to the migrate job' {
        $global:DriftState.Jobs[0] = New-DriftApp 'job-lark-migrate' 'id-lark-tracking-api' ([ordered]@{ AZURE_CLIENT_ID = $global:DriftMigCid; APP_IDENTITY_CLIENT_ID = $global:DriftApiCid }) $null
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=drift severity=high resource=job-lark-migrate detail=user-assigned identity is id-lark-tracking-api, expected id-lark-migrator')
    }
    It 'fails (so the failed-job alert fires) when an identity cannot be read' {
        $global:DriftState.IdentityStatus = 403
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -BeLike "check drift failed: can't read identity id-lark-tracking-api: GET /subscriptions/<id>/*/id-lark-tracking-api returned 403"
        $r.Lines[-1] | Should -BeLike 'LARK-ERROR check=drift detail=*returned 403'
        $r.Summary | Should -BeNullOrEmpty
    }
    It 'fails (so the failed-job alert fires) when the identity has lost its read role (m7-01)' {
        $global:DriftState.CanaryStatus = 403
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -Be 'check drift failed: the identity cannot read its own Automation account (HTTP 403): it has probably lost its Reader role, and list results would come back empty instead of failing (m7-01)'
        $r.Lines[-1] | Should -Be 'LARK-ERROR check=drift detail=the identity cannot read its own Automation account (HTTP 403): it has probably lost its Reader role, and list results would come back empty instead of failing (m7-01)'
        $r.Summary | Should -BeNullOrEmpty
    }
}
