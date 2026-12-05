# M7-01: the Automation identity loses its Reader role

| | |
|---|---|
| Date | 12-05-2026, 9:43 AM to 10:41 AM EST |
| Type | Planned lab incident (M7): access removed on purpose, in a lab subscription |
| Severity | Sev2 in practice: every scheduled check reported "all clear" while it could see nothing |
| Status | Resolved; prevention deployed and tested |
| Evidence | [`docs/evidence/m7-01-inc-identity-loses-reader.txt`](../evidence/m7-01-inc-identity-loses-reader.txt) |

## Summary

The Automation account's managed identity lost its subscription **Reader** role. The plan predicted the checks would
fail with HTTP 403 and the failed-job alert would fire. **That prediction was wrong.** Azure answered the checks' list
calls with HTTP 200 and an empty list, so every check reported nothing wrong: a silent failure. The fix makes each
check read one resource that must exist (its own Automation account) before it trusts any list. Retested with
Reader still removed, all 4 checks failed, the failed-job alert fired for each, and all 4 resolved after Reader was
restored through Bicep.

## Timeline (EST)

| Time | Event |
|---|---|
| 9:43:20 AM | Reader assignment at subscription scope deleted (activity log: `roleAssignments/delete` Succeeded). Cost Management Reader kept. |
| 9:44 to 9:56 AM | 5 drift-check runs: all **Completed**, `session=none`. Prediction not met. |
| 10:03 AM | Diagnosis: the identity has only Cost Management Reader at every scope (CLI and ARM API agree); the removal applied. |
| 10:06 to 10:09 AM | Cost guard: Completed, `database=not-found`. Access report: Completed, `checked=0`. Test-LarkIdentity: 11 resource groups visible, write refused. |
| 10:16:27 AM | Finding alert fires for the cost guard's "database not found" finding: the only signal, with the wrong cause. |
| 10:17 AM | Prevention published to all 4 checks (local checks: 107 passed). |
| 10:18 to 10:21 AM | All 4 checks: **Failed**, `cannot read its own Automation account (HTTP 403)`. |
| 10:25:42 to 44 AM | Failed-job alert **Fired** for all 4 runbooks. |
| 10:26:13 AM | Reader restored by the gated Bicep deploy (what-if: 1 create, 0 deletes). |
| 10:27 AM | First drift check after the deploy: Completed (read access back 1.7 min after the deploy started). |
| 10:28 AM, 10:32 AM | Access report: 31 checked, 4 findings (the m2-03 baseline). Cost guard: `database=Paused`, 0 findings. |
| 10:40:41 to 44 AM | Failed-job alert **Resolved** for all 4 runbooks. |

## Detection

- **Before the fix:** not detected as an access problem. The failed-job alert could not fire, because no job failed.
  The finding alert fired 33 minutes after the change, but only by luck: the cost guard turns "no SQL server" into a
  finding. The finding named the wrong cause ("database not found"). The other checks were silent.
- **After the fix:** the failed-job alert fired 4 to 7 minutes after the failed runs, once per runbook.

## Root cause

- **Trigger:** the identity's Reader role was removed (deliberately, for this exercise).
- **Underlying cause:** the checks assumed a missing permission returns an error. For list calls, Azure filters the
  results to what the caller can read and returns HTTP 200 with an empty list. This was observed here, not taken
  from documentation. Cost Management Reader still grants `subscriptions/resourceGroups/read`
  ([Microsoft Learn, built-in roles](https://learn.microsoft.com/azure/role-based-access-control/built-in-roles/management-and-governance#cost-management-reader)),
  so a resource-group-level smoke test (Test-LarkIdentity) also kept passing.
- **Why the design missed it:** every check's "clean" result looks the same whether there is nothing to report or
  nothing visible. No check verified that it could see anything at all.

## Remediation

Reader was restored the way it was first granted, through `infra/main.bicep` and the what-if gate: exactly one
create (the Reader assignment), no deletes. Nothing was granted by hand, so the template stays the source of truth.

## Prevention

- `Assert-LarkReadAccess` in `runbooks/shared/LarkOps.ps1`: every check first GETs `rg-lark-ops/aa-lark-ops` and
  throws if the response is not 200. A direct read of one resource was refused with 403 in this test, not filtered.
  Cost Management Reader has no `Microsoft.Automation` actions, so with Reader gone this read fails.
- The access report also fails when it sees no role assignments at all: its own assignment is always in the list.
- Tests: 5 new Pester tests (a refused read for each check, plus the empty access list). Total 107 passed.
- Proven in Azure with Reader still removed: 4 of 4 checks Failed, 4 of 4 alert series fired and resolved.

## What went well

- The what-if gate made the restore a one-resource change with nothing else touched.
- The evidence is in the log as it happened, including the wrong prediction and the wrong second hypothesis.

## What did not

- The plan's prediction ("fails with 403") was not checked against how list calls behave without permission.
- The first test script recorded the runs but not its conclusion; the finding was added to the evidence afterwards.

## Limitations

- The canary proves the identity can read the Automation account. A narrower role that still allows that read but
  not, say, `Microsoft.Sql` would again give empty lists for those checks. A per-check sanity minimum (like the
  access report's) is the general fix; it is not added for the other checks, because their "zero" is a normal result.
- The test runbooks Test-LarkIdentity and Test-LarkFailure have no canary; they are test tools, not scheduled checks.

## Interview talking point

"I removed the identity's Reader role expecting a 403. Instead, every check reported clean, because Azure filters list
results to what you can read and returns an empty list. I found it by testing the hypothesis step by step, then fixed
it with a read of one resource that must exist, proved the alert now fires with the role still missing, and restored
the role through the same Bicep what-if gate."
