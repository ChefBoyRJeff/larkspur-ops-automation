# Operations runbook

[Back to the README](../../README.md)

How I run, check, change, troubleshoot and rebuild the checks, written from what actually happened in M1 to M8. Times
are Eastern; Azure logs and metrics are UTC.

Before anything: PowerShell 7 in the repository folder, Azure CLI signed in as the subscription Owner
(`az login`, then `az account show`), `main` pulled. On Windows, `az` is a batch file (`az.cmd`), so keep request
bodies and KQL in files (`--body @file`) and never put `&` or unquoted parentheses in a URL.

## Rules I follow

1. Checks report; people fix. No runbook changes anything. A fix goes through the normal path (pipeline or PR).
2. Trust a job's result, not a script's timeout. Azure Automation can hold a job in its queue for 15 minutes or
   more; if `Start-LarkRunbook.ps1` stops waiting, read the job itself (m7-02).
3. Verify the specific row, not just the email. The finding alert gives a count only (below).
4. Every deploy goes through what-if, and any delete or unexpected create stops it.

## Build from scratch

Prerequisites: PowerShell 7, Azure CLI signed in as a subscription Owner (it creates role assignments and grants a
Graph permission), Bicep, Pester 5.7.1 and PSScriptAnalyzer 1.25.0. Nothing needs a secret pasted anywhere.

1. Checks: `./scripts/Invoke-LarkChecks.ps1` must end `ALL CHECKS PASSED`.
2. Budget (once): copy `infra/budget.example.bicepparam` to `infra/budget.local.bicepparam`, set the email, deploy
   `infra/budget.bicep` at subscription scope.
3. Schedule start times: a new Automation schedule must start at least 5 minutes in the future. On a fresh deploy,
   move any start time in `infra/main.bicepparam` that has passed to its next occurrence (found by the M8 rebuild).
4. What-if, then deploy (from an empty subscription it creates exactly 12 resources):
   ```powershell
   az deployment sub what-if --location eastus --name lark-ops-main --template-file infra/main.bicep --parameters infra/main.bicepparam
   az deployment sub create  --location eastus --name lark-ops-main --template-file infra/main.bicep --parameters infra/main.bicepparam
   ```
5. Publish each runbook (this also links it to its schedule):
   `./scripts/Publish-LarkRunbook.ps1 -Name Invoke-LarkDriftCheck -Description 'Drift check, every 4 hours'`
