// larkspur-ops-automation, M1: Automation account, PowerShell 7.6 runtime environment, job logs to log-lark.
// M2: weekly access report schedule. M3: drift check schedule. M4: cost guard (daily). M5: hygiene report (weekly).
// Built first in the portal (M1 steps 1-3), then written here to match it; what-if proves the match.

@description('Region')
param location string

@description('Tags')
param tags object

@description('Resource group of the Log Analytics workspace')
param workspaceResourceGroup string

@description('Log Analytics workspace name')
param workspaceName string

@description('First run of the weekly access report: ISO 8601 with offset, at least 5 minutes in the future when the schedule is created')
param accessReportStartTime string

@description('First run of the 4-hourly drift check: ISO 8601 with offset, at least 5 minutes in the future when the schedule is created')
param driftCheckStartTime string

@description('First run of the daily cost guard: ISO 8601 with offset, at least 5 minutes in the future when the schedule is created')
param costGuardStartTime string

@description('First run of the weekly hygiene report: ISO 8601 with offset, at least 5 minutes in the future when the schedule is created')
param hygieneReportStartTime string

// Runtime environments accept at most 3 tags (deploy error 11-22-2026: "RuntimeEnvironmentTags with value 5 cannot
// be greater than 3"), so they get the three that cost reporting and ownership need.
var runtimeTags = {
  costCenter: tags.costCenter
  project: tags.project
  owner: tags.owner
}

// Declared exactly as Azure stores a diagnostic setting (same lesson as Larkspur M5), so what-if shows no drift.
var noRetention = {
  days: 0
  enabled: false
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: workspaceName
  scope: resourceGroup(workspaceResourceGroup)
}

resource account 'Microsoft.Automation/automationAccounts@2024-10-23' = {
  name: 'aa-lark-ops'
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    sku: {
      name: 'Basic'
    }
    publicNetworkAccess: true
    // Hardening: block non-Entra authentication (account keys, webhooks). The runbooks only use the managed identity.
    disableLocalAuth: true
    encryption: {
      keySource: 'Microsoft.Automation'
    }
  }
}

// PowerShell 7.6 LTS (supported to 11-14-2028). Package names are lowercase exactly as Azure stores them.
resource runtime 'Microsoft.Automation/automationAccounts/runtimeEnvironments@2024-10-23' = {
  parent: account
  name: 'rt-lark-ps76'
  location: location
  tags: runtimeTags
  properties: {
    description: 'Larkspur ops runbooks: PowerShell 7.6 + Az'
    runtime: {
      language: 'PowerShell'
      version: '7.6'
    }
    defaultPackages: {
      az: '15.1.0'
      'azure cli': '2.77.0'
    }
  }
}

// Job status and job streams (where the LARK-FINDING lines are) go to log-lark. The other categories and metrics
// stay off to keep ingestion low.
resource jobLogs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-to-log-lark'
  scope: account
  properties: {
    workspaceId: workspace.id
    logs: [
      {
        category: 'JobLogs'
        enabled: true
        retentionPolicy: noRetention
      }
      {
        category: 'JobStreams'
        enabled: true
        retentionPolicy: noRetention
      }
      {
        category: 'DscNodeStatus'
        enabled: false
        retentionPolicy: noRetention
      }
      {
        category: 'AuditEvent'
        enabled: false
        retentionPolicy: noRetention
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: false
        retentionPolicy: noRetention
      }
    ]
  }
}

// M2: the weekly access report. Built first in the portal (m2-04), then written here to match Azure's stored form.
// Schedules are not tracked resources, so they carry no tags.
// The links between runbooks and these schedules are NOT declared here (M4-M7): publishing a runbook replaces its
// links under new IDs (m4-m5-02), so a link name in this template goes stale and the next deploy would link the
// runbook twice. scripts/Sync-LarkJobSchedules.ps1 keeps them, from infra/job-schedules.psd1.
resource weeklyAccess 'Microsoft.Automation/automationAccounts/schedules@2024-10-23' = {
  parent: account
  name: 'sch-lark-weekly-access'
  properties: {
    description: 'Weekly access report, Monday 7:00 AM Eastern'
    startTime: accessReportStartTime
    frequency: 'Week'
    interval: 1
    timeZone: 'America/New_York'
    advancedSchedule: {
      weekDays: [
        'Monday'
      ]
    }
  }
}

// M3: the drift check, every 4 hours (4 and 8 AM, 12, 4 and 8 PM, 12 AM Eastern). A Larkspur session lasts a few
// hours, so a daily run would usually miss a mid-session change (INC-008). With no session the run skips in seconds.
// Redeploying a schedule is safe, even after its start time (m3-02).
resource driftEvery4h 'Microsoft.Automation/automationAccounts/schedules@2024-10-23' = {
  parent: account
  name: 'sch-lark-drift-4h'
  properties: {
    description: 'Drift check every 4 hours, from 4:00 AM Eastern'
    startTime: driftCheckStartTime
    frequency: 'Hour'
    interval: 4
    timeZone: 'America/New_York'
  }
}

// M4: the cost guard, daily at 6:00 AM Eastern (budget spend updates about once a day, m4-01).
resource costDaily 'Microsoft.Automation/automationAccounts/schedules@2024-10-23' = {
  parent: account
  name: 'sch-lark-cost-daily'
  properties: {
    description: 'Cost guard, daily 6:00 AM Eastern'
    startTime: costGuardStartTime
    frequency: 'Day'
    interval: 1
    timeZone: 'America/New_York'
  }
}

// M5: the hygiene report, Mondays 7:30 AM Eastern (after the 7:00 AM access report).
resource weeklyHygiene 'Microsoft.Automation/automationAccounts/schedules@2024-10-23' = {
  parent: account
  name: 'sch-lark-weekly-hygiene'
  properties: {
    description: 'Weekly hygiene report, Monday 7:30 AM Eastern'
    startTime: hygieneReportStartTime
    frequency: 'Week'
    interval: 1
    timeZone: 'America/New_York'
    advancedSchedule: {
      weekDays: [
        'Monday'
      ]
    }
  }
}

output automationAccountName string = account.name
output principalId string = account.identity.principalId
