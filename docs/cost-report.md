# Cost report: larkspur-ops-automation

Actual cost from Azure Cost Management, read on 12-06-2026 ([m8-02](evidence/m8-02-cost.txt)). USD, retail pay-as-you-go,
East US. Cost data lags actual use by about 8–24 hours, so the last day shown is incomplete.

## Summary

| | Plan | Actual |
|---|---|---|
| This project (`rg-lark-ops`), 11-22 to 12-06-2026 | About $0.50/month | **$0.0175** (alerts); Automation **$0.00** |
| Run rate | | About **$0.01/day**, roughly $0.30/month |
| Larkspur session for incident m7-02 (12-05) | Under $0.25 (approved) | **$0.148** |

## By resource group and service, 11-22 to 12-06-2026

From the Cost Management Query API ([m8-02](evidence/m8-02-cost.txt), query 1).

| Resource group | Owner | Service | Cost |
|---|---|---|---|
| `rg-lark-ops` | this project | Azure Monitor (the two alerts) | $0.0175 |
| `rg-lark-ops` | this project | Automation | $0.0000 |
| `rg-lark-app` | Larkspur platform sessions | Virtual Network | $0.1995 |
| `rg-lark-app` | Larkspur platform sessions | Azure Monitor | $0.0069 |
| `rg-lark-app-infra` | Larkspur platform sessions | Load Balancer | $0.2444 |
| `rg-lark-app-infra` | Larkspur platform sessions | Virtual Network | $0.0489 |
| `rg-lark-data` | shared with the platform | Azure DNS (2 private zones) | $0.4651 |
| `rg-lark-data` | shared with the platform | Key Vault, Log Analytics, SQL Database, Azure Monitor | $0.0001 |
| **Total** | | | **$0.9823** |

Only the first two rows are this project's own cost. The session groups and `rg-lark-data` belong to the platform:
they are listed because M3 and M7 ran Larkspur sessions to test the drift check, and because this project's job logs
go to `log-lark` (inside the platform's free allowance; $0.0000).

## Daily, 12-04 to 12-06-2026

The Query API answered HTTP 429 ("too many requests") for the daily query four times over 14 minutes; Microsoft
limits Cost Management queries per tenant. I read these from **Cost analysis** in the portal instead
([m8-02](evidence/m8-02-cost.txt), 2b).

| Day | `rg-lark-ops` | `rg-lark-app` | `rg-lark-app-infra` |
|---|---|---|---|
| 12-04 | $0.0000 | not shown | not shown |
| 12-05 | $0.0108 | $0.0608 | $0.0872 |
| 12-06 (in progress) | $0.0081 | | |

**Not explained yet:** the M3 session on 12-04 (10:53–11:46 PM) has no 12-04 rows for the session groups. Hypothesis:
billing assigns late-evening usage to the UTC day (12-05), so 12-05's $0.148 may include part of it.

## Against the plan

| Item | Plan (11-22-2026) | Actual | Verdict |
|---|---|---|---|
| Automation job run time | $0: first 500 minutes/month free | $0.00 | ✅ |
| Failed-job metric alert | $0 if the 10 free series apply; up to $0.10 per series otherwise (5 series) | Part of $0.0175 | ✅ Within the approved up to $0.50/month |
| Finding log search alert | $0.50/month | Part of $0.0175 | ✅ |
| Log Analytics ingestion | Within `log-lark`'s free allowance | $0.00 | ✅ |
| Larkspur session (m7-02) | Under $0.25 | $0.148 | ✅ My estimate was $0.12; actual was higher, still inside the approval |

The two alerts together cost about $0.01/day (12-05: $0.0108). That's about $0.30/month, below the $1.00/month I
approved for both.

## What keeps it low

- Automation on the Basic SKU inside the free 500 minutes: about 180 drift minutes a month plus the weekly and daily
  checks.
- Read-only checks that never wake the free SQL database.
- Logs to an existing capped workspace instead of a new one.
- Larkspur sessions torn down after every test and verified empty.

## Budget

`budget-larkspur-ops`: $5/month on `rg-lark-ops`, email at 50% and 100% actual and 100% forecast. No email from it is in the alert inbox as of 12-06-2026.