6. Graph permission for the access report: grant the identity Microsoft Graph `Directory.Read.All`
   ([below](#grant-the-graph-permission)).
7. Verify: `./scripts/Start-LarkRunbook.ps1 -Name Invoke-LarkDriftCheck` and the other checks; run
   `Test-LarkFailure` and confirm the failed-job email.

## What arrives by email

| Email | Meaning | First step |
|---|---|---|
| `Fired: alert-lark-ops-finding` (Sev3) | At least one `LARK-FINDING` row was ingested in the last 15 minutes | [Read the findings](#read-the-findings) |
| `Fired: alert-lark-ops-job-failed` (Sev2), one per runbook | A runbook job ended Failed (the dimension shows which) | [A job failed](#a-job-failed) |
| `Resolved: alert-lark-ops-job-failed` | 15 minutes without a failed job for that runbook | Nothing; close only on a verified passing run |
| Budget email for `budget-larkspur-ops` | Spend reached 50% or 100% of $5 | [cost report](../cost-report.md); check for a stuck session |

Expected noise: every access report run (Mondays, and any manual run) fires the finding alert because of
standing findings for my own account. The 12-07-2026 run had 4: Owner and User Access Administrator, each held
directly. I removed the User Access Administrator assignment at root on 12-09-2026, so I expect 2 from the next run
(not seen yet). The email can't tell a standing finding from a new one; the row count and the rows can.

The email isn't the record. On 12-10-2026 my mailbox held only the 7:44 AM finding email from 12-07, but Azure's
alert history showed the alert had also fired at 7:14:43 AM for the access report's rows; I most likely deleted that
email. If a Monday's finding email seems missing, read the rows, then check Monitor > Alerts for whether the alert fired.

## Read the findings

In the Azure portal: Log Analytics workspaces > log-lark > Logs, then run:

```kusto
AzureDiagnostics
| where ResourceProvider == "MICROSOFT.AUTOMATION" and Category == "JobStreams" and StreamType_s == "Output"
| where Resource =~ "aa-lark-ops"
| where ResultDescription startswith "LARK-FINDING" or ResultDescription startswith "LARK-SUMMARY"
| project TimeGenerated, RunbookName_s, ResultDescription
| order by TimeGenerated desc
```

Rows take about 1-4 minutes to arrive after a job ends. Compare the summary's `findings=` with the last run of the
same check: on 12-07-2026 access was 4, hygiene 7 and drift 0 with no session. I expect access to drop to 2 (above) and hygiene to 3, because the empty group and two budgets behind 4 of its findings were deleted on 12-08-2026.

| Check | Finding | What to do |
|---|---|---|
| Access | `principal no longer exists` (medium) | Delete the orphaned assignment; if the group or user is soft-deleted, decide whether to purge it (m7-03) |
| Access | Owner or User Access Administrator (high), direct user assignment (low) | Known standing findings for my account; anything new is a real change to investigate |
| Drift | wrong `AZURE_CLIENT_ID` (high) | INC-008 pattern: redeploy the platform from its pipeline |
| Drift | keep-warm app or job, `minReplicas` not 1 (medium) | Delete the hand-made resource (a redeploy won't remove it) or redeploy the setting (m7-02) |
| Cost | free allowance low, database online too long, burn rate (high/medium) | INC-010 pattern: find what keeps the database awake |
| Cost | budget at 50% or 100% | Check for a session that was never torn down |
| Hygiene | unattached disk, unused public IP (medium) | They keep billing: delete if nothing needs them |
| Hygiene | missing `costCenter`, empty group, orphan budget (low) | Tag or delete; each is a decision, not an automatic fix |

## A job failed

1. Run the same check by hand and read its output:
   `./scripts/Start-LarkRunbook.ps1 -Name Invoke-LarkDriftCheck`
2. Read the `LARK-ERROR` line:
   - `cannot read its own Automation account (HTTP 403)`: the identity lost its read role (m7-01). Check
     `az role assignment list --assignee <identity> --all`, then restore it by redeploying `infra/main.bicep` through
     what-if (expect exactly 1 create). Role changes can take up to 10 minutes to apply.
   - `no role assignments visible`: the same cause, seen by the access report.
   - Anything else: the message names the failing call; IDs are masked.
3. Close on a passing run of the same check, not on the alert resolving.

## Run a check by hand

```powershell
./scripts/Start-LarkRunbook.ps1 -Name Invoke-LarkCostGuard
./scripts/Start-LarkRunbook.ps1 -Name Invoke-LarkCostGuard -Parameters @{ BudgetPercentThreshold = '1' }   # test threshold
```

Exit code 0 means the job Completed. It waits up to 30 minutes (Azure's SLA is 99.9% of jobs starting within 30).

## Change a runbook

1. Edit `runbooks/<name>.ps1` (shared code goes in `runbooks/shared/LarkOps.ps1`) and its tests in `tests/`.
2. `./scripts/Invoke-LarkChecks.ps1` must end `ALL CHECKS PASSED`.
3. Open a PR; the `Lint and test` check must pass before merge.
4. After merge: `./scripts/Publish-LarkRunbook.ps1 -Name <name> -Description '<text>'`. It verifies the published
   text matches the build and re-links the runbook's schedule (publishing replaces links under new IDs).
5. Run the check once by hand and compare with the last result.

Add a check: a new runbook file, tests, an entry in `infra/job-schedules.psd1`, a schedule in
`infra/modules/automation.bicep`, its name in `monitoredRunbooks` in `infra/main.bicepparam`; deploy through what-if,
then publish.

## Change infrastructure

```powershell
az deployment sub what-if --location eastus --name lark-ops-main --template-file infra/main.bicep --parameters infra/main.bicepparam
```

Known noise (not real changes): `aa-lark-ops - properties.RuntimeConfiguration`, `x sku.name`, role assignments
`~ principalId => [reference(...)]` and `x principalType`, and each schedule's `- properties.expiryTime`. Anything
else, any delete and any job-link create stops the deploy. After deploying, run
`./scripts/Sync-LarkJobSchedules.ps1` (expect 4 × `linked once (ok)`).

## Grant the Graph permission

Needed once per identity (a rebuild creates a new one). Read-only: `Directory.Read.All`, used by the access report to
tell a deleted principal from a live one.

```powershell
$aa = 'https://management.azure.com/subscriptions/{subscriptionId}/resourceGroups/rg-lark-ops/providers/Microsoft.Automation/automationAccounts/aa-lark-ops?api-version=2024-10-23'
$principal = (az rest --method get --url $aa -o json | ConvertFrom-Json).identity.principalId
$graph = az ad sp show --id 00000003-0000-0000-c000-000000000000 -o json | ConvertFrom-Json
$role = $graph.appRoles | Where-Object { $_.value -eq 'Directory.Read.All' -and $_.allowedMemberTypes -contains 'Application' }
@{ principalId = $principal; resourceId = $graph.id; appRoleId = $role.id } | ConvertTo-Json | Set-Content grant.json
az rest --method post --url "https://graph.microsoft.com/v1.0/servicePrincipals/$principal/appRoleAssignments" --body '@grant.json' --headers 'Content-Type=application/json'
Remove-Item grant.json
```

A brand-new identity may not be in the directory yet; wait 30 seconds and retry. Confirm with the access report:
`directory=available`.

## Tear down

In this order (proven in m8-01):

1. Remove the identity's Graph app role assignment
   (`DELETE https://graph.microsoft.com/v1.0/servicePrincipals/<identity>/appRoleAssignments/<id>`).
2. Remove its two subscription role assignments (`az role assignment delete --ids <id>`). They are not removed
   when the identity is deleted.
3. Delete the diagnostic setting `diag-to-log-lark` on the account; a resource re-created with the same name can
   otherwise inherit it.
4. `az group delete --name rg-lark-ops --yes` (about 1 minute).
5. Optional: delete `budget-larkspur-ops` (subscription scope). `ag-lark-ops` and `log-lark` belong to the platform.

A deleted Automation account can be recovered for 30 days (recreate `rg-lark-ops` first, then Automation Accounts ->
Manage deleted accounts > Recover).

## Rebuild from the repository

Follow [Build from scratch](#build-from-scratch). Expect: what-if shows exactly 12 creates (resource group, account, runtime
environment, diagnostic setting, 4 schedules, 2 role assignments, 2 alerts); the first drift check can be refused for
a few minutes while roles propagate (it passed on the first try in m8-01); then publish all 6 runbooks, sync, grant
Graph, and run every check plus `Test-LarkFailure`.

## Known behaviors

| Behavior | Measured | Source |
|---|---|---|
| Job queue wait before a job starts | Usually 30-90 s; 512 s and 908 s seen | m3-04, m7-02 |
| Role assignment or removal takes effect | Up to 10 minutes (Microsoft); 1.7 min measured on restore | m7-01 |
| Job stream rows reach log-lark | 1-4 minutes after the event | m2-08, m7-02 |
| Finding alert email after ingestion | At the next 15-minute evaluation: 1 and 14 minutes measured | m7-03, m7-02 |
| Failed-job alert email after the failure | 4 min 50 s to 7 min | m2-07, m7-01, m8-01 |
| A new Entra group in a role assignment | `PrincipalNotFound` for about 3 minutes, even with the principal type set | m7-03 |
| A new schedule's start time | Must be at least 5 minutes in the future | m8-01 |
