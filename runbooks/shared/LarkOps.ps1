# LarkOps: helpers shared by the larkspur-ops-automation runbooks (M6).
#
# A runbook loads this file with exactly this line:
#     . "$PSScriptRoot/shared/LarkOps.ps1"
# That works when the tests run a runbook from the repository. Before publishing, scripts/Build-LarkRunbookContent.ps1
# replaces the line with this file's text, because an Automation runtime environment can only add a module from a
# package in a storage account. This file is published inside every runbook that uses it: no IDs, emails or secrets.
#
# Output format (one line each, written to the job's Output stream):
#   LARK-FINDING check=<name> severity=<low|medium|high> resource=<name> detail=<text>
#   LARK-WARN    check=<name> detail=<text>
#   LARK-ERROR   check=<name> detail=<text>      (then the job fails)
#   LARK-SUMMARY check=<name> findings=<n> checked=<n> [<key>=<value> ...]

function Protect-LarkText {
    # Masks GUIDs as <id> and joins lines, so no output line carries an ID or breaks the one-line format.
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if (-not $Text) { return '' }
    ($Text -replace '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}', '<id>') -replace '\s*[\r\n]+\s*', ' '
}

function Get-LarkArmList {
    # GET an ARM collection and follow its nextLink pages. With -AllowNotFound, a 404 (for example a resource group
    # that doesn't exist) returns an empty list instead of failing. Any status other than 200 throws.
    # The list comes back as ONE object, so an empty list is still a list: assign it to a variable first, then count
    # it or pipe the variable. Piping the call itself, or wrapping it in @(...), handles the whole list as one item.
    param([Parameter(Mandatory)][string]$Path, [switch]$AllowNotFound)
    $items = [Collections.Generic.List[object]]::new()
    $r = Invoke-AzRestMethod -Method GET -Path $Path
    while ($true) {
        if ($AllowNotFound -and $r.StatusCode -eq 404) { break }
        if ($r.StatusCode -ne 200) { throw "GET $(Protect-LarkText $Path.Split('?')[0]) returned $($r.StatusCode)" }
        $page = $r.Content | ConvertFrom-Json
        foreach ($v in $page.value) { $items.Add($v) }
        if (-not $page.nextLink) { break }
        $r = Invoke-AzRestMethod -Method GET -Uri $page.nextLink
    }
    , $items
}

function Get-LarkArmObject {
    # GET one ARM resource. With -AllowNotFound, a 404 returns $null; any status other than 200 throws.
    param([Parameter(Mandatory)][string]$Path, [switch]$AllowNotFound)
    $r = Invoke-AzRestMethod -Method GET -Path $Path
    if ($AllowNotFound -and $r.StatusCode -eq 404) { return $null }
    if ($r.StatusCode -ne 200) { throw "GET $(Protect-LarkText $Path.Split('?')[0]) returned $($r.StatusCode)" }
    $r.Content | ConvertFrom-Json
}

function ConvertTo-LarkUtc {
    # A date from an ARM response as UTC. ConvertFrom-Json may already have turned an ISO 8601 string into a DateTime
    # (and may have marked it Local); a string is parsed with its offset. Returns $null for no value.
    param([AllowNull()][object]$Value)
    if ($null -eq $Value -or '' -eq $Value) { return $null }
    if ($Value -is [datetime]) {
        if ($Value.Kind -eq [DateTimeKind]::Local) { return $Value.ToUniversalTime() }
        return [datetime]::SpecifyKind($Value, [DateTimeKind]::Utc)
    }
    ([DateTimeOffset]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture)).UtcDateTime
}

function Assert-LarkReadAccess {
    # Proves the identity can still read before any list is trusted. Without its read role, Azure answers list calls
    # with an EMPTY list (HTTP 200), not an error: the checks reported "all clear" with no Reader (m7-01). A direct
    # read of one resource that must exist, the identity's own Automation account, is not filtered that way.
    param([Parameter(Mandatory)][string]$SubscriptionId)
    $r = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$SubscriptionId/resourceGroups/rg-lark-ops/providers/Microsoft.Automation/automationAccounts/aa-lark-ops?api-version=2024-10-23"
    if ($r.StatusCode -ne 200) {
        throw "the identity cannot read its own Automation account (HTTP $($r.StatusCode)): it has probably lost its Reader role, and list results would come back empty instead of failing (m7-01)"
    }
}

function Initialize-LarkReport {
    # A report holds the check's name and the finding lines written so far.
    param([Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9-]*$')][string]$Check)
    [pscustomobject]@{ Check = $Check; Findings = [Collections.Generic.List[string]]::new() }
}

function Write-LarkFinding {
    # Writes one LARK-FINDING line and records it in the report.
    param(
        [Parameter(Mandatory)][psobject]$Report,
        [Parameter(Mandatory)][ValidateSet('low', 'medium', 'high')][string]$Severity,
        [Parameter(Mandatory)][string]$Resource,
        [Parameter(Mandatory)][string]$Detail
    )
    $line = "LARK-FINDING check=$($Report.Check) severity=$Severity resource=$(Protect-LarkText $Resource) detail=$(Protect-LarkText $Detail)"
    $Report.Findings.Add($line)
    $line
}

function Write-LarkWarning {
    # Writes one LARK-WARN line: something the check couldn't do, while it still reports what it could.
    param([Parameter(Mandatory)][psobject]$Report, [Parameter(Mandatory)][string]$Detail)
    "LARK-WARN check=$($Report.Check) detail=$(Protect-LarkText $Detail)"
}

function Write-LarkSummary {
    # Writes the closing LARK-SUMMARY line. Extra values are appended as key=value in the order given.
    param(
        [Parameter(Mandatory)][psobject]$Report,
        [Parameter(Mandatory)][int]$Checked,
        [Collections.IDictionary]$Extra
    )
    $parts = [Collections.Generic.List[string]]::new()
    $parts.Add("LARK-SUMMARY check=$($Report.Check) findings=$($Report.Findings.Count) checked=$Checked")
    if ($Extra) { foreach ($k in $Extra.Keys) { $parts.Add("$k=$(Protect-LarkText ([string]$Extra[$k]))") } }
    $parts -join ' '
}

function Invoke-LarkCheck {
    # Runs a check's body with a new report (passed as the body's only argument). Any error is written as one masked
    # LARK-ERROR line and the job fails with a masked message: the failed-job alert fires and no ID reaches the job's
    # exception text.
    param([Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9-]*$')][string]$Check, [Parameter(Mandatory)][scriptblock]$Body)
    $report = Initialize-LarkReport -Check $Check
    try {
        & $Body $report
    } catch {
        $msg = Protect-LarkText $_.Exception.Message
        "LARK-ERROR check=$Check detail=$msg"
        throw "check $Check failed: $msg"
    }
}
