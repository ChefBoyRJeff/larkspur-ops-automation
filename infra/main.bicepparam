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
]
// M3: drift check every 4 hours
param driftCheckStartTime = '2026-12-05T04:00:00-05:00'
