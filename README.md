# larkspur-ops-automation

Scheduled, read-only operations checks for my Larkspur Logistics Azure platform (Larkspur is a fictional company I use for my personal projects). Four PowerShell runbooks in Azure Automation check who holds which role, whether the platform drifted from its template, how fast the free database allowance is burning, and what's untagged or orphaned. They run on schedules under a managed identity, report one line per finding, and email me when a check finds something or fails to run. Everything is deployed with Bicep, tested with Pester, and was proven with three planned incidents and a full teardown and rebuild.

> **Status:** done (M0 to M8, 11-22-2026 to 12-07-2026) and running. A read-only check on 12-10-2026 found all 6 runbooks published, all 4 schedules linked, and 27 of 27 jobs since 12-07 completed. The identity still holds only Reader, Cost Management Reader and one Graph permission, and the project has cost $0.08 in total ([check](docs/evidence/check-2026-12-10.txt)).

| Check | Runs | Looks for | Proven by |
|---|---|---|---|
| Access report | Mondays 7:00 AM | Owner or User Access Administrator held by anyone, roles whose principal no longer exists, roles assigned straight to a user | 31 assignments matched a manual listing; a deleted group's leftover role caught on real data ([m7-03](docs/incidents/m7-03-deleted-principal.md)) |
| Drift check | Every 4 hours | The platform's identity, scaling and keep-warm settings against the template | Clean 0, injected 2, restored 0 in a real session; a hand-made keep-warm job caught by a scheduled run ([m7-02](docs/incidents/m7-02-keepwarm-drift.md)) |
| Cost guard | Daily 6:00 AM | Free SQL allowance running low, the database awake too long, budgets at 50% or 100% | Matched independent reads; a 1% test threshold gave exactly the expected finding |
| Hygiene report | Mondays 7:30 AM | Unattached disks, unused public IPs, missing `costCenter` tags, empty groups, budgets for deleted groups | 7 findings matched a manual check exactly |

## Why I built it

