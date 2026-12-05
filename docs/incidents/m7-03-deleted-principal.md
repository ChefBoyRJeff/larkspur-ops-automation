# M7-03: a role assignment outlives its principal

| | |
|---|---|
| Date | 12-05-2026, 10:53 AM to 11:02 AM EST |
| Type | Planned lab incident (M7): an Entra group deleted without removing its Azure role first |
| Severity | Low in this lab (Reader on one resource group, empty group); a real access-hygiene gap in general |
| Status | Resolved; nothing left in the tenant |
| Evidence | [`docs/evidence/m7-03-inc-deleted-principal.txt`](../evidence/m7-03-inc-deleted-principal.txt) |

## Summary

A temporary, empty security group was given Reader on `rg-lark-ops` and then deleted. Its role assignment stayed
behind, as Microsoft documents ("Identity not found" in the portal). The weekly access report caught it on its next run
as a medium finding, the finding reached Log Analytics in about 2 minutes, and the finding alert emailed 3 minutes
later. The orphaned assignment was removed, the soft-deleted group was purged, and the report returned to its baseline.
This also proved the access report's deleted-principal rule on real data, which had been open since M2.

## Timeline (EST)

| Time | Event |
|---|---|
| 10:53:38 AM | Group `grp-lark-m7-deleted-principal` created (security group, no members). |
| 10:53 AM | First role assignment attempt **refused**: `PrincipalNotFound`, even with principal type Group set. |
| 10:56:31 AM | Retry: Reader on `rg-lark-ops` assigned on the first try, about 3 minutes after the group was created. |
| 10:57:27 AM | Access report: 32 checked, 4 findings (the baseline 4; the live group matches no rule). |
| 10:57:30 AM | Group deleted. Entra kept it in deleted items (restorable for 30 days). The role assignment stayed. |
| 10:58:29 AM | Access report: 32 checked, **5 findings**; new: `medium rg:rg-lark-ops Reader assigned to a Group that no longer exists`. |
| 11:00:24 AM | The finding row is in `log-lark` (written 10:58:20 AM). |
| 11:00:30 AM | Orphaned assignment deleted. |
| 11:00:34 AM | Soft-deleted group purged from deleted items. |
| 11:01:27 AM | Finding alert **Fired** (9 rows: 4 + 5 from the two runs). |
| 11:02:06 AM | Access report: 31 checked, 4 findings (baseline). |

## Detection

The access report resolves every assignment's principal through Microsoft Graph `directoryObjects/getByIds`. A
soft-deleted group is not returned by that call, so the report treats it as gone, which is correct: a soft-deleted
group grants nothing until it is restored. The finding alert fired, but it fires on every access report run because of
the 4 standing findings, so the new row and the findings count (5 against a baseline of 4) are what show the problem.

## Root cause

Deleting a principal in Microsoft Entra ID does not remove its Azure role assignments
([Microsoft Learn, Understand Azure role assignments](https://learn.microsoft.com/azure/role-based-access-control/role-assignments#role-to-assign)).
The orphaned assignment grants nothing to anyone today. It is a risk because a restored group (possible for 30 days
here) gets its access back, and orphans hide real access in reviews.

## Remediation

- Deleted the orphaned assignment by its ID (the portal shows it as "Identity not found", type Unknown).
- Purged the group from deleted items so it cannot be restored with its access.
- Verified: access report back to 31 checked, 4 findings; the group is neither active nor in deleted items.

## Prevention

- **Process:** remove a principal's role assignments before deleting it (for a group: `az role assignment list --assignee <id> --all`, then delete them).
- **Detection, already in place:** the weekly access report flags any assignment whose principal no longer exists, as medium.

## Side finding: the role assignment for a new group failed first

Microsoft's troubleshooting page describes this replication delay for any new user, group or service principal. It
recommends setting the principal type, and it documents that fix for users and service principals. Setting it for this
group was not enough. A retry loop on `PrincipalNotFound` worked: it succeeded on the first try 3 minutes later.

## What did not go well

- The first error message printed the group's ID without dashes, and the evidence log's masking only covered IDs
  with dashes. It was caught on review the same minute and replaced with `<id>`. Both scripts now mask both forms.

## Interview talking point

"I deleted a group that still had an Azure role. The role assignment stays behind, so I proved my weekly access report
catches it: it resolves every principal through Graph and flags the ones that no longer exist. Entra kept the group
restorable for 30 days, which is why the cleanup removes the assignment and also purges the deleted group. The
alert fires on every run because of standing findings, so I verified the specific row in Log Analytics instead of
trusting the email alone."
