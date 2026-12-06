# Interview guide: larkspur-ops-automation

How I explain this project, backed by the evidence in this repo. It's a **personal portfolio project** for a
fictional company, built and operated in my own Azure subscription; I describe it that way and never as production
work for an employer.

## 3–5 minute walkthrough

1. **Problem (30 s).** I'd built a Larkspur platform on Azure, and its own incidents showed the operations checks
   were manual: a portal edit nobody noticed (INC-008), a free database that nearly ran out of allowance (INC-010), no
   access review, cost checked by hand.
2. **What I built (60 s).** An Azure Automation account with a system-assigned managed identity and four PowerShell 7.6
   runbooks on schedules: access report weekly, drift check every 4 hours, cost guard daily, hygiene report weekly.
   They only read, write one line per finding to their output, and two alerts email me: one when a check finds
   something, one when a job fails.
3. **How it's built (60 s).** Bicep for everything, deployed through a what-if gate; runbooks published by my own
   script because source control doesn't support PowerShell 7.6 runtimes; a shared module inlined at publish; 107
   Pester tests with mocked Azure calls; a required GitHub check on `main`.
4. **How I proved it (60 s).** Each check compared with an independent manual read; three planned incidents; then I
   deleted everything and rebuilt from `main` alone: 12 resources, every check passing, and the failed-job alert
   emailing 4 minutes 50 seconds after a deliberate failure.
5. **The best lesson (30 s).** When I removed the identity's Reader role I predicted a 403 and a failed job. Instead
   every check reported "all clear": Azure returns an empty list, not an error, for list calls you can't read. I
   added a read-access canary so a lost role now fails loudly.

## 10-minute deep dive

| Topic | What I'd show | Evidence |
|---|---|---|
| Identity and access | Managed identity, Reader + Cost Management Reader at subscription, Graph `Directory.Read.All`; `Test-LarkIdentity` proving a write is refused | m1-03, m2-02 |
| The silent failure | Wrong prediction, two hypotheses tested, the empty-list finding, the canary, the alert firing and resolving for all 4 runbooks | [m7-01](incidents/m7-01-identity-loses-reader.md) |
| Drift detection | Real session: clean 0, injected 2, restored 0; then a hand-made keep-warm job caught by the scheduled run | m3-04, [m7-02](incidents/m7-02-keepwarm-drift.md) |
| Why links aren't in Bicep | Publishing replaces a runbook's schedule links under new IDs; the what-if gate caught 4 unexpected creates | m4-m5-02 |
| Alerting choices | Metric alert for failures (a failed job wrote no Error-stream row in Log Analytics), log search alert for findings | m2-08 |
| Clean rebuild | The proof found a real bug: schedule start times in the past would have failed a rebuild | m8-01 |
| Cost | About $0.01/day; a session for testing cost $0.148 against a $0.25 approval | [cost report](cost-report.md) |

## Design decisions and alternatives

| Decision | Alternative | Why I chose it |
|---|---|---|
| Azure Automation | Azure Functions, Logic Apps | Scheduled PowerShell with a managed identity and job history, free under 500 minutes; Functions adds a storage account and app plan; Logic Apps is awkward for this logic |
| System-assigned managed identity | Run As account, service principal with a secret | Run As is retired; no secret to store or rotate |
| Read-only checks | Auto-remediation | A wrong automatic fix is worse than an email; fixes go through the pipeline |
| Metric alert for failed jobs | Log alert on the Error stream | A failed job's exception appeared only on the job record, not as an Error row (m2-08) |
| Links kept by a script | Job schedules in Bicep | Publishing gives links new IDs, so Bicep names go stale (m4-m5-02) |
| Shared module inlined at publish | Runtime environment package | Runtime environments only add packages from a storage account |
| Evidence file for every step, linked from the docs | Screenshots or claims without output | Each claim links to the output that proves it, corrections included |

## Most difficult problem

The m7-01 silent failure. I expected a 403; five drift runs passed. I checked my own assumptions in order: was the
role really removed (activity log: yes), did another scope still grant read (no), was it propagation (no, 13+
minutes). Then I ran the checks that need Reader: the cost guard reported "database not found" and the access report
saw zero assignments. The cause was list filtering: HTTP 200 with an empty list. The fix was a single-resource read
that is refused outright, tested with the role still removed, then the role restored through the same Bicep gate.

## Troubleshooting example with evidence

**m7-03, deleted group.** I created an empty group, gave it Reader on a resource group and deleted it. The role
assignment stayed (Microsoft documents this). My first role assignment failed with `PrincipalNotFound` even with the
principal type set: the group hadn't replicated yet, so I added a retry. The access report then flagged the orphan as
medium, the row reached Log Analytics in 2 minutes and the alert emailed a minute later. Entra had kept the group
restorable for 30 days, so cleanup deleted the assignment and purged the group.

## Security and cost

- No secrets anywhere: managed identity, local authentication disabled, outputs mask IDs, a leak check before every
  commit.
- Least privilege proven by a refused write; the Graph permission is read-only and removed at teardown.
- About $0.01/day; budgets and the cost guard watch for anything that grows.

## What I'd change for production

- Move my own Owner and User Access Administrator to a group with PIM (Privileged Identity Management), which would
  also clear the 4 standing findings.
- Per-check minimums so a narrower role can't produce empty "clean" results again.
- Keep runbook descriptions and every Azure-only setting in the repo.
- Deploy and publish from the pipeline with a federated identity instead of my admin PC.
- Management-group scope for more than one subscription.

## Likely questions

**Why not just use Azure Policy?** Policy prevents or flags configuration at deploy time; it can't tell me my free
database allowance is burning, who holds Owner, or that a role assignment's principal was deleted. I'd use both.

**How do you know a check isn't silently broken?** Every check first reads a resource that must exist and fails if it
can't (m7-01), and any failed job emails me within about 5–7 minutes. The clean rebuild ran every check end to end.

**What happens when Azure Automation is slow?** Jobs can queue: I measured 512 and 908 seconds. Microsoft's SLA is
99.9% of jobs starting within 30 minutes, so my start script waits up to 30 minutes and I read the job itself rather
than trusting a timeout.

**What would you do differently?** Store everything Azure-only in the repo from day one (the rebuild showed runbook
descriptions don't survive), and test "what does a list return without permission" before predicting an outcome.

**How much of this is your own work?** I used an AI assistant to propose designs and draft scripts and documents. I
approved every design decision and every Azure change, ran every step in my own subscription, and reviewed the output;
every script ran against stubbed commands first and then real Azure, and that output is kept as evidence. I can
explain and change any part of it.
