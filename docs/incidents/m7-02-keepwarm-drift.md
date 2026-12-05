# M7-02: a hand-made keep-warm job appears during a session

| | |
|---|---|
| Date | 12-05-2026, 11:15 AM to 1:09 PM EST (session about 11:05 AM to 1:05 PM) |
| Type | Planned lab incident (M7): drift injected outside the template during a live Larkspur session |
| Severity | Medium: a keep-warm job is how INC-010 kept the free database from pausing and burned its monthly allowance |
| Status | Resolved; session torn down and verified |
| Evidence | [`docs/evidence/m7-02-inc-keepwarm-drift.txt`](../evidence/m7-02-inc-keepwarm-drift.txt) |

## Summary

During a Larkspur session I created `job-lark-keepwarm` by hand, outside the platform template: the INC-010 pattern
coming back. Nothing ran a check on purpose. The **12:00 PM scheduled** drift check reported exactly one medium finding,
the row reached Log Analytics 43 seconds later, and the finding alert emailed at 12:16 PM with a count of 1. I deleted
the job (a redeploy would not have), confirmed the check was clean again, and tore the session down.

To keep it safe and free, the injected job used Microsoft's public quickstart image with a **manual** trigger and was
never started: 0 executions, so it ran nothing and did not wake the database. A real recurrence would be on a schedule.

## Timeline (EST)

| Time | Event |
|---|---|
| 11:15 AM | Drift check on the clean deploy: `findings=0 checked=4 session=running`. |
| 11:15:43 AM | `job-lark-keepwarm` created in `cae-lark` (manual trigger, tagged `costCenter` because policy denies untagged resources). |
| 12:00:17 PM | Scheduled drift run created; queued 86 s, ran 13 s. |
| 12:01:56 PM | `LARK-FINDING check=drift severity=medium resource=job-lark-keepwarm detail=keep-warm job present...`, `findings=1 checked=5`. |
| 12:02:39 PM | The row is in `log-lark`. |
| 12:15:23 PM | Job deleted (0 executions before the delete). |
| 12:16:29 PM | Finding alert **Fired**, metric value 1. |
| 12:30:45 PM | Drift check clean again: `findings=0 checked=4`. This job waited **908 s** in Azure's queue. |
| 12:32 PM | Teardown workflow started. |
| 1:08 PM | Independent check: `rg-lark-app` 0 resources, `rg-lark-app-infra` gone, drift check `session=none`. |

## Detection

The scheduled check compares every app and job in `rg-lark-app` with the template's list; a name containing
`keepwarm` is reported as medium with the INC-010 reason. Time from creation to email: about 61 minutes, almost all of
it waiting for the 4-hour schedule. Worst case with this schedule is about 4 hours plus the alert's 15 minutes; a
session lasts a few hours, which is why the check runs every 4 hours rather than daily (M3 decision).

## Root cause

A resource created outside the pipeline. In this lab it was me, on purpose. The platform template does not define a
keep-warm job, and incremental deployments never delete resources they don't define, so the next deploy would have
left it in place.

## Remediation

Deleted the job directly (`az containerapp job delete`), confirmed only the template's 3 jobs remained, and confirmed
the drift check was clean. The teardown then removed the whole session, and an independent check verified it.

## What did not go well

- **Azure's job queue.** The confirming drift check waited 908 s before it started; the script on my PC stopped
  waiting at 900 s and reported FAIL while the job was about to run. Reading the same job afterwards showed it
  Completed and clean. Microsoft's SLA is that 99.9% of Automation jobs start within 30 minutes and you can't choose
  the worker, so `Start-LarkRunbook.ps1` now waits up to 1,800 s. Faster starts would need a Hybrid Runbook Worker,
  which the plan rules out.
- **Checks run too early.** Four detection runs before 12:00 PM and one after-teardown check one minute into the
  teardown. All read-only; the evidence labels them.

## Interview talking point

"I created a keep-warm job by hand mid-session, the same pattern that caused a cost incident on the platform. My
scheduled drift check caught it on its own at noon, the finding was in Log Analytics in under a minute, and the alert
emailed with exactly one row. A redeploy would not have removed it because incremental deployments don't delete, so the
fix was a direct delete, verified by a clean check. The one surprise was a 15-minute queue in Azure Automation, which I
handled by reading the job directly instead of trusting the script's timeout."
