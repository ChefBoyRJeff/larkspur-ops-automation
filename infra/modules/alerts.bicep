// larkspur-ops-automation, M2: alert when one of the project's runbook jobs fails.
// Built first in the portal (m2-04), then written here to match Azure's stored form.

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

resource account 'Microsoft.Automation/automationAccounts@2024-10-23' existing = {
  name: automationAccountName
}

resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' existing = {
  name: actionGroupName
  scope: resourceGroup(actionGroupResourceGroup)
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
