# Test-LarkFailure: fails on purpose so the failed-job alert (alert-lark-ops-job-failed) can be proven end to end.
# Run it only to test that alert; it touches nothing in Azure.
$ErrorActionPreference = 'Stop'
'LARK-TEST deliberate failure: proving alert-lark-ops-job-failed'
throw 'LARK-TEST deliberate failure (expected): this job must end Failed and the alert must email ag-lark-ops'
