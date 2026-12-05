# Unit tests for runbooks/shared/LarkOps.ps1. MOCK: Azure calls are replaced (see TestHelpers.ps1).
BeforeAll {
    . "$PSScriptRoot/TestHelpers.ps1"
    . "$PSScriptRoot/../runbooks/shared/LarkOps.ps1"
}
AfterAll { Remove-TestStandIns }

Describe 'Protect-LarkText' {
    It 'masks a GUID' {
        Protect-LarkText "/subscriptions/$(New-TestGuid 5)/resourceGroups/x" | Should -Be '/subscriptions/<id>/resourceGroups/x'
    }
    It 'joins lines so output stays one line' {
        Protect-LarkText "first`r`nsecond`nthird" | Should -Be 'first second third'
    }
    It 'returns an empty string for null' {
        Protect-LarkText $null | Should -Be ''
    }
}

Describe 'ConvertTo-LarkUtc' {
    It 'parses an ISO 8601 string with Z as UTC' {
        $d = ConvertTo-LarkUtc '2026-12-05T04:18:53Z'
        $d.Kind | Should -Be 'Utc'
        $d.ToString('yyyy-MM-dd HH:mm:ss') | Should -Be '2026-12-05 04:18:53'
    }
    It 'converts an offset to UTC' {
        (ConvertTo-LarkUtc '2026-12-05T07:00:00-05:00').ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-12-05 12:00'
    }
    It 'keeps a DateTime that ConvertFrom-Json already produced' {
        $d = ('{ "t": "2026-12-05T04:18:53Z" }' | ConvertFrom-Json).t
        (ConvertTo-LarkUtc $d).ToString('yyyy-MM-dd HH:mm:ss') | Should -Be '2026-12-05 04:18:53'
    }
    It 'returns null for no value' {
        ConvertTo-LarkUtc $null | Should -BeNullOrEmpty
        ConvertTo-LarkUtc '' | Should -BeNullOrEmpty
    }
}

Describe 'report lines' {
    It 'writes a finding and counts it in the summary' {
        $r = Initialize-LarkReport -Check demo
        $line = Write-LarkFinding -Report $r -Severity high -Resource 'rg:x' -Detail "owner $(New-TestGuid 9)"
        $line | Should -Be 'LARK-FINDING check=demo severity=high resource=rg:x detail=owner <id>'
        Write-LarkSummary -Report $r -Checked 3 -Extra ([ordered]@{ session = 'none'; mode = 'test' }) |
            Should -Be 'LARK-SUMMARY check=demo findings=1 checked=3 session=none mode=test'
    }
    It 'rejects an unknown severity' {
        $r = Initialize-LarkReport -Check demo
        { Write-LarkFinding -Report $r -Severity critical -Resource x -Detail y } | Should -Throw
    }
    It 'rejects a check name that would break the line format' {
        { Initialize-LarkReport -Check 'Bad Name' } | Should -Throw
    }
    It 'writes a warning without counting it as a finding' {
        $r = Initialize-LarkReport -Check demo
        Write-LarkWarning -Report $r -Detail 'lookup failed' | Should -Be 'LARK-WARN check=demo detail=lookup failed'
        $r.Findings.Count | Should -Be 0
    }
}

Describe 'Get-LarkArmList' {
    It 'follows nextLink pages' {
        Mock Invoke-AzRestMethod -ParameterFilter { $Path } { New-ArmResponse 200 @{ value = @(@{ name = 'a' }); nextLink = 'https://next/page2' } }
        Mock Invoke-AzRestMethod -ParameterFilter { $Uri -eq 'https://next/page2' } { New-ArmResponse 200 @{ value = @(@{ name = 'b' }, @{ name = 'c' }) } }
        $list = Get-LarkArmList -Path '/x?api-version=1'
        @($list).Count | Should -Be 3
        ($list | ForEach-Object name) -join ',' | Should -Be 'a,b,c'
    }
    It 'returns an empty list for a 404 with -AllowNotFound' {
        Mock Invoke-AzRestMethod { New-ArmResponse 404 }
        # The list comes back as one object (callers can tell an empty list from no output), so count its items.
        $list = Get-LarkArmList -Path '/x' -AllowNotFound
        $list.Count | Should -Be 0
    }
    It 'throws on a 404 without -AllowNotFound, with the ID masked' {
        Mock Invoke-AzRestMethod { New-ArmResponse 404 }
        { Get-LarkArmList -Path "/subscriptions/$(New-TestGuid 1)/x?api-version=1" } | Should -Throw 'GET /subscriptions/<id>/x returned 404'
    }
}

Describe 'Get-LarkArmObject' {
    It 'returns the object' {
        Mock Invoke-AzRestMethod { New-ArmResponse 200 @{ name = 'one' } }
        (Get-LarkArmObject -Path '/x').name | Should -Be 'one'
    }
    It 'returns null for a 404 with -AllowNotFound' {
        Mock Invoke-AzRestMethod { New-ArmResponse 404 }
        Get-LarkArmObject -Path '/x' -AllowNotFound | Should -BeNullOrEmpty
    }
    It 'throws on a 403' {
        Mock Invoke-AzRestMethod { New-ArmResponse 403 }
        { Get-LarkArmObject -Path '/x' } | Should -Throw 'GET /x returned 403'
    }
}

Describe 'Invoke-LarkCheck' {
    It 'passes a report to the body and returns its output' {
        $out = Invoke-LarkCheck -Check demo -Body { param($Report) Write-LarkSummary -Report $Report -Checked 0 }
        $out | Should -Be 'LARK-SUMMARY check=demo findings=0 checked=0'
    }
    It 'writes a masked LARK-ERROR line and fails with a masked message' {
        $lines = [Collections.Generic.List[string]]::new()
        $err = $null
        try {
            Invoke-LarkCheck -Check demo -Body { 'first line'; throw "denied on /subscriptions/$(New-TestGuid 2)" } | ForEach-Object { $lines.Add($_) }
        } catch { $err = $_.Exception.Message }
        $lines | Should -Be @('first line', 'LARK-ERROR check=demo detail=denied on /subscriptions/<id>')
        $err | Should -Be 'check demo failed: denied on /subscriptions/<id>'
    }
}
