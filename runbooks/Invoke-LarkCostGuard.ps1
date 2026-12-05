# Invoke-LarkCostGuard: daily check of the free SQL database and the Larkspur budgets (larkspur-ops-automation, M4).
# Read-only. Signs in with aa-lark-ops's system-assigned managed identity (Reader and Cost Management Reader at
# subscription scope). Changes nothing.
#
# It never wakes the paused database: it reads only the database resource (Resource Manager) and Azure Monitor
# metrics. Microsoft's list of auto-resume triggers covers logins, auditing, data masking, TDE status, Query Store,
# tags and similar; none of them is used here (m4-01).
#
# Findings (thresholds are parameters so a test can lower them; defaults in brackets):
#   high    free-remaining   free vCore-seconds left this month below FreeRemainingThreshold [10000]: when they run
#                            out the database pauses until next month (the platform's own alert, as a second signal)
#   medium  online-too-long  the database has been Online longer than OnlineHoursThreshold [2]: it should pause about
#                            15-17 minutes after its last use (INC-010)
#   medium  burn-rate        more than BurnPerTwoHoursThreshold [3000] free vCore-seconds used in the last 2 hours
#                            (INC-010's proposed rule)
#   medium  budget           a Larkspur budget (budget-lark*) has reached BudgetPercentThreshold [50] percent;
#   high                     at 100 percent or more. Budget spend lags actual use by about a day (m4-01).
# Output:
#   LARK-FINDING check=cost severity=<low|medium|high> resource=<name> detail=<text>
#   LARK-SUMMARY check=cost findings=<n> checked=<n> database=<status> free_remaining=<n|unknown> burn_2h=<n>
param(
    [string]$FreeRemainingThreshold = '10000',
    [string]$OnlineHoursThreshold = '2',
    [string]$BurnPerTwoHoursThreshold = '3000',
    [string]$BudgetPercentThreshold = '50'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/shared/LarkOps.ps1"

$dataRg = 'rg-lark-data'
$dbName = 'sqldb-lark-tracking'

# Job parameters arrive as text: accept only a number that is zero or more.
function ConvertTo-Threshold([string]$Name, [string]$Value) {
    $n = 0.0
    if (-not [double]::TryParse($Value, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n) -or $n -lt 0) {
        throw "parameter $Name must be a number of 0 or more (got '$Value')"
    }
    $n
}

# Data points (non-null) of one metric and aggregation from an Azure Monitor metrics response, oldest first.
function Get-MetricPoint($Response, [string]$Metric, [string]$Aggregation) {
    $series = @($Response.value | Where-Object { $_.name.value -eq $Metric })
    @($series | ForEach-Object { $_.timeseries } | ForEach-Object { $_.data } |
        Where-Object { $null -ne $_.$Aggregation } |
        Sort-Object { ConvertTo-LarkUtc $_.timeStamp } |
        ForEach-Object { [double]$_.$Aggregation })
}

# The job's parameters, as given; checked inside the check so a bad value fails the job with a LARK-ERROR line.
$given = [ordered]@{
    FreeRemainingThreshold   = $FreeRemainingThreshold
    OnlineHoursThreshold     = $OnlineHoursThreshold
    BurnPerTwoHoursThreshold = $BurnPerTwoHoursThreshold
    BudgetPercentThreshold   = $BudgetPercentThreshold
}

Invoke-LarkCheck -Check cost -Body {
    param($Report)
    $freeMin = ConvertTo-Threshold 'FreeRemainingThreshold' $given.FreeRemainingThreshold
    $onlineMax = ConvertTo-Threshold 'OnlineHoursThreshold' $given.OnlineHoursThreshold
    $burnMax = ConvertTo-Threshold 'BurnPerTwoHoursThreshold' $given.BurnPerTwoHoursThreshold
    $budgetPct = ConvertTo-Threshold 'BudgetPercentThreshold' $given.BudgetPercentThreshold

    Connect-AzAccount -Identity | Out-Null
    $sub = (Get-AzContext).Subscription.Id
    Assert-LarkReadAccess -SubscriptionId $sub
    $now = [datetime]::UtcNow
    $checked = 0
    $status = 'not-found'
    $remaining = 'unknown'
    $burn = 0

    # 1. The free database: status and, if Online, for how long
    # Get-LarkArmList returns its list as one object: assign it, then count or filter the variable.
    $servers = Get-LarkArmList -Path "/subscriptions/$sub/resourceGroups/$dataRg/providers/Microsoft.Sql/servers?api-version=2023-08-01"
    $db = $null
    if ($servers.Count -eq 1) {
        $db = Get-LarkArmObject -Path "$($servers[0].id)/databases/$dbName`?api-version=2023-08-01" -AllowNotFound
    }
    $checked++
    if (-not $db) {
        Write-LarkFinding -Report $Report -Severity medium -Resource $dbName -Detail "the free database was not found in $dataRg ($($servers.Count) SQL server(s) there); the cost guard cannot check it"
    } else {
        $status = [string]$db.properties.status
        if ($status -eq 'Online') {
            $resumed = ConvertTo-LarkUtc $db.properties.resumedDate
            if ($resumed) {
                $hours = ($now - $resumed).TotalHours
                if ($hours -gt $onlineMax) {
                    Write-LarkFinding -Report $Report -Severity medium -Resource $dbName -Detail ("Online for {0:N1} h (more than {1} h); it should pause about 15-17 minutes after its last use (INC-010)" -f $hours, $onlineMax)
                }
            } else {
                Write-LarkWarning -Report $Report -Detail 'database is Online but reports no resumedDate; online time not checked'
            }
        }

        # 2. Free-tier metrics. Allowance left: daily minimum since the 1st of the month (P1D). Burn: consumed in the
        # last 2 hours from 15-minute maxima (PT15M). No data points means the database was idle (paused) then.
        $monthStart = [datetime]::new($now.Year, $now.Month, 1, 0, 0, 0, [DateTimeKind]::Utc)
        $fmt = 'yyyy-MM-ddTHH:mm:ssZ'
        $daily = Get-LarkArmObject -Path ("$($db.id)/providers/Microsoft.Insights/metrics?api-version=2018-01-01&metricnames=free_amount_remaining&aggregation=Minimum&interval=P1D&timespan={0}/{1}" -f $monthStart.ToString($fmt), $now.ToString($fmt))
        $left = @(Get-MetricPoint $daily 'free_amount_remaining' 'minimum')
        if ($left.Count) {
            $remaining = [int]$left[-1]
            if ($remaining -lt $freeMin) {
                Write-LarkFinding -Report $Report -Severity high -Resource $dbName -Detail "free allowance down to $remaining vCore-seconds this month (below $freeMin); at 0 the database pauses until next month"
            }
        }
        $recent = Get-LarkArmObject -Path ("$($db.id)/providers/Microsoft.Insights/metrics?api-version=2018-01-01&metricnames=free_amount_consumed&aggregation=Maximum&interval=PT15M&timespan={0}/{1}" -f $now.AddHours(-2).ToString($fmt), $now.ToString($fmt))
        $used = @(Get-MetricPoint $recent 'free_amount_consumed' 'maximum')
        if ($used.Count -ge 2) {
            # The counter restarts at 0 on the 1st: then the last value is all that was used since.
            $burn = if ($used[-1] -ge $used[0]) { [int]($used[-1] - $used[0]) } else { [int]$used[-1] }
            if ($burn -gt $burnMax) {
                Write-LarkFinding -Report $Report -Severity medium -Resource $dbName -Detail "$burn free vCore-seconds used in the last 2 hours (more than $burnMax); at this rate the month's allowance drains early (INC-010)"
            }
        }
    }

    # 3. Larkspur budgets (subscription scope): month-to-date spend against the amount
    $allBudgets = Get-LarkArmList -Path "/subscriptions/$sub/providers/Microsoft.Consumption/budgets?api-version=2023-05-01"
    $budgets = @($allBudgets | Where-Object { $_.name -like 'budget-lark*' })
    foreach ($b in ($budgets | Sort-Object name)) {
        $checked++
        $amount = [double]$b.properties.amount
        $spend = [double]$b.properties.currentSpend.amount
        if ($amount -le 0) { continue }
        $pct = 100 * $spend / $amount
        if ($pct -ge 100) {
            Write-LarkFinding -Report $Report -Severity high -Resource $b.name -Detail ("spend {0:N2} of {1:N2} {2} ({3:N0}%): over budget (spend lags use by about a day)" -f $spend, $amount, $b.properties.currentSpend.unit, $pct)
        } elseif ($pct -ge $budgetPct) {
            Write-LarkFinding -Report $Report -Severity medium -Resource $b.name -Detail ("spend {0:N2} of {1:N2} {2} ({3:N0}%, threshold {4}%; spend lags use by about a day)" -f $spend, $amount, $b.properties.currentSpend.unit, $pct, $budgetPct)
        }
    }

    Write-LarkSummary -Report $Report -Checked $checked -Extra ([ordered]@{ database = $status; free_remaining = $remaining; burn_2h = $burn })
}
