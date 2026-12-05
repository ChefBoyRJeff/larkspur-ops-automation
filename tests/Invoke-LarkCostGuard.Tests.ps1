# Tests for runbooks/Invoke-LarkCostGuard.ps1. MOCK: Azure calls are replaced (see TestHelpers.ps1).
BeforeAll {
    . "$PSScriptRoot/TestHelpers.ps1"
    $script:runbook = "$PSScriptRoot/../runbooks/Invoke-LarkCostGuard.ps1"

    function global:New-CostState {
        @{
            Servers  = @(@{ name = 'sql-lark-test'; id = "/subscriptions/$(New-TestGuid 0)/resourceGroups/rg-lark-data/providers/Microsoft.Sql/servers/sql-lark-test" })
            Db       = @{ status = 'Paused'; pausedDate = '2026-12-05T04:18:53Z' }
            DbFound  = $true
            Daily    = @(99418)          # free_amount_remaining, daily minimum, oldest first
            Recent   = @()               # free_amount_consumed, 15-minute maximum, oldest first
            CanaryStatus = 200
            Budgets  = @(
                @{ name = 'budget-larkspur-platform'; properties = @{ amount = 5; currentSpend = @{ amount = 0.10752688172043; unit = 'USD' } } }
                @{ name = 'budget-larkspur-ops'; properties = @{ amount = 5; currentSpend = @{ amount = 0; unit = 'USD' } } }
                @{ name = 'budget-az104-lab'; properties = @{ amount = 10; currentSpend = @{ amount = 9.5; unit = 'USD' } } }
            )
        }
    }
    function global:New-MetricBody([string]$Metric, [string]$Aggregation, [double[]]$Values) {
        $t = [datetime]::UtcNow.AddHours(-2)
        $i = 0
        $data = @(foreach ($v in $Values) { @{ timeStamp = $t.AddMinutes(15 * $i++).ToString('yyyy-MM-ddTHH:mm:ssZ'); $Aggregation = $v } })
        @{ value = @(@{ name = @{ value = $Metric }; timeseries = @(@{ data = $data }) }) }
    }
}
AfterAll {
    Remove-Item Function:\New-CostState, Function:\New-MetricBody -ErrorAction SilentlyContinue
    Remove-Variable CostState -Scope Global -ErrorAction SilentlyContinue
    Remove-TestStandIns
}

