// larkspur-ops-automation, M2: alert when one of the project's runbook jobs fails.
// Built first in the portal (m2-04), then written here to match Azure's stored form.
// M7: alert when a runbook reports a finding (log search alert on the job streams in log-lark).

@description('Region of the watched Automation account (the alert itself is global)')
param location string

@description('Tags')
param tags object

@description('Automation account whose jobs are watched')
param automationAccountName string

@description('Resource group of the existing Larkspur action group')
param actionGroupResourceGroup string

@description('Existing Larkspur action group (email)')
param actionGroupName string

@description('Runbook names the failed-job alert watches. One monitored time series each; 10 a month are free, then $0.10 each.')
param monitoredRunbooks array

@description('Resource group of the Larkspur Log Analytics workspace (job streams arrive there, M1)')
param workspaceResourceGroup string

@description('Larkspur Log Analytics workspace')
param workspaceName string

resource account 'Microsoft.Automation/automationAccounts@2024-10-23' existing = {
  name: automationAccountName
}

resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' existing = {
  name: actionGroupName
  scope: resourceGroup(actionGroupResourceGroup)
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: workspaceName
  scope: resourceGroup(workspaceResourceGroup)
}

// Filtered to the project's runbook names: an unfiltered rule also counts hidden system runbooks (plan, Architecture).
// The portal shows the dimension as "Runbook Name"; Azure stores it as "Runbook".
resource jobFailed 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: 'alert-lark-ops-job-failed'
  location: 'global'
  tags: tags
  properties: {
    description: 'A Larkspur ops runbook job failed (filtered to the project\'s runbook names; an unfiltered rule also counts hidden system runbooks)'
    severity: 2
    enabled: true
    scopes: [
      account.id
    ]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT5M'
    targetResourceType: 'Microsoft.Automation/automationAccounts'
    // From the parameter, not account.location: a reference() is unresolved at what-if time and shows as a change.
    targetResourceRegion: location
    autoMitigate: true
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          criterionType: 'StaticThresholdCriterion'
          name: 'Metric1'
          metricNamespace: 'Microsoft.Automation/automationAccounts'
          metricName: 'TotalJob'
          dimensions: [
            {
              name: 'Runbook'
              operator: 'Include'
              values: monitoredRunbooks
            }
            {
              name: 'Status'
              operator: 'Include'
              values: [
                'Failed'
              ]
            }
          ]
          operator: 'GreaterThan'
          threshold: 0
          timeAggregation: 'Total'
          skipMetricValidation: false
        }
      ]
    }
    actions: [
      {
        actionGroupId: actionGroup.id
        webHookProperties: {}
      }
    ]
  }
}

output alertName string = jobFailed.name

// M7: any LARK-FINDING line from aa-lark-ops's jobs. Bicep directly: this resource type was built in the portal and
// then in Bicep in larkspur-azure-platform M6 (alert-lark-api-5xx), whose API version this reuses.
// Job rows reach log-lark 1-4 minutes after the event (m2-08), so rows are selected by ingestion time over the last
// 15 minutes inside a 30-minute window: each finding is counted once even when it arrives late. Stateless
// (autoMitigate false): every evaluation that finds new lines notifies. Cost: $0.50/month at a 15-minute frequency
// (approved in the plan, 11-22-2026).
resource findingReported 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = {
  name: 'alert-lark-ops-finding'
  location: location
  tags: tags
  kind: 'LogAlert'
  properties: {
    displayName: 'alert-lark-ops-finding'
    description: 'A Larkspur ops runbook reported at least one LARK-FINDING line. Open the results: each line names the check, severity, resource and detail.'
    severity: 3
    enabled: true
    scopes: [
      workspace.id
    ]
    evaluationFrequency: 'PT15M'
    windowSize: 'PT30M'
    autoMitigate: false
    criteria: {
      allOf: [
        {
          query: 'AzureDiagnostics\n| where ResourceProvider == "MICROSOFT.AUTOMATION" and Category == "JobStreams" and StreamType_s == "Output"\n| where Resource =~ "${automationAccountName}"\n| where ResultDescription startswith "LARK-FINDING"\n| where ingestion_time() > ago(15m)\n| project TimeGenerated, RunbookName_s, ResultDescription'
          timeAggregation: 'Count'
          operator: 'GreaterThan'
          threshold: 0
          failingPeriods: {
            numberOfEvaluationPeriods: 1
            minFailingPeriodsToAlert: 1
          }
        }
      ]
    }
    actions: {
      actionGroups: [
        actionGroup.id
      ]
    }
  }
}
