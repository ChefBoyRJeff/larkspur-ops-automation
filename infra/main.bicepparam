using './main.bicep'
param location = 'eastus'
param tags = {
  project: 'larkspur-ops-automation'
  company: 'Larkspur Logistics (fictional)'
  costCenter: 'CC-LARK-01'
  environment: 'lab'
  owner: 'platform'
}
param workspaceResourceGroup = 'rg-lark-data'
param workspaceName = 'log-lark'
// M2: weekly access report and failed-job alert
param accessReportStartTime = '2026-12-07T07:00:00-05:00'
param actionGroupResourceGroup = 'rg-lark-data'
param actionGroupName = 'ag-lark-ops'
param monitoredRunbooks = [
  'Invoke-LarkAccessReport'
  'Test-LarkFailure'
  'Invoke-LarkDriftCheck'
  'Invoke-LarkCostGuard'
  'Invoke-LarkHygieneReport'
]
// M3: drift check every 4 hours
param driftCheckStartTime = '2026-12-05T04:00:00-05:00'
// M4: cost guard daily at 6:00 AM; M5: hygiene report Mondays 7:30 AM
param costGuardStartTime = '2026-12-06T06:00:00-05:00'
param hygieneReportStartTime = '2026-12-07T07:30:00-05:00'
