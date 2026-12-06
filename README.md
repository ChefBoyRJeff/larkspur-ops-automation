# larkspur-ops-automation

Scheduled, read-only operations checks for the Larkspur Logistics Azure platform (a fictional company), built on
Azure Automation with a managed identity, deployed with Bicep, published from this repository, tested with Pester and
proven through three planned incidents and a full teardown-and-rebuild.

| | |
|---|---|
| **What it does** | Four runbooks check access, configuration drift, cost and resource hygiene on a schedule, and email when a check finds something or fails to run |
| **Status** | M0–M8 complete. Rebuilt from `main` alone on 12-06-2026 ([m8-01](docs/evidence/m8-01-clean-rebuild.txt)) |
| **Cost** | About $0.01 per day in Azure (the two alerts); the Automation account itself is $0 inside the free 500 minutes ([cost report](docs/cost-report.md)) |
| **Platform it watches** | [larkspur-azure-platform](https://github.com/ChefBoyRJeff/larkspur-azure-platform) |

## The problem

The Larkspur platform worked and was documented, but every operations check was manual. Its own incidents showed
the gaps:

| Gap | Shown by | Now covered by |
|---|---|---|
| Nothing detected configuration drift between deploys | INC-008: a portal edit went unnoticed until requests failed | Drift check, every 4 hours |
| The free database's only warning was a floor at 10,000 vCore-seconds | INC-010: about 7 hours of warning before a month-long lockout | Cost guard, daily |
| Nobody reviewed who holds which role | Platform M8: every break needed my Owner account | Access report, weekly |
| Cost was checked by hand | Platform M9: a one-off query | Cost guard (budgets) |
| Untagged and orphaned resources were found by accident | Leftover groups and budgets from earlier projects | Hygiene report, weekly |

Every check **reports**; none changes or deletes anything. Fixing stays a human decision through the normal path
(the pipeline or a pull request).

## Architecture

```mermaid
flowchart LR
    REPO["GitHub repo<br/>Bicep, runbooks, Pester tests"] -- "what-if gate, then deploy" --> AA
    REPO -- "Publish + Sync scripts" --> AA
    CI["checks workflow<br/>Lint and test, required on main"] --- REPO
    subgraph OPS["rg-lark-ops"]
        AA["aa-lark-ops<br/>Automation account, Basic<br/>runtime rt-lark-ps76: PowerShell 7.6"]
        SCH["4 schedules"] --> AA
        A1["alert-lark-ops-job-failed<br/>metric alert, every 5 min"]
        A2["alert-lark-ops-finding<br/>log search alert, every 15 min"]
    end
    AA -- "system-assigned managed identity:<br/>Reader + Cost Management Reader" --> SUB[("Subscription:<br/>role assignments, Larkspur app,<br/>SQL database, budgets")]
    AA -- "Graph Directory.Read.All" --> GRAPH["Microsoft Graph"]
    AA -- "job logs and output streams" --> LAW[("log-lark workspace<br/>rg-lark-data")]
    AA -- "TotalJob metric, Status = Failed" --> A1
    LAW -- "LARK-FINDING rows" --> A2
    A1 --> AG["ag-lark-ops<br/>email"]
    A2 --> AG
```

| Component | Where | Notes |
|---|---|---|
| `aa-lark-ops` Automation account, Basic | `rg-lark-ops`, East US | System-assigned managed identity only; local authentication disabled; no Run As accounts, no stored credentials |
| Runtime environment `rt-lark-ps76` | in `aa-lark-ops` | PowerShell 7.6 LTS with Az 15.1.0 |
| Schedules (Eastern time) | in `aa-lark-ops` | Access Mondays 7:00 AM; drift every 4 hours; cost daily 6:00 AM; hygiene Mondays 7:30 AM |
| Diagnostic setting `diag-to-log-lark` | on `aa-lark-ops` | Job logs and job streams to `log-lark` (shared with the platform, 0.1 GB/day cap) |
| `alert-lark-ops-job-failed` | `rg-lark-ops` | Metric `TotalJob`, `Status = Failed`, filtered to this project's runbook names |
| `alert-lark-ops-finding` | `rg-lark-ops` | Log search on `LARK-FINDING` rows ingested in the last 15 minutes |
| `ag-lark-ops` action group | `rg-lark-data` | Email (existing, shared) |
| `budget-larkspur-ops` | subscription | $5/month on `rg-lark-ops` |

## The checks

| Runbook | Schedule | Finds (severity) | Proven by |
|---|---|---|---|
| `Invoke-LarkAccessReport` | Mondays 7:00 AM | Owner or User Access Administrator held by anyone (high); a role whose principal no longer exists (medium); a role assigned directly to a user (low) | 31 assignments matched a manual listing ([m2-03](docs/evidence/m2-03-access-report-first-run.txt)); deleted principal caught on real data ([m7-03](docs/incidents/m7-03-deleted-principal.md)) |
| `Invoke-LarkDriftCheck` | Every 4 hours | A client ID that belongs to the wrong identity (high, INC-008); `minReplicas` not 1, a keep-warm app or job (medium, INC-010); an unexpected app or job (low). `session=none` when nothing is deployed | Real session: clean 0, injected 2, restored 0 ([m3-04](docs/evidence/m3-04-session.txt)); keep-warm job caught by the scheduled run ([m7-02](docs/incidents/m7-02-keepwarm-drift.md)) |
| `Invoke-LarkCostGuard` | Daily 6:00 AM | Free SQL allowance below 10,000 vCore-seconds (high); database Online over 2 hours or burning over 3,000 in 2 hours (medium); a Larkspur budget at 50% (medium) or 100% (high). Never wakes the paused database | Values matched independent reads; a 1% threshold gave exactly the expected finding ([m4-m5-02](docs/evidence/m4-m5-02-run-and-deploy.txt)) |
| `Invoke-LarkHygieneReport` | Mondays 7:30 AM | Unattached disks and unused public IPs (medium); missing `costCenter`, empty groups, budgets for deleted groups (low) | 7 findings matched a manual check exactly ([m4-m5-02](docs/evidence/m4-m5-02-run-and-deploy.txt)) |
| `Test-LarkIdentity`, `Test-LarkFailure` | On demand | Proves the identity reads and can't write; fails on purpose to prove the failed-job alert | [m1-03](docs/evidence/m1-03-test-identity.txt), [m2-07](docs/evidence/m2-07-alert-test.txt), [m8-01](docs/evidence/m8-01-clean-rebuild.txt) |

Every runbook writes one line per finding and a closing summary, with no IDs, emails or secrets:

```text
LARK-FINDING check=<name> severity=<low|medium|high> resource=<name> detail=<text>
LARK-SUMMARY check=<name> findings=<n> checked=<n> ...
```

Every check first reads its own Automation account (`Assert-LarkReadAccess`). Without its read role, Azure answers
list calls with an **empty list**, not an error, so a check could otherwise report "all clear" while seeing nothing
([m7-01](docs/incidents/m7-01-identity-loses-reader.md)).

## Results

| Milestone | Result | Evidence |
|---|---|---|
| M1 Platform | Account in Bicep with what-if NoChange; the identity reads and is refused writes | [m1-01..m1-08](docs/evidence/) |
| M2 Access report | Weekly schedule; findings match a manual listing; failed-job alert proven end to end | [m2-01..m2-08](docs/evidence/) |
| M3 Drift check | Clean, injected and restored in a real session | [m3-01..m3-04](docs/evidence/) |
| M4 Cost guard | Matches independent reads; triggers on a low threshold; database stays paused | [m4-01](docs/evidence/m4-01-probe.txt), [m4-m5-02](docs/evidence/m4-m5-02-run-and-deploy.txt) |
| M5 Hygiene report | Matches a manual check; nothing modified | [m4-m5-02](docs/evidence/m4-m5-02-run-and-deploy.txt) |
| M6 Engineering | Shared module, 107 Pester tests with mocked Azure calls, PSScriptAnalyzer, required CI check | [m6-01](docs/evidence/m6-01-checks-and-republish.txt) |
| M7 Incidents | Three, each with a prediction, evidence and a report | [docs/incidents](docs/incidents/) |
| M8 Clean rebuild | Everything removed, then rebuilt from `main` alone: 12 resources, every check passing, the failed-job alert fired 4 min 50 s after a deliberate failure | [m8-01](docs/evidence/m8-01-clean-rebuild.txt) |

### Incidents

| Incident | What happened | Lesson |
|---|---|---|
| [m7-01](docs/incidents/m7-01-identity-loses-reader.md) Identity loses Reader | **My prediction was wrong.** No job failed: list calls returned empty, so every check reported clean | Prove a check can see before trusting "nothing found"; fixed with a read-access canary |
| [m7-02](docs/incidents/m7-02-keepwarm-drift.md) Keep-warm job mid-session | The 12:00 PM scheduled drift run caught it; the alert emailed with exactly 1 row | A redeploy would not have removed it (incremental deploys don't delete) |
| [m7-03](docs/incidents/m7-03-deleted-principal.md) Group deleted, role left behind | The access report flagged the orphaned assignment | Deleting a principal doesn't remove its roles; the group stayed restorable for 30 days |

## Repository structure

```text
.github/workflows/checks.yml     Lint and test on every PR (required on main)
infra/
  main.bicep, main.bicepparam    Subscription scope: resource group, roles, modules
  modules/automation.bicep       Account, runtime environment, diagnostic setting, schedules
  modules/alerts.bicep           Failed-job metric alert, finding log search alert
  job-schedules.psd1             Which runbook runs on which schedule (links are not in Bicep: see below)
  budget.bicep                   $5 budget (email from a gitignored *.local.bicepparam)
runbooks/                        One runbook per check; shared/LarkOps.ps1 is inlined at publish
scripts/
  Invoke-LarkChecks.ps1          PSScriptAnalyzer, Pester, Bicep lint and build
  Publish-LarkRunbook.ps1        Build, upload, publish, verify, then sync that runbook's schedule link
  Sync-LarkJobSchedules.ps1      Create missing links, remove duplicates, report unlisted ones
  Start-LarkRunbook.ps1          Start a job, wait (up to 30 min), print masked output; exit 0 only if Completed
tests/                           Pester 5 tests with mocked Azure calls
docs/                            plan, runbook, cost report, interview guide, evidence, incidents
```

## Deploy

**Prerequisites:** PowerShell 7, Azure CLI signed in as a subscription Owner (it creates role assignments and grants a
Graph permission), Bicep, Pester 5.7.1 and PSScriptAnalyzer 1.25.0. Nothing needs a secret pasted anywhere.

1. **Checks:** `./scripts/Invoke-LarkChecks.ps1` must end `ALL CHECKS PASSED`.
2. **Budget (once):** copy `infra/budget.example.bicepparam` to `infra/budget.local.bicepparam`, set the email, deploy
   `infra/budget.bicep` at subscription scope.
3. **Schedule start times:** a new Automation schedule must start at least 5 minutes in the future. On a fresh deploy,
   move any start time in `infra/main.bicepparam` that has passed to its next occurrence (M8 finding).
4. **What-if, then deploy** (from an empty subscription it creates exactly 12 resources):
   ```powershell
   az deployment sub what-if --location eastus --name lark-ops-main --template-file infra/main.bicep --parameters infra/main.bicepparam
   az deployment sub create  --location eastus --name lark-ops-main --template-file infra/main.bicep --parameters infra/main.bicepparam
   ```
5. **Publish** each runbook (this also links it to its schedule):
   `./scripts/Publish-LarkRunbook.ps1 -Name Invoke-LarkDriftCheck -Description 'Drift check, every 4 hours'`
6. **Graph permission** for the access report: grant the identity Microsoft Graph `Directory.Read.All`
   ([runbook](docs/runbook.md#grant-the-graph-permission)).
7. **Verify:** `./scripts/Start-LarkRunbook.ps1 -Name Invoke-LarkDriftCheck` and the other checks; run
   `Test-LarkFailure` and confirm the failed-job email.

**Why job links are not in Bicep:** publishing a runbook replaces its schedule links under new IDs
([m4-m5-02](docs/evidence/m4-m5-02-run-and-deploy.txt)), so a Bicep link name goes stale after any publish and the next
deploy would link the runbook twice. `infra/job-schedules.psd1` and `Sync-LarkJobSchedules.ps1` keep them instead.

## Security

- **Identity:** the account's system-assigned managed identity. No secrets, certificates or Run As accounts; local
  authentication disabled.
- **Least privilege:** Reader and Cost Management Reader at subscription scope, plus Microsoft Graph
  `Directory.Read.All` (read-only, needed to tell a deleted principal from a live one). No write permission anywhere;
  `Test-LarkIdentity` proves a write is refused.
- **Output hygiene:** runbooks mask GUIDs and never print subscription IDs, object IDs, emails or secrets. Every
  commit passes a leak check (GUIDs, 32-character hex IDs, emails, public IPs).
- **Change control:** `main` requires the `Lint and test` check; every deploy goes through a what-if gate.

## Testing

- `./scripts/Invoke-LarkChecks.ps1`: PSScriptAnalyzer (errors and warnings), **107 Pester tests** with **mocked**
  Azure calls (canned responses, not live Azure), Bicep lint and build. The same script runs in GitHub Actions.
- Live verification is in `docs/evidence/`: each check compared with an independent manual read, plus the incidents.

## Cleanup

Remove in this order (Microsoft: role assignments are not removed with a managed identity, and a diagnostic setting
should be deleted before its resource): the Graph app role assignment, the two subscription role assignments, the
diagnostic setting, then `rg-lark-ops`. Steps in the [runbook](docs/runbook.md#tear-down). Proven in
[m8-01](docs/evidence/m8-01-clean-rebuild.txt). The budget is subscription-scope and is deleted separately.

## Limitations

| Limitation | Why it matters | Possible improvement |
|---|---|---|
| The read-access canary reads only the Automation account | A narrower role that still allows that read would give empty lists for other resource types | A per-check minimum where "zero" is never normal |
| Azure Automation can hold a job in its queue (512 s and 908 s measured) | A manual check can take up to 30 minutes; Microsoft's SLA is 99.9% start within 30 minutes | A Hybrid Runbook Worker (a server to run and pay for) |
| The finding alert fires on every access report run | 4 standing findings (my account holds Owner and User Access Administrator directly) | Suppress accepted findings, or move my access to a group with PIM (Privileged Identity Management, just-in-time activation) |
| Runbook descriptions live only in Azure | After the M8 rebuild the 6 runbooks have no description | Keep descriptions in the repo (decided against for now) |
| Drift is detected, not prevented | Up to 4 hours plus 15 minutes before an email | Azure Policy or deployment stacks with deny settings |
| One subscription, one region | Matches the platform | Management-group scope for a real estate |

## Skills demonstrated

Azure Automation (runtime environments, schedules, job REST API), managed identities, Azure RBAC and least privilege,
Microsoft Graph application permissions, Azure Monitor metric and log search alerts, Log Analytics and KQL,
diagnostic settings, Bicep with what-if gates, Cost Management and budgets, PowerShell 7 with Pester and
PSScriptAnalyzer, GitHub Actions and rulesets, incident analysis with evidence. AZ-104 areas: identities and
governance, monitoring, and Azure resources.

More: [operations runbook](docs/runbook.md) · [cost report](docs/cost-report.md) ·
[interview guide](docs/interview-guide.md) · [plan and design notes](docs/plan.md)