My [Larkspur platform](https://github.com/ChefBoyRJeff/larkspur-azure-platform) worked, but every operations check was manual, and its own incidents showed what that cost. A portal edit went unnoticed until requests failed (INC-008). The free database's only warning gave about 7 hours before a month-long lockout (INC-010). Nobody reviewed who held which role, cost was checked by hand, and leftover groups and budgets were found by accident. Each check here closes one of those gaps.

Every check only reports. None changes or deletes anything, because a wrong automatic fix is worse than an email. Fixes still go through the pipeline or a pull request.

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

The Automation account runs on the Basic tier with a PowerShell 7.6 runtime environment. It uses only its system-assigned managed identity: local authentication is off, and there are no Run As accounts or stored credentials. Job logs and output go to the platform's `log-lark` workspace, which has a 0.1 GB/day cap. Two alerts send email through the platform's existing action group, and a $5 budget watches `rg-lark-ops`.

## How a check reports

Every runbook writes one line per finding and a closing summary, with no IDs, emails or secrets:

```text
LARK-FINDING check=<name> severity=<low|medium|high> resource=<name> detail=<text>
LARK-SUMMARY check=<name> findings=<n> checked=<n> ...
```

The finding alert is a log search on `LARK-FINDING` rows that arrived in the last 15 minutes. It filters on ingestion time, not on when the job wrote the row, because rows reach the workspace 1 to 4 minutes after the event, and a late row would otherwise be missed or counted twice. Failed jobs use a metric alert instead. In M2, a failed job's exception showed up only on the job record and never as an Error row in Log Analytics, so a log alert on errors would never have fired.

## The silent failure

The most useful thing this project taught me came from a prediction I got wrong. In M7 I removed the identity's Reader role and expected a 403 and a failed-job email. Instead, five drift runs completed and reported nothing wrong. The cost guard said the database didn't exist, and the access report saw zero role assignments. Azure doesn't refuse a list call you can't read. It answers HTTP 200 with an empty list, so every check reported all clear while it could see nothing.

The fix is a canary. Before trusting any list, each check reads one resource that must exist, its own Automation account, and that read is refused outright without the role. Retested with Reader still removed, all 4 checks failed, the failed-job alert fired for each, and all 4 resolved after I restored the role through the same Bicep what-if gate ([m7-01](docs/incidents/m7-01-identity-loses-reader.md)).

## Proving it

| Milestone | Result | Evidence |
|---|---|---|
| M1 Platform | Account in Bicep, what-if shows no change, the identity reads and is refused writes | [m1-01 to m1-08](docs/evidence/) |
| M2 Access report | Findings match a manual listing; the failed-job alert proven end to end; first scheduled day 9 of 9 jobs completed and logged | [m2-01 to m2-09](docs/evidence/) |
| M3 Drift check | Clean, injected and restored in a real session | [m3-01 to m3-04](docs/evidence/) |
| M4 and M5 Cost guard and hygiene | Match independent reads; the database stays paused; nothing modified | [m4-01](docs/evidence/m4-01-probe.txt), [m4-m5-02](docs/evidence/m4-m5-02-run-and-deploy.txt) |
| M6 Engineering | Shared module, 107 Pester tests with mocked Azure calls, PSScriptAnalyzer, a required CI check | [m6-01](docs/evidence/m6-01-checks-and-republish.txt) |
| M7 Incidents | Three planned incidents, each with a prediction, evidence and a report | [incidents](docs/incidents/) |
| M8 Clean rebuild | Everything removed, then rebuilt from `main` alone: every check passing, and the failed-job alert emailed 4 min 50 s after a deliberate failure | [m8-01](docs/evidence/m8-01-clean-rebuild.txt) |

The rebuild found a real bug. A new Automation schedule must start at least 5 minutes in the future, so the start times in my parameter file would have failed any rebuild once they were in the past. The [runbook](docs/runbooks/operations.md) now covers moving them forward before a fresh deploy.

It also showed why job schedule links aren't in Bicep. Publishing a runbook replaces its schedule links under new IDs, so a Bicep link name goes stale after any publish, and the next deploy would link the runbook twice. My what-if gate caught 4 unexpected creates before that happened. Now `infra/job-schedules.psd1` lists the links and `Sync-LarkJobSchedules.ps1` keeps them.

## Incidents

| Incident | What happened | What I took from it |
|---|---|---|
| [m7-01](docs/incidents/m7-01-identity-loses-reader.md) Identity loses Reader | My prediction was wrong: no job failed, list calls returned empty, and every check reported clean | Prove a check can see before trusting "nothing found" |
| [m7-02](docs/incidents/m7-02-keepwarm-drift.md) Keep-warm job mid-session | The 12:00 PM scheduled drift run caught it, and the alert emailed with exactly 1 row | Incremental deploys don't delete, so a redeploy wouldn't have removed it |
| [m7-03](docs/incidents/m7-03-deleted-principal.md) Group deleted, role left behind | The access report flagged the orphaned assignment | Deleting a principal doesn't remove its roles; remove roles first |

## Since go-live

The first scheduled day, 12-07-2026, ran 9 jobs, all completed. They waited 34 to 124 seconds in Azure's queue, and their rows reached `log-lark` within 2.2 minutes ([m2-09](docs/evidence/m2-09-first-scheduled-run.txt)). By 12-10, 27 of 27 jobs since 12-07 had completed. The cost guard still shows the database paused with 99,003 free vCore-seconds left, and the drift check reports `session=none` because no Larkspur session is deployed.

The 12-10 check also taught me where the record lives. Only one 12-07 finding email was still in my mailbox, the 7:44 AM one for the hygiene report, so at first it looked like the access report's findings had sent nothing. The rows said otherwise: they reached the workspace at 7:03 AM, and Azure's alert history shows the finding alert fired at 7:14:43 AM. I most likely deleted that email. The alert history and the rows are the record, not my inbox, and the runbook now says to check them ([check](docs/evidence/check-2026-12-10.txt)).

## Cost and security

Cost Management shows $0.0792 for `rg-lark-ops` from 11-22-2026 through 12-10-2026, all of it the two alerts. Automation stays at $0.00 inside the free 500 minutes a month. That works out to about $0.015 a day since the 12-06 rebuild, roughly $0.45 a month, under the $1.00 a month I approved for both alerts. Details, including a correction to my 12-04 figures, are in the [cost report](docs/cost-report.md).

The identity has Reader and Cost Management Reader at subscription scope, plus Microsoft Graph `Directory.Read.All`, which the access report needs to tell a deleted principal from a live one. It has no write permission anywhere, and `Test-LarkIdentity` proves a write is refused. The runbooks mask GUIDs and never print subscription IDs, object IDs, emails or secrets. `main` requires the `Lint and test` check, and every deploy goes through a what-if gate.

## Repository layout

| Path | Contents |
|---|---|
| `.github/workflows/checks.yml` | Lint and test on every PR (required on `main`) |
| `infra/` | `main.bicep` and `main.bicepparam` (subscription scope), `modules/automation.bicep` (account, runtime, diagnostic setting, schedules), `modules/alerts.bicep`, `job-schedules.psd1`, and the $5 budget |
| `runbooks/` | One runbook per check; `shared/LarkOps.ps1` is inlined at publish |
| `scripts/` | `Invoke-LarkChecks.ps1` (PSScriptAnalyzer, Pester, Bicep lint and build), `Publish-LarkRunbook.ps1`, `Sync-LarkJobSchedules.ps1`, `Start-LarkRunbook.ps1` |
| `tests/` | Pester 5 tests with mocked Azure calls |
| `docs/` | [Operations runbook](docs/runbooks/operations.md) (build, run, troubleshoot, tear down), [cost report](docs/cost-report.md), [incidents](docs/incidents/), the original [plan](docs/plan.md), the [interview guide](docs/interview-guide.md), and [evidence](docs/evidence/) for every step |

## Limitations

- The canary reads only the Automation account. A narrower role that still allowed that one read would give empty lists for everything else. A per-check minimum, where zero is never normal, would close that.
- Azure Automation can hold a job in its queue (512 s and 908 s measured). Microsoft's SLA is 99.9% of jobs starting within 30 minutes, so a manual check can take that long.
- The access report fires the finding alert every week on standing findings. The 12-07 run had 4 for my own account: Owner and User Access Administrator, each held directly. I removed the User Access Administrator assignment on 12-09, so I expect 2 on the next run; I haven't seen that run yet. Moving Owner to a group with PIM (Privileged Identity Management, just-in-time activation) would clear the rest.
- Drift is detected, not prevented: up to 4 hours plus 15 minutes before an email. Azure Policy or deployment stacks with deny settings would prevent it.
- Runbook descriptions live only in Azure, so they didn't survive the rebuild.
- I deploy and publish from my own PC. A pipeline with a federated identity would be the production version.
- One subscription and one region, matching the platform.

Everything runs in my own Azure subscription, against a fictional company's platform.