Describe 'Invoke-LarkCostGuard (mock)' {
    BeforeEach {
        $global:CostState = New-CostState
        Mock Invoke-AzRestMethod {
            $s = $global:CostState
            if ($Path -match '/automationAccounts/aa-lark-ops\?') { return New-ArmResponse $s.CanaryStatus @{ name = 'aa-lark-ops' } }
            if ($Path -match '/providers/Microsoft\.Sql/servers\?') { return New-ArmResponse 200 @{ value = @($s.Servers) } }
            if ($Path -match '/databases/sqldb-lark-tracking\?') {
                if (-not $s.DbFound) { return New-ArmResponse 404 }
                return New-ArmResponse 200 @{ id = "$($s.Servers[0].id)/databases/sqldb-lark-tracking"; properties = $s.Db }
            }
            if ($Path -match 'metricnames=free_amount_remaining') { return New-ArmResponse 200 (New-MetricBody 'free_amount_remaining' 'minimum' $s.Daily) }
            if ($Path -match 'metricnames=free_amount_consumed') { return New-ArmResponse 200 (New-MetricBody 'free_amount_consumed' 'maximum' $s.Recent) }
            if ($Path -match '/providers/Microsoft\.Consumption/budgets\?') { return New-ArmResponse 200 @{ value = @($s.Budgets) } }
            throw "unexpected call: $Path"
        }
    }

    It 'paused database, plenty of allowance, low spend: no findings' {
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -BeNullOrEmpty
        $r.Findings.Count | Should -Be 0
        $r.Summary | Should -Be 'LARK-SUMMARY check=cost findings=0 checked=3 database=Paused free_remaining=99418 burn_2h=0'
    }
    It 'ignores budgets that are not Larkspur budgets' {
        # budget-az104-lab is at 95 percent but is not budget-lark*
        (Invoke-TestRunbook $script:runbook).Lines -join "`n" | Should -Not -Match 'budget-az104-lab'
    }
    It 'reports a Larkspur budget at or above the threshold' {
        $global:CostState.Budgets[1].properties.currentSpend.amount = 3
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=cost severity=medium resource=budget-larkspur-ops detail=spend 3.00 of 5.00 USD (60%, threshold 50%; spend lags use by about a day)')
    }
    It 'reports a budget over 100 percent as high' {
        $global:CostState.Budgets[0].properties.currentSpend.amount = 5.5
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=cost severity=high resource=budget-larkspur-platform detail=spend 5.50 of 5.00 USD (110%): over budget (spend lags use by about a day)')
    }
    It 'triggers on a deliberately low budget threshold (the M4 acceptance test)' {
        $r = Invoke-TestRunbook $script:runbook -Parameters @{ BudgetPercentThreshold = '1' }
        $r.Findings | Should -Be @('LARK-FINDING check=cost severity=medium resource=budget-larkspur-platform detail=spend 0.11 of 5.00 USD (2%, threshold 1%; spend lags use by about a day)')
    }
    It 'reports the database Online for longer than the threshold' {
        $global:CostState.Db = @{ status = 'Online'; resumedDate = [datetime]::UtcNow.AddHours(-3).ToString('yyyy-MM-ddTHH:mm:ssZ') }
        $r = Invoke-TestRunbook $script:runbook
        $r.Findings | Should -HaveCount 1
        $r.Findings[0] | Should -BeLike 'LARK-FINDING check=cost severity=medium resource=sqldb-lark-tracking detail=Online for 3.0 h (more than 2 h)*'
    }
    It 'does not report a database that resumed recently' {
        $global:CostState.Db = @{ status = 'Online'; resumedDate = [datetime]::UtcNow.AddMinutes(-20).ToString('yyyy-MM-ddTHH:mm:ssZ') }
        (Invoke-TestRunbook $script:runbook).Findings.Count | Should -Be 0
    }
    It 'warns when the database is Online without a resumedDate' {
        $global:CostState.Db = @{ status = 'Online' }
        (Invoke-TestRunbook $script:runbook).Lines | Should -Contain 'LARK-WARN check=cost detail=database is Online but reports no resumedDate; online time not checked'
    }
    It 'reports a high burn rate over the last 2 hours' {
        $global:CostState.Recent = @(1000, 2000, 3000, 4600)
        $r = Invoke-TestRunbook $script:runbook
        $r.Findings | Should -Be @('LARK-FINDING check=cost severity=medium resource=sqldb-lark-tracking detail=3600 free vCore-seconds used in the last 2 hours (more than 3000); at this rate the month''s allowance drains early (INC-010)')
        $r.Summary | Should -BeLike '*burn_2h=3600'
    }
    It 'handles the counter restarting on the 1st of the month' {
        $global:CostState.Recent = @(99000, 120)
        (Invoke-TestRunbook $script:runbook).Summary | Should -BeLike '*burn_2h=120'
    }
    It 'reports a low free allowance as high' {
        $global:CostState.Daily = @(40000, 12000, 9500)
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=cost severity=high resource=sqldb-lark-tracking detail=free allowance down to 9500 vCore-seconds this month (below 10000); at 0 the database pauses until next month')
    }
    It 'reports unknown allowance when there are no data points (idle all month)' {
        $global:CostState.Daily = @()
        (Invoke-TestRunbook $script:runbook).Summary | Should -Be 'LARK-SUMMARY check=cost findings=0 checked=3 database=Paused free_remaining=unknown burn_2h=0'
    }
    It 'reports a missing database' {
        $global:CostState.DbFound = $false
        $r = Invoke-TestRunbook $script:runbook
        $r.Findings | Should -Be @('LARK-FINDING check=cost severity=medium resource=sqldb-lark-tracking detail=the free database was not found in rg-lark-data (1 SQL server(s) there); the cost guard cannot check it')
        $r.Summary | Should -BeLike '*database=not-found*'
    }
    It 'rejects a threshold that is not a number, and fails the job' {
        $r = Invoke-TestRunbook $script:runbook -Parameters @{ OnlineHoursThreshold = 'two' }
        $r.Error | Should -Be "check cost failed: parameter OnlineHoursThreshold must be a number of 0 or more (got 'two')"
    }
    It 'never prints an ID' {
        $global:CostState.Db = @{ status = 'Online'; resumedDate = [datetime]::UtcNow.AddHours(-5).ToString('yyyy-MM-ddTHH:mm:ssZ') }
        ((Invoke-TestRunbook $script:runbook).Lines -join "`n") | Should -Not -Match '[0-9a-f]{8}-[0-9a-f]{4}-'
    }
    It 'fails (so the failed-job alert fires) when the identity has lost its read role (m7-01)' {
        $global:CostState.CanaryStatus = 403
        $r = Invoke-TestRunbook $script:runbook
        $r.Error | Should -Be 'check cost failed: the identity cannot read its own Automation account (HTTP 403): it has probably lost its Reader role, and list results would come back empty instead of failing (m7-01)'
        $r.Lines[-1] | Should -Be 'LARK-ERROR check=cost detail=the identity cannot read its own Automation account (HTTP 403): it has probably lost its Reader role, and list results would come back empty instead of failing (m7-01)'
        $r.Summary | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-LarkCostGuard SQL server lookup (mock)' {
    BeforeEach {
        $global:CostState = New-CostState
        Mock Invoke-AzRestMethod {
            $s = $global:CostState
            if ($Path -match '/automationAccounts/aa-lark-ops\?') { return New-ArmResponse $s.CanaryStatus @{ name = 'aa-lark-ops' } }
            if ($Path -match '/providers/Microsoft\.Sql/servers\?') { return New-ArmResponse 200 @{ value = @($s.Servers) } }
            if ($Path -match '/providers/Microsoft\.Consumption/budgets\?') { return New-ArmResponse 200 @{ value = @($s.Budgets) } }
            throw "unexpected call: $Path"
        }
    }
    It 'reports the database missing when rg-lark-data has no SQL server' {
        $global:CostState.Servers = @()
        (Invoke-TestRunbook $script:runbook).Findings | Should -Be @('LARK-FINDING check=cost severity=medium resource=sqldb-lark-tracking detail=the free database was not found in rg-lark-data (0 SQL server(s) there); the cost guard cannot check it')
    }
}
