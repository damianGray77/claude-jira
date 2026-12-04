<#
.SYNOPSIS
    Search Jira with JQL and print a compact table. Read-only.

.DESCRIPTION
    @[Full Name] inside the JQL is replaced with that person's account id, so
    "assignee = @[Jordan Lee]" works. Use single quotes for JQL string values
    (status = 'Ready For QA'); double quotes get stripped on the way into PowerShell. For a long
    query, write it to a file and pass -JqlFile.

.EXAMPLE
    .\jira-search.ps1 -Jql "assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC"
    .\jira-search.ps1 -Jql "project = WEB AND status = 'Ready For QA'"
#>
[CmdletBinding()]
param(
    [string] $Jql,
    [string] $JqlFile,
    [int] $Max = 50
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'JiraCommon.psm1') -Force -DisableNameChecking
Initialize-Console

function Clip([string] $s, [int] $n) {
    if ($null -eq $s) { return '' }
    $s = $s -replace '\|', '/' -replace '\s+', ' '
    if ($s.Length -le $n) { return $s }
    return $s.Substring(0, $n - 1) + '~'
}

try {
    $c = Get-JiraConfig
    if ($JqlFile) { $Jql = Read-TextFile $JqlFile }
    if (-not $Jql) { throw 'Give a query with -Jql or -JqlFile.' }
    if ($Max -lt 1) { $Max = 1 }
    if ($Max -gt 500) { $Max = 500 }
    $q = Expand-JqlNames -Config $c -Jql $Jql

    $fields = 'summary,status,assignee,issuetype,priority,updated,duedate,parent'
    $issues = New-Object System.Collections.Generic.List[object]
    $token = $null
    do {
        $path = "/rest/api/3/search/jql?jql=" + [uri]::EscapeDataString($q) + "&fields=$fields&maxResults=" + [math]::Min(100, $Max - $issues.Count)
        if ($token) { $path += '&nextPageToken=' + [uri]::EscapeDataString($token) }
        $r = Invoke-JiraApi -Config $c -Path $path
        foreach ($i in @($r.issues)) { if ($i) { $issues.Add($i) } }
        $token = if ($r.PSObject.Properties['nextPageToken']) { $r.nextPageToken } else { $null }
    } while ($token -and $issues.Count -lt $Max)

    $total = $null
    try { $total = (Invoke-JiraApi -Config $c -Method POST -Path '/rest/api/3/search/approximate-count' -Body @{ jql = $q }).count } catch { }

    Write-Output ("JQL: " + $q)
    if ($issues.Count -eq 0) { Write-Output "No tickets match."; exit 0 }
    $shown = "Showing $($issues.Count)"
    if ($null -ne $total -and $total -gt $issues.Count) { $shown += " of about $total (raise -Max to see more)" }
    Write-Output $shown

    if ($issues.Count -gt 8) {
        $by = $issues | Group-Object { $_.fields.status.name } | Sort-Object Count -Descending | ForEach-Object { "$($_.Name) $($_.Count)" }
        Write-Output ("By status: " + ($by -join ', '))
    }
    Write-Output ""
    Write-Output "| Key | Type | Status | Assignee | Priority | Updated | Due | Summary |"
    Write-Output "|---|---|---|---|---|---|---|---|"
    foreach ($i in $issues) {
        $f = $i.fields
        $upd = if ($f.updated) { ([datetime]$f.updated).ToString('yyyy-MM-dd') } else { '' }
        $pri = if ($f.priority) { $f.priority.name } else { '' }
        $due = if ($f.duedate) { $f.duedate } else { '' }
        Write-Output ("| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} |" -f $i.key, $f.issuetype.name, $f.status.name, (Format-User $f.assignee), $pri, $upd, $due, (Clip $f.summary 90))
    }
} catch {
    Write-Output ("ERROR: " + $_.Exception.Message)
    exit 1
}
