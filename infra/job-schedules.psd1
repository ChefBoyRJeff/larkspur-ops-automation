# Which schedule(s) each runbook runs on (M4-M7). The schedules themselves are in infra/modules/automation.bicep;
# the links between runbook and schedule are kept by scripts/Sync-LarkJobSchedules.ps1, not by Bicep, because
# publishing a runbook replaces its links under new IDs (m4-m5-02): a Bicep link name goes stale after any publish,
# and the next deploy would link the runbook twice.
@{
    'Invoke-LarkAccessReport'  = @('sch-lark-weekly-access')
    'Invoke-LarkDriftCheck'    = @('sch-lark-drift-4h')
    'Invoke-LarkCostGuard'     = @('sch-lark-cost-daily')
    'Invoke-LarkHygieneReport' = @('sch-lark-weekly-hygiene')
}
