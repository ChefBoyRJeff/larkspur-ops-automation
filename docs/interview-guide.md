# Interview guide

How I talk about this project in an interview. It's a personal project for a fictional company, Larkspur Logistics, built and run in my own Azure subscription, so I describe it as hands-on project work, never as production work for an employer. The proof is in [`evidence/`](evidence/) and the [incident reports](incidents/).

## The 30-second version
I automated the operations checks for my Larkspur platform on Azure. Four PowerShell runbooks in Azure Automation run on schedules under a managed identity: an access review, a drift check, a cost guard and a hygiene report. They only read, write one line per finding, and two alerts email me when a check finds something or fails. It's all Bicep behind a what-if gate, with 107 Pester tests and a required CI check. The best lesson came from a prediction I got wrong: when I took the identity's read access away, nothing failed. Every check reported all clear, so I added a canary that makes a lost role fail loudly.

## 3-5 minute walkthrough
Problem (30 s). My Larkspur platform's own incidents showed that its operations checks were manual. A portal edit went unnoticed until requests failed (INC-008), the free database nearly ran out of allowance with about 7 hours of warning (INC-010), nobody reviewed who held which role, and cost was checked by hand.

What I built (60 s). An Azure Automation account with a system-assigned managed identity and four PowerShell 7.6 runbooks: the access report weekly, the drift check every 4 hours, the cost guard daily, and the hygiene report weekly. They only read. Each writes one line per finding to its output, the output goes to Log Analytics, and two alerts email me: a log search alert when there's a finding, and a metric alert when a job fails.

How it's built (45 s). Bicep for everything, deployed through a what-if gate. Runbooks are published by my own script, because source control doesn't support PowerShell 7.6 runtime environments. A shared module is inlined at publish. There are 107 Pester tests with mocked Azure calls, and a required GitHub check on `main`.

How I proved it (60 s). I compared each check with an independent manual read and ran three planned incidents. Then I deleted everything and rebuilt from `main` alone. Every check passed, and the failed-job alert emailed 4 minutes 50 seconds after a deliberate failure. The rebuild also found a real bug: schedule start times in the past would have failed any rebuild.

The lesson (45 s). When I removed the identity's Reader role, I predicted a 403 and a failed job. Instead, every check reported all clear. Azure answers a list call you can't read with HTTP 200 and an empty list, not an error. Now every check first reads its own Automation account, which is refused outright without the role. With the role still removed, all 4 checks failed and all 4 alerts fired.

## 10-minute deep dive (pick by audience)
| Minutes | Topic | Show |
|---|---|---|
| 0-2 | Architecture: account, identity, schedules, the two alerts | README diagram |
| 2-4 | The silent failure: wrong prediction, the hypotheses I ruled out, the canary | [m7-01](incidents/m7-01-identity-loses-reader.md) |
| 4-5 | Drift detection in a real session, then the keep-warm job caught by a scheduled run | m3-04, [m7-02](incidents/m7-02-keepwarm-drift.md) |
| 5-6 | Alert design: ingestion-time window for findings, metric alert for failures | `infra/modules/alerts.bicep`, m2-08 |
| 6-7 | Why job links aren't in Bicep | m4-m5-02 |
| 7-8 | The clean rebuild and the schedule start time bug | [m8-01](evidence/m8-01-clean-rebuild.txt) |
| 8-9 | Running it: first scheduled day, the 12-07 email I thought was missing, cost | [m2-09](evidence/m2-09-first-scheduled-run.txt), [check](evidence/check-2026-12-10.txt), [cost report](cost-report.md) |
| 9-10 | What I'd change for production | README limitations |

