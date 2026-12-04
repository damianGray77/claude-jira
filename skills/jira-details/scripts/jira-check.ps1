<#
.SYNOPSIS
    Confirm the claude-jira credentials work, without printing them.

.DESCRIPTION
    Reports who the Jira token logs in as and whether Tempo answers. Safe to run through Claude:
    it prints names and yes/no results, never a token.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'JiraCommon.psm1') -Force -DisableNameChecking
Initialize-Console

try { $c = Get-JiraConfig } catch { Write-Output ("NOT SET UP: " + $_.Exception.Message); exit 1 }

$ok = $true
try {
    $me = Get-Myself $c
    Write-Output ("Jira  : OK -- signed in as {0} ({1}) at {2}" -f $me.displayName, $me.emailAddress, $c['jira_url'])
} catch {
    Write-Output ("Jira  : FAILED -- " + $_.Exception.Message); $ok = $false
}

if ($c['has_tempo']) {
    try {
        $null = Invoke-TempoApi -Config $c -Path '/work-attributes'
        Write-Output "Tempo : OK"
    } catch {
        Write-Output ("Tempo : FAILED -- " + $_.Exception.Message); $ok = $false
    }
} else {
    Write-Output "Tempo : not set up (optional). Worklogs will come from Jira only, and Log time will not work."
}

if (-not $ok) { exit 1 }
