# larkspur-ops-automation: plan

**Status:** plan approved 11-22-2026. This is the plan as written; results and deviations go in the README and
`docs/incidents/` as each milestone closes.

## Business problem

The Larkspur Logistics platform ([larkspur-azure-platform](https://github.com/ChefBoyRJeff/larkspur-azure-platform))
works and is documented, but its operations checks are manual. Its own incidents showed the gaps:

| Gap | Shown by |
|---|---|
| Nothing detects configuration drift between deploys | INC-008: a portal edit went unnoticed until customers failed |
| The free database's only warning is a floor at 10,000 vCore-seconds | INC-010: about 7 hours of warning before a month-long lockout |
| Nobody reviews who holds which role | M8: every break needed my Owner account |
| Cost is checked by hand | M9 cost report: a one-off query |
| Untagged and orphaned resources are found by accident | The lab series: leftover vaults, collections and budgets |

This project runs those checks on a schedule, under a managed identity with read-only access, and alerts when one
finds something or fails to run.

## Scope

- **Deployed:** an Azure Automation account (`aa-lark-ops`) in a new resource group `rg-lark-ops`, PowerShell 7.6
  runbooks, schedules, a diagnostic setting sending job logs to the existing `log-lark` workspace, two alerts using
  the existing `ag-lark-ops` action group, a $5 budget.
- **Read-only by design:** every runbook reports; none changes or deletes anything. Remediation stays a human
  decision through the normal path (pipeline or PR).
- **Out of scope:** auto-remediation, Hybrid Runbook Workers (no on-premises machines yet; a later home lab could add
  them), Logic Apps, Azure Functions.

## Architecture

| Component | Where | Notes |
|---|---|---|
| `aa-lark-ops` Automation account, Basic SKU | `rg-lark-ops`, East US | System-assigned managed identity; no Run As accounts, no stored credentials |
| Runtime environment | `rt-lark-ps76` (in `aa-lark-ops`) | PowerShell 7.6, default packages `az` 15.1.0 + `azure cli` 2.77.0 |
| Runbooks + schedules | `aa-lark-ops` | One runbook per check (below) |
| Diagnostic setting | on `aa-lark-ops` | Job logs and job streams to `log-lark` (`rg-lark-data`, 0.1 GB/day cap) |
| Alert: runbook failed | `rg-lark-ops` | Metric alert on Total Jobs, Status = Failed, filtered to my runbook names (an unfiltered rule also counts hidden system runbooks) |
| Alert: finding reported | `rg-lark-ops` | Log search alert every 15 minutes on `LARK-FINDING` lines in the job streams |
| Action group | existing `ag-lark-ops` | Email |

**Finding format.** Each runbook writes one line per finding to its output:
`LARK-FINDING check=<name> severity=<low|medium|high> resource=<name> detail=<text>`, plus a closing
`LARK-SUMMARY check=<name> findings=<n> checked=<n>` line. No IDs, emails or secrets go into the output.

## Runbooks

| Runbook | Schedule | Checks | Finds |
|---|---|---|---|
| `Invoke-LarkAccessReport` | Weekly | Role assignments at subscription and resource-group scope | Owner or User Access Administrator assignments; roles assigned directly to users instead of groups; assignments whose principal no longer exists (needs a directory read: decided in M2) |
| `Invoke-LarkDriftCheck` | Daily | Live Larkspur configuration vs expected values | The API's and jobs' `AZURE_CLIENT_ID` not matching their identities (INC-008); `minReplicas` not 1; a `keepwarm` job present (INC-010). Skips quietly when no session is deployed |
| `Invoke-LarkCostGuard` | Daily | Free SQL status and allowance; month-to-date cost | Database Online for more than 2 hours; free allowance falling faster than a set rate; month-to-date cost past 50% of a budget |
| `Invoke-LarkHygieneReport` | Weekly | Tags and leftovers across the subscription | Resources missing `costCenter`; unattached disks; unused public IPs; empty resource groups; budgets for deleted projects |

## Milestones and acceptance criteria

| Milestone | Done when |
|---|---|
| **M0** Prerequisites | Providers registered (m0-01); prices checked (Automation free to 500 min; metric alerts free to 10 series; log search alert $0.50/month at 15 min); budget `budget-larkspur-ops` deployed and verified; plan committed |
| **M1** Platform | Automation account built in the portal, then codified in Bicep with what-if NoChange (known noise documented); managed identity with Reader + Cost Management Reader at subscription scope (my approval: a subscription-scope role assignment); a hello-world runbook authenticates with the identity and lists resource groups; its job stream appears in `log-lark` |
| **M2** Access report | Runbook runs on schedule; findings match a manual `az role assignment list` comparison; the directory-read decision is made and documented |
| **M3** Drift check | Detects a deliberately changed value during a session; skips cleanly with no session; no false finding on a clean deploy |
| **M4** Cost guard | Reports correct values against the portal; triggers on a deliberately low test threshold |
| **M5** Hygiene report | Findings match a manual check; nothing modified |
| **M6** Engineering | Shared module for logging, finding output and error handling; Pester unit tests with mocked Azure calls (labeled as mocks); PSScriptAnalyzer and Pester in a required GitHub check; runbooks published from the repo by a script |
| **M7** Incidents | At least three, each with evidence and a report: the identity loses a role (authorization failure, failed-job alert fires); drift injected and detected (finding alert fires); a third chosen from what M1–M6 turn up |
| **M8** Deliverables | README, Mermaid diagram, runbook, cost report, interview guide, limitations; clean-run proof |
| **M9** (optional) Toolkit | 2–3 `it-infrastructure-toolkit` scripts hardened with M6's module and mocked Pester tests |

## Security

- **Identity:** the Automation account's system-assigned managed identity. No secrets, certificates or Run As
  accounts.
- **Least privilege:** Reader and Cost Management Reader at subscription scope. Reader covers role assignments,
  resource configuration and SQL status. No write permissions anywhere.
- **Directory read (M2):** finding deleted principals needs Microsoft Graph read access for the identity, a
  tenant-level permission. It's decided in M2 with its own approval; without it the report lists principal IDs and
  types only.
- **Output hygiene:** runbooks never print subscription IDs, object IDs, emails or secrets; the leak check applies to
  evidence files as in Larkspur.

## Cost

| Item | Price (retail, East US, checked 11-22-2026) | Expected |
|---|---|---|
| Automation job run time | First 500 min/month free, then $0.002/min | ~100–250 min/month: **$0** |
| Metric alert (failed jobs) | First 10 monitored time series free | **$0** |
| Log search alert (findings), every 15 min | $0.50/month | **$0.50/month** (approved 11-22-2026) |
| Log Analytics ingestion | Within `log-lark`'s free allowance and 0.1 GB/day cap | **~$0** |
| **Total** | | **About $0.50/month** |

Budget: `budget-larkspur-ops`, $5/month on `rg-lark-ops`. Teardown: delete `rg-lark-ops` and the identity's role
assignments; `log-lark` keeps the history for its 30-day retention.

## Conventions (from Larkspur)

Dates MM-DD-YYYY; times `hh:mm AM/PM EST`; evidence in `docs/evidence/`, sanitized; branch, PR and merge in the
browser; leak check before every commit; portal first for a new resource type, then Bicep with what-if.

## Design notes from M1 (verified 11-22-2026)

- **Runtime:** PowerShell **7.6** LTS (supported to 11-14-2028) in runtime environment `rt-lark-ps76`, with `az` 15.1.0 and `azure cli` 2.77.0. 7.4 reached end of support on 11-10-2026, so it was rejected.
- **Runtime environment tag limit:** at most **3 tags** (`RuntimeEnvironmentTags ... cannot be greater than 3`). It carries `costCenter`, `project` and `owner`; every other resource carries all 5 tags.
- **Local auth disabled:** `disableLocalAuth: true`. Runbooks authenticate only with the system-assigned managed identity.
- **Identity scope:** Reader and Cost Management Reader at subscription scope, deployed by Bicep with deterministic `guid()` names. Write attempts are refused (`AuthorizationFailed`, see m1-03 and m1-07).
- **Diagnostic setting** `diag-to-log-lark`: JobLogs and JobStreams go to `log-lark`. Every category and metric is declared exactly as Azure stores it, so what-if shows no drift.
- **Known what-if noise (not real changes):** `aa-lark-ops - properties.RuntimeConfiguration`, `x sku.name`, role assignments `~ principalId => [reference(...)]` and `x principalType`.
- **Deploy scripts check `$LASTEXITCODE`:** `$ErrorActionPreference = 'Stop'` does not catch a native command's non-zero exit (see the correction in m1-05).
- **Runbook publishing:** source control integration does not support PowerShell 7.4/7.6 runtimes, so runbooks are published by the repo's own script (M2).

## Design notes from M2 (verified 12-04-2026)

- **Publishing from the repo:** `scripts/Publish-LarkRunbook.ps1` uses the Automation REST API (2024-10-23): create or update the runbook on `rt-lark-ps76`, upload the draft, publish. It refuses a file that doesn't parse or contains a GUID or email, and it waits until the draft and then the published content match the file (SHA-256 after CRLF to LF). `scripts/Start-LarkRunbook.ps1` starts a job, waits for it, prints the output with GUIDs masked, and exits 0 only when the job Completed. The job resource doesn't report its runtime environment, so the script doesn't print one.
- **Directory read decision:** granted. The managed identity holds the Microsoft Graph application permission **Directory.Read.All** (granted 11:07:17 AM, m2-02; my approval as a tenant-level change). It's read-only and needed for `directoryObjects/getByIds`, which tells a deleted principal from a live one. It worked on the first run; the token-caching delay I predicted did not happen. If Graph fails, the runbook prints `LARK-WARN`, reports `directory=unavailable` and still lists Azure roles. Teardown removes this app role assignment.
- **Access report rules:** high = Owner or User Access Administrator at any scope (inherited root and management-group assignments included); medium = principal no longer exists; low = role assigned directly to a user. First run: 31 assignments checked, 4 findings, matching a manual listing 31 for 31 (m2-03). The deleted-principal rule is not proven on real data yet (there are no deleted principals); M7 proves it.
- **Schedule:** `sch-lark-weekly-access`, Mondays 7:00 AM `America/New_York`, linked to `Invoke-LarkAccessReport`. Built in the portal, then codified. `isEnabled` is read-only in Bicep (BCP073), so it isn't declared. The portal's job link had a random name, so it was deleted just before the Bicep deploy created the link under a deterministic `guid()` name (m2-06: 1 link before, 1 after). The first scheduled run is Monday 12-07-2026.
- **Failed-job alert:** `alert-lark-ops-job-failed`, metric `TotalJob` with dimensions `Runbook` (the portal shows "Runbook Name") and `Status = Failed`, checked every 5 minutes, resolves automatically. `targetResourceRegion` comes from the `location` parameter; reading it from the account was a `reference()` that what-if couldn't resolve.
- **Alert price correction:** The plan priced this alert at $0 (first 10 time series free). The portal's review page showed **$0.20/month** for its 2 time series, and whether the free 10 apply was unclear. Approved up to $0.20/month, so the plan's Cost table is low by at most that amount.
- **Alert proven end to end (m2-07):** `Test-LarkFailure` fails on purpose. The job failed at 11:48:23 AM, the alert fired 5 min 43 s later, and the email arrived 5 s after that. It resolved on its own 14 min 59 s after firing (three clean 5-minute checks), and the resolved email arrived 6 s later. Azure's alert record shows the same times.
- **Why a metric alert, not a log alert, for failures:** log-lark received `Test-LarkFailure`'s Output line but **no Error-stream row**; the exception appears only on the job record (m2-08). A log alert on the Error stream would have missed this failure. The metric counts the job's final status, so it caught it.
- **M1-08 closed (m2-08):** every job since 11-22-2026 11:12 PM reached log-lark, 1.0-4.2 minutes after each event (4 of 4 jobs). Only the very first job never arrived. Hypothesis, not proven: it ran before the new diagnostic setting took effect. The `LARK-FINDING` and `LARK-SUMMARY` lines arrive in JobStreams, which the planned finding alert needs.
- **Known what-if noise added in M2:** `sch-lark-weekly-access - properties.expiryTime`. The expiry stays at 12-31-9999 after a deploy (m2-06).
- **Windows `az` is a batch file (`az.cmd`), so cmd.exe parses its arguments:** unquoted parentheses broke the first Graph grant (m2-02, nothing changed); a `&` in a URL would split the command, so filters run client-side; request bodies and KQL go in files (`@path`). KQL reserves `last` and `kind`, so columns are named `lastSeen` and `lineType` (m2-08 correction).

## Design notes from M3 (verified 12-04-2026)

- **What the drift check compares:** the live app stack in `rg-lark-app` against the values `larkspur-azure-platform` sets in `infra/app/modules/container-apps.bicep`. high = an `AZURE_CLIENT_ID` or `APP_IDENTITY_CLIENT_ID` that belongs to the wrong identity (INC-008), or the wrong user-assigned identity attached; medium = the API's `minReplicas` isn't 1, a `keepwarm` app or job (INC-010), or an expected app or job missing during a session; low = an app or job the template doesn't define. A client ID is reported by the identity it belongs to, never as a GUID. If the identities can't be read, the job fails on purpose so the failed-job alert reports it.
- **No session is the normal state:** with no Container Apps or jobs in `rg-lark-app`, the check prints `session=none` and stops (m3-01: Completed in 57 s, matching an independent listing of an empty group).
- **Proven in a real session (m3-04, 10:53-11:46 PM EST):** on the clean deploy `findings=0 checked=4`, which also proves Reader can read plain env values. I then pointed the API's `AZURE_CLIENT_ID` at the migrator and set `minReplicas` to 0 (REST PATCH with my account, new revision): the check reported exactly those 2 findings. After restoring both: 0 again. Teardown run #10 succeeded and an independent check found `rg-lark-app` empty and `rg-lark-app-infra` gone.
- **Every 4 hours, not daily (my decision, 12-04):** a session lasts a few hours, so a daily run would usually miss a mid-session change. `sch-lark-drift-4h` runs at 4 and 8 AM, 12, 4 and 8 PM and 12 AM Eastern from 12-05-2026. Estimate, not measured: about 180 job minutes a month, leaving all four runbooks within the 500 free minutes.
- **The failed-job alert watches 3 runbooks** (`Invoke-LarkDriftCheck` added): worst case $0.30/month if the free 10 time series don't apply (approved).
- **Redeploying job links is safe here (m3-02, m3-03):** Microsoft Learn says reusing a job schedule's GUID in a template "results in a failed deployment". Tested: resending the unchanged link under its own GUID returned HTTP 200, and the M3 deploy resent M2's link and succeeded. A schedule whose start time has passed is also accepted unchanged. My reading, not tested: the warning applies to changing a link or re-creating a deleted one.
- **Mock tests:** 11 cases with canned Azure responses (labeled as mocks) passed before anything ran in Azure. They aren't committed; M6 adds Pester tests to the repo.
- **One slow job (m3-04):** the last drift check waited 512 s in Azure's queue (others 29-45 s) and ran 40 s (others 7-9 s). Cause unknown, on Azure's side; `Start-LarkRunbook.ps1` waits up to 900 s.
- **Known what-if noise added in M3:** `sch-lark-drift-4h - properties.expiryTime` (same as the weekly schedule).
- **Block mistakes and the fix:** a URL containing `{subscriptionId}` went through PowerShell's `-f` operator (m3-04 correction), and a local "cannot find the file" error was first labeled an Azure refusal (m3-02 correction). Neither changed anything in Azure. Every block is now run with a stubbed `az` before it's handed over.