## Problems worth telling (situation, action, result)
| Story | What happened | What I did | Result |
|---|---|---|---|
| A check that couldn't see said "all clear" | With Reader removed, 5 drift runs completed and reported nothing | Ruled out the role still applying, another scope granting read, and propagation; then saw `database=not-found` and `checked=0` | A read-access canary in every check; all 4 then failed and alerted ([m7-01](incidents/m7-01-identity-loses-reader.md)) |
| Drift nobody asked about | A hand-made keep-warm job appeared mid-session | Let the 12:00 PM scheduled run find it, with no manual check | 1 medium finding, the row in Log Analytics in 43 s, an email with a count of 1 ([m7-02](incidents/m7-02-keepwarm-drift.md)) |
| A role outlives its principal | Deleted a group that held Reader | The access report flagged the orphaned assignment | Removed it and purged the group; the deleted-principal rule proven on real data ([m7-03](incidents/m7-03-deleted-principal.md)) |
| My own check lied about logs | The first scheduled-run check said 0 log rows while the alert had fired on 7 | Found that schedule-started jobs have a 96-character resource name, not the job ID | Matched on `properties.jobId`; 18 rows for 9 jobs ([m2-09](evidence/m2-09-first-scheduled-run.txt)) |
| A missing email that wasn't a missing alert | On 12-10 my mailbox had no 12-07 email for the access report's findings | Read the rows' ingestion times, then Azure's alert history | The alert had fired at 7:14:43 AM; I most likely deleted the email. The record is the alert history, not the inbox ([check](evidence/check-2026-12-10.txt)) |

## Questions I expect
**Q: Why Azure Automation and not Azure Functions or Logic Apps?**
Scheduled PowerShell with a managed identity and job history, free under 500 minutes a month. Functions would add a storage account and an app plan, and Logic Apps is awkward for this much logic. The project has cost $0.08 so far, all of it the two alerts.

**Q: Why a managed identity?**
Run As accounts are retired, and a service principal with a secret means a secret to store and rotate. The system-assigned identity has no secret, local authentication is off, and the identity's lifecycle is tied to the account. One catch I documented: deleting the identity doesn't remove its role assignments, so teardown removes them first.

**Q: How do you know a check isn't silently broken?**
Every check first reads a resource that must exist and fails if it can't (m7-01), and any failed job emails me, measured at 4 minutes 50 seconds to 7 minutes. I also don't treat my inbox as the record. On 12-10 I thought a 12-07 finding email was missing, and Azure's alert history showed the alert had fired at 7:14:43 AM, so the runbook says to read the rows and the alert history, not just the email.

**Q: Why not just use Azure Policy?**
Policy prevents or flags configuration. It can't tell me my free database allowance is burning, who holds Owner, or that a role assignment's principal was deleted. I'd use both: Policy to prevent drift, these checks for everything Policy can't see.

**Q: Why read-only? Why not fix things automatically?**
A wrong automatic fix is worse than an email. In m7-02, the right fix was deleting a hand-made job, but a check can't know whether someone made it on purpose. Fixes go through the pipeline or a pull request, where a person decides.

**Q: Why are the finding alert and the failed-job alert different types?**
Findings are rows in Log Analytics, so that's a log search alert. It filters on ingestion time over the last 15 minutes, because rows arrive 1 to 4 minutes after the event, and filtering on event time would miss or double-count late rows. Failures use the `TotalJob` metric with `Status = Failed`, because in M2 a failed job's exception showed up only on the job record and never as an Error row in Log Analytics.

**Q: What happens when Azure Automation is slow?**
Jobs can wait in Azure's queue: I measured 512 and 908 seconds. Microsoft's SLA is 99.9% of jobs starting within 30 minutes, so my start script waits up to 30 minutes, and I read the job itself rather than trusting a timeout.

**Q: How much of this is your own work?**
I used an AI assistant to propose designs and draft scripts and documents. I approved every design decision and every Azure change, ran every step in my own subscription, and reviewed the output. Every script ran against stubbed commands first and then against real Azure, and that output is kept as evidence. I can explain and change any part of it.

## Practice (answer out loud, without notes)
1. Walk me through what happens between a drift being introduced and the email arriving.
2. Your access report says `checked=0`. What do you do?
3. You publish a fixed runbook. What else changes, and how do you make sure the schedule still runs it?
4. Why would `az deployment sub create` link a runbook twice?
5. The finding email didn't come on Monday morning. How do you find out whether the checks ran?
6. How would you run this for 20 subscriptions?
7. The cost report says a session cost $0.148, and later you said that number was wrong. What happened?

