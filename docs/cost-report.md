# Cost report

[Back to the README](../README.md)

Actual cost from Azure Cost Management, in USD at retail pay-as-you-go prices, East US. Cost data lags actual use by about 8 to 24 hours, so the last day in any reading is incomplete. First read on 12-06-2026 ([m8-02](evidence/m8-02-cost.txt)), updated on 12-10-2026 ([check](evidence/check-2026-12-10.txt)).

## Summary

| | Plan | Actual |
|---|---|---|
| This project (`rg-lark-ops`), 11-22 to 12-10-2026 | About $0.50 a month | $0.0792, all Azure Monitor (the two alerts); Automation $0.00 |
| Run rate | | About $0.015 a day since the 12-06 rebuild, roughly $0.45 a month |
| Larkspur sessions for testing (12-05 UTC day) | Under $0.25 for the m7-02 session (approved) | $0.148 for the whole UTC day, which also holds the M3 session from the evening of 12-04 (below) |

The budget `budget-larkspur-ops` ($5 a month on `rg-lark-ops`) showed $0.0792 spent on 12-10-2026, matching Cost Management.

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
| Total | | | $0.9823 |

Only the first two rows are this project's own cost. The session groups and `rg-lark-data` belong to the platform. They're listed because M3 and M7 ran Larkspur sessions to test the drift check, and because this project's job logs go to `log-lark` (inside the platform's free allowance, $0.0000).

By 12-10-2026, `rg-lark-ops` had reached $0.0792 (Azure Monitor $0.0792, Automation $0.0000).

## Daily, 12-04 to 12-06-2026

The Query API answered HTTP 429 ("too many requests") for the daily query four times over 14 minutes on 12-06, so I read these from Cost analysis in the portal instead ([m8-02](evidence/m8-02-cost.txt), 2b).

| Day (UTC) | `rg-lark-ops` | `rg-lark-app` | `rg-lark-app-infra` |
|---|---|---|---|
| 12-04 | $0.0000 | none | none |
| 12-05 | $0.0108 | $0.0608 | $0.0872 |
| 12-06 (in progress) | $0.0081 | | |

### Why 12-04 shows no session cost

The M3 session ran on 12-04 from 10:53 to 11:46 PM Eastern, but 12-04 has no rows for the session groups. My hypothesis on 12-06 was that billing uses UTC days. Microsoft's Cost analysis documentation confirms that daily granularity "shows cost per day (UTC)". 10:53 to 11:46 PM Eastern on 12-04 is 3:53 to 4:46 AM UTC on 12-05, so that session's cost is in the 12-05 row.

That changes one number I reported earlier. I credited the whole $0.148 for 12-05 to the m7-02 session (about 11:05 AM to 1:05 PM Eastern on 12-05). That $0.148 is really both sessions together. Daily data can't split them, so I can't say what m7-02 cost on its own, only that it was less than $0.148.

I tried to re-run the daily query on 12-10-2026 to show this from data. Cost Management answered 429 nine times over about 20 minutes, and the Consumption usage details list returned nothing for these groups, so the explanation rests on Microsoft's documentation and the session times, not on a new reading.

## Against the plan

| Item | Plan (11-22-2026) | Actual | Verdict |
|---|---|---|---|
| Automation job run time | $0: first 500 minutes a month free | $0.00 | Within plan |
| Failed-job metric alert | $0 if the 10 free series apply; up to $0.10 per series otherwise (5 series) | Part of $0.0792 | Within the approved $1.00 a month for both alerts |
| Finding log search alert | $0.50 a month | Part of $0.0792 | Within plan |
| Log Analytics ingestion | Within `log-lark`'s free allowance | $0.00 | Within plan |
| Larkspur session (m7-02) | Under $0.25 | Less than $0.148 (shares its UTC day with the M3 session) | Within the approval |

On 12-05 the two alerts cost $0.0108. From 12-06 to 12-10 they averaged about $0.015 a day. I haven't broken that down by alert, because the daily query was throttled. Either way, it's about $0.45 a month, below the $1.00 a month I approved.

## What keeps it low

- Automation on the Basic tier inside the free 500 minutes: about 180 drift-check minutes a month plus the weekly and daily checks.
- Read-only checks that never wake the free SQL database.
- Logs to an existing capped workspace instead of a new one.
- Larkspur sessions torn down after every test and verified empty.
