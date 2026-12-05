# Shared by the Pester tests. Every Azure call is replaced: these tests never sign in, never reach Azure and cost
# nothing. Results are MOCK results, not Azure evidence.
#
# Stand-ins for the Az cmdlets the runbooks call. A function wins over an installed Az cmdlet of the same name, so the
# tests behave the same with or without the Az modules installed; each test then replaces them with Pester's Mock.
function global:Connect-AzAccount { param([switch]$Identity) }
function global:Get-AzContext { [pscustomobject]@{ Subscription = [pscustomobject]@{ Id = (New-TestGuid 0) } } }
function global:Invoke-AzRestMethod { param($Method, $Path, $Uri, $Payload) throw "Invoke-AzRestMethod was not mocked for $Path$Uri" }
function global:Get-AzAccessToken { param($ResourceUrl) throw 'Get-AzAccessToken was not mocked' }

# A synthetic GUID built at run time (so no file in the repository holds a literal one), e.g. New-TestGuid 7.
function global:New-TestGuid([int]$N) { '{0:x8}-0000-4000-8000-000000000000' -f $N }

# An Invoke-AzRestMethod-style response.
function global:New-ArmResponse([int]$Status = 200, $Body = $null) {
    $content = if ($null -ne $Body) { $Body | ConvertTo-Json -Depth 30 } else { '{}' }
    [pscustomobject]@{ StatusCode = $Status; Content = $content }
}

function global:Remove-TestStandIns {
    foreach ($f in 'Connect-AzAccount', 'Get-AzContext', 'Invoke-AzRestMethod', 'Get-AzAccessToken', 'New-TestGuid', 'New-ArmResponse', 'Remove-TestStandIns') {
        Remove-Item "Function:\$f" -ErrorAction SilentlyContinue
    }
}

# Runs a runbook (with optional job parameters) and returns its output lines plus the error message if it failed.
function global:Invoke-TestRunbook([string]$Path, [hashtable]$Parameters = @{}) {
    $lines = [Collections.Generic.List[string]]::new()
    $err = $null
    try { & $Path @Parameters | ForEach-Object { $lines.Add([string]$_) } } catch { $err = $_.Exception.Message }
    [pscustomobject]@{ Lines = $lines; Error = $err; Summary = @($lines | Where-Object { $_ -like 'LARK-SUMMARY*' }) -join ''; Findings = @($lines | Where-Object { $_ -like 'LARK-FINDING*' }) }
}
