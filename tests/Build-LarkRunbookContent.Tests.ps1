# Tests for scripts/Build-LarkRunbookContent.ps1: what gets published for every runbook. No Azure calls.
BeforeDiscovery {
    $loadLine = '. "$PSScriptRoot/shared/LarkOps.ps1"'
    $script:runbooks = foreach ($f in Get-ChildItem "$PSScriptRoot/../runbooks" -Filter *.ps1 -File) {
        @{ Name = $f.BaseName; UsesShared = @(Get-Content $f.FullName | Where-Object { $_.Trim() -eq $loadLine }).Count -eq 1 }
    }
}
BeforeAll {
    $script:build = "$PSScriptRoot/../scripts/Build-LarkRunbookContent.ps1"
    $script:loadLine = '. "$PSScriptRoot/shared/LarkOps.ps1"'
}

Describe 'built runbook <Name>' -ForEach $runbooks {
    BeforeAll {
        $script:source = [IO.File]::ReadAllText("$PSScriptRoot/../runbooks/$Name.ps1")
        $script:text = & $script:build -Name $Name
    }
    It 'parses as PowerShell' {
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
    }
    It 'holds no GUID or email address' {
        $text | Should -Not -Match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
        $text | Should -Not -Match '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
    }
    It 'no longer loads the shared helpers from a file' {
        @($text -split "`n" | Where-Object { $_.Trim() -eq $loadLine }).Count | Should -Be 0
    }
    It 'contains the shared helpers exactly once if, and only if, the source loads them' {
        $defs = ([regex]::Matches($text, '(?m)^function Invoke-LarkCheck\b')).Count
        $defs | Should -Be $(if ($UsesShared) { 1 } else { 0 })
    }
    It 'leaves a runbook without the shared helpers unchanged (apart from line endings)' {
        if ($UsesShared) { Set-ItResult -Skipped -Because 'this runbook uses the shared helpers'; return }
        $text | Should -BeExactly ($source -replace "`r`n", "`n")
    }
}

Describe 'Build-LarkRunbookContent errors' {
    It 'rejects a missing runbook' {
        { & $build -Name 'Not-ARunbook' } | Should -Throw 'no runbook file: runbooks/Not-ARunbook.ps1'
    }
}
