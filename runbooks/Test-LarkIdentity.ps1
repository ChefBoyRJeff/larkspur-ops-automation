# Test-LarkIdentity: M1 hello world for aa-lark-ops.
# Signs in with the system-assigned managed identity, proves read access, and proves a write is refused.
$ErrorActionPreference = 'Stop'

Connect-AzAccount -Identity | Out-Null
$ctx = Get-AzContext
"LARK-HELLO signed in; account type: $($ctx.Account.Type)"

$rgs = @(Get-AzResourceGroup | Sort-Object ResourceGroupName)
"LARK-HELLO resource groups visible: $($rgs.Count)"
foreach ($rg in $rgs) { "LARK-HELLO rg: $($rg.ResourceGroupName)" }

# Negative test: Reader must not be able to create anything.
try {
    New-AzResourceGroup -Name 'rg-lark-ops-write-test' -Location 'eastus' -ErrorAction Stop | Out-Null
    'LARK-HELLO UNEXPECTED: the write succeeded. Delete rg-lark-ops-write-test and check the identity''s roles.'
} catch {
    if ($_.Exception.Message -match 'AuthorizationFailed|does not have authorization') {
        'LARK-HELLO write refused as expected (AuthorizationFailed): least privilege holds'
    } else {
        "LARK-HELLO write failed for another reason: $($_.Exception.Message)"
    }
}