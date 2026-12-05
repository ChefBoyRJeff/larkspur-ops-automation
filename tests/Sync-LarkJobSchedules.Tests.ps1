# Tests for scripts/Sync-LarkJobSchedules.ps1. MOCK: the Azure CLI (az) is replaced by a function that keeps job links
# in memory and records every call. Not Azure evidence (m4-m5-02 is).
BeforeAll {
    $script:sync = "$PSScriptRoot/../scripts/Sync-LarkJobSchedules.ps1"
    function global:New-SyncLink([string]$Runbook, [string]$Schedule) {
        @{ properties = @{ jobScheduleId = [guid]::NewGuid().ToString(); runbook = @{ name = $Runbook }; schedule = @{ name = $Schedule } } }
    }
    # Stand-in for az rest: GET/PUT/DELETE job links and GET schedules, against $global:SyncState.
    function global:az {
        $a = @($args | ForEach-Object { $_ })
        $method = $a[$a.IndexOf('--method') + 1]; $url = $a[$a.IndexOf('--url') + 1]
        $global:SyncCalls.Add("$method $url")
        $global:LASTEXITCODE = 0
        $s = $global:SyncState
        if ($method -eq 'get' -and $url -match '/jobSchedules\?') { return (@{ value = @($s.Links) } | ConvertTo-Json -Depth 10) }
        if ($method -eq 'get' -and $url -match '/schedules\?') { return (@{ value = @($s.Schedules | ForEach-Object { @{ name = $_ } }) } | ConvertTo-Json -Depth 5) }
        if ($method -eq 'put' -and $url -match '/jobSchedules/([0-9a-f-]{36})\?') {
            $id = $Matches[1]
            $body = Get-Content ($a[$a.IndexOf('--body') + 1].TrimStart('@')) -Raw | ConvertFrom-Json
            $s.Links += @{ properties = @{ jobScheduleId = $id; runbook = @{ name = $body.properties.runbook.name }; schedule = @{ name = $body.properties.schedule.name } } }
            return '{}'
        }
        if ($method -eq 'delete' -and $url -match '/jobSchedules/([0-9a-f-]{36})\?') {
            $id = $Matches[1]
            $s.Links = @($s.Links | Where-Object { $_.properties.jobScheduleId -ne $id })
            return ''
        }
        $global:LASTEXITCODE = 1
        "unexpected az call: $($a -join ' ')"
    }
    function global:Get-SyncLinkCount([string]$Runbook, [string]$Schedule) {
        @($global:SyncState.Links | Where-Object { $_.properties.runbook.name -eq $Runbook -and $_.properties.schedule.name -eq $Schedule }).Count
    }
}
AfterAll {
    Remove-Item Function:\az, Function:\New-SyncLink, Function:\Get-SyncLinkCount -ErrorAction SilentlyContinue
    Remove-Variable SyncState, SyncCalls -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Sync-LarkJobSchedules (mock az)' {
    BeforeEach {
        $global:SyncCalls = [Collections.Generic.List[string]]::new()
        $global:SyncState = @{
            Schedules = @('sch-lark-weekly-access', 'sch-lark-drift-4h', 'sch-lark-cost-daily', 'sch-lark-weekly-hygiene')
            Links     = @(
                (New-SyncLink 'Invoke-LarkAccessReport' 'sch-lark-weekly-access')
                (New-SyncLink 'Invoke-LarkDriftCheck' 'sch-lark-drift-4h')
            )
        }
    }

    It 'creates the missing links and leaves existing ones alone' {
        $out = & $script:sync
        foreach ($p in @(@('Invoke-LarkAccessReport', 'sch-lark-weekly-access'), @('Invoke-LarkDriftCheck', 'sch-lark-drift-4h'), @('Invoke-LarkCostGuard', 'sch-lark-cost-daily'), @('Invoke-LarkHygieneReport', 'sch-lark-weekly-hygiene'))) {
            Get-SyncLinkCount $p[0] $p[1] | Should -Be 1
        }
        @($global:SyncCalls | Where-Object { $_ -like 'put *' }).Count | Should -Be 2
        @($global:SyncCalls | Where-Object { $_ -like 'delete *' }).Count | Should -Be 0
        ($out -join "`n") | Should -Match 'Invoke-LarkCostGuard <-> sch-lark-cost-daily created'
    }
    It 'is idempotent: a second run changes nothing' {
        & $script:sync | Out-Null
        $global:SyncCalls.Clear()
        & $script:sync | Out-Null
        @($global:SyncCalls | Where-Object { $_ -notlike 'get *' }).Count | Should -Be 0
    }
    It 'removes duplicate links so a runbook runs once per schedule' {
        $global:SyncState.Links += (New-SyncLink 'Invoke-LarkDriftCheck' 'sch-lark-drift-4h')
        $global:SyncState.Links += (New-SyncLink 'Invoke-LarkDriftCheck' 'sch-lark-drift-4h')
        $out = & $script:sync -Name Invoke-LarkDriftCheck
        Get-SyncLinkCount 'Invoke-LarkDriftCheck' 'sch-lark-drift-4h' | Should -Be 1
        ($out -join "`n") | Should -Match 'was linked 3 times; removed 2 extra link\(s\)'
    }
    It 'waits for a schedule that is not deployed yet, without failing' {
        $global:SyncState.Schedules = @('sch-lark-weekly-access', 'sch-lark-drift-4h')
        $out = & $script:sync -Name Invoke-LarkCostGuard
        Get-SyncLinkCount 'Invoke-LarkCostGuard' 'sch-lark-cost-daily' | Should -Be 0
        ($out -join "`n") | Should -Match 'WARNING schedule sch-lark-cost-daily is not deployed yet'
    }
    It 'reports a link the data file does not list and leaves it' {
        $global:SyncState.Links += (New-SyncLink 'Invoke-LarkDriftCheck' 'sch-lark-weekly-access')
        $out = & $script:sync -Name Invoke-LarkDriftCheck
        Get-SyncLinkCount 'Invoke-LarkDriftCheck' 'sch-lark-weekly-access' | Should -Be 1
        ($out -join "`n") | Should -Match 'NOTE Invoke-LarkDriftCheck <-> sch-lark-weekly-access is not in infra/job-schedules.psd1; left unchanged'
    }
    It 'does nothing for a runbook with no schedule' {
        $out = & $script:sync -Name Test-LarkIdentity
        $global:SyncCalls.Count | Should -Be 0
        ($out -join "`n") | Should -Match 'Test-LarkIdentity has no schedule'
    }
    It 'every runbook in the data file exists in runbooks/' {
        $map = Import-PowerShellDataFile "$PSScriptRoot/../infra/job-schedules.psd1"
        foreach ($rb in $map.Keys) { Test-Path "$PSScriptRoot/../runbooks/$rb.ps1" | Should -BeTrue -Because "$rb is listed in infra/job-schedules.psd1" }
    }
    It 'every schedule in the data file is declared in infra/modules/automation.bicep' {
        $map = Import-PowerShellDataFile "$PSScriptRoot/../infra/job-schedules.psd1"
        $bicep = Get-Content "$PSScriptRoot/../infra/modules/automation.bicep" -Raw
        foreach ($sch in @($map.Values | ForEach-Object { $_ })) { $bicep | Should -Match "name: '$sch'" -Because "$sch is listed in infra/job-schedules.psd1" }
    }
}