### Model answers
Check your own answers against these. Don't memorize them; an answer recited word for word sounds rehearsed.

**1. Drift to email.** The drift check runs every 4 hours, so the worst case is up to 4 hours before a run, plus the queue wait (usually 30 to 90 seconds), the run itself, and 1 to 4 minutes for the row to reach Log Analytics. Then the finding alert's next 15-minute evaluation sends the email. In m7-02, the job was created at 11:15 AM, the 12:00 PM run found it, the row arrived 43 seconds after the finding, and the email came at 12:16 PM.

**2. `checked=0`.** Treat it as "the check can't see", not "nothing to report". In m7-01 that was exactly the symptom of a missing Reader role. Since the canary, the check would fail instead, but I'd still run `az role assignment list --assignee <identity> --all` and compare it with the template. If Reader is missing, restore it by redeploying `main.bicep` through what-if, which should show exactly 1 create.

**3. Publishing a fix.** Publishing replaces the runbook's schedule links under new IDs. My publish script verifies the published text matches the build, then runs `Sync-LarkJobSchedules.ps1` for that runbook, which creates a missing link, removes duplicates, and reports any link not listed in `job-schedules.psd1`. Then I run the check once by hand and compare it with the last result.

**4. Linking twice.** If the links lived in Bicep, the template would name each link. After any publish, the real link has a new ID, so the next deploy would see its own link as missing and create it again, and the runbook would run twice per schedule. My what-if gate caught 4 unexpected creates for exactly this reason, which is why links are kept by a script instead.

**5. No Monday email.** First read the rows: the runbook has a KQL query for `LARK-FINDING` and `LARK-SUMMARY` rows in `log-lark`. If the rows are there, check Monitor > Alerts for whether the alert fired. That's how I found the 12-07 firing at 7:14:43 AM that I'd thought was missing. If there are no rows, check the jobs in the Automation account; the failed-job alert should have emailed if a job failed.

**6. Twenty subscriptions.** Management-group scope for the identity's Reader and Cost Management Reader, and checks that loop over subscriptions. The access report would need the most care, since findings multiply. I'd deploy and publish from a pipeline with a federated identity instead of my PC, and keep everything that's Azure-only today, like runbook descriptions, in the repository.

**7. The $0.148.** I read the daily cost for 12-05 from the portal and credited all of it to that day's session. But Cost Management's daily granularity uses UTC days, and the M3 session I ran late on 12-04 Eastern was already 12-05 in UTC. So $0.148 is both sessions together. I wrote the correction into the cost report instead of quietly changing the number.

## Honest limits
- It's a personal project against a fictional company's platform, in one subscription and one region.
- I deploy and publish from my own PC, not a pipeline.
- The access report fires on standing findings for my own account every week.
- The daily cost query was throttled on 12-10, so the UTC-day explanation rests on Microsoft's documentation and the session times.

## AZ-104 objectives this covers
| Area | Where | AZ-104 domain |
|---|---|---|
| Managed identities, Azure RBAC, least privilege, interpreting empty results versus 403 | `infra/main.bicep`, [m7-01](incidents/m7-01-identity-loses-reader.md), [m7-03](incidents/m7-03-deleted-principal.md) | Manage Azure identities and governance |
| Budgets, Cost Management, tags | Cost guard, hygiene report, [cost report](cost-report.md) | Manage Azure identities and governance |
| Azure Monitor metric and log search alerts, action groups, diagnostic settings, KQL | `infra/modules/alerts.bicep`, [runbook](runbooks/operations.md) | Monitor and maintain Azure resources |
| Bicep, what-if, resource groups, deployment at subscription scope | `infra/`, [m8-01](evidence/m8-01-clean-rebuild.txt) | Deploy and manage Azure compute resources |
