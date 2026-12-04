<#
.SYNOPSIS
    Log time on a Jira ticket through Tempo, as yourself. Previews unless -Yes is given.

.DESCRIPTION
    Needs a Tempo token in credentials.psd1. The worklog is billed to the ticket's Account. The
    preview also lists what you have already logged on that ticket that day, so a double entry is
    easy to spot before it happens.

.EXAMPLE
    .\jira-log-time.ps1 -Key APP-142 -Time "1h 30m" -Description "QA pass on the booking page"
    .\jira-log-time.ps1 -Key APP-142 -Time 0.5 -Date yesterday -Description "Client call" -Yes
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Key,
    [Parameter(Mandatory)] [string] $Time,
    [string] $Date,
    [string] $Start = '09:00',
    [string] $Description,
    [string] $DescriptionFile,
    [switch] $Yes
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'JiraCommon.psm1') -Force -DisableNameChecking
Initialize-Console

function ConvertTo-Seconds([string] $t) {
    $s = $t.Trim().ToLower()
    if ($s -match '^\d+(\.\d+)?$') { return [int]([double]$s * 3600) }
    if ($s -match '^(\d+):(\d{2})$') { return [int]$Matches[1] * 3600 + [int]$Matches[2] * 60 }
    $total = 0; $hit = $false
    foreach ($m in [regex]::Matches($s, '(\d+(?:\.\d+)?)\s*(h|hr|hrs|hour|hours|m|min|mins|minute|minutes)\b')) {
        $n = [double]$m.Groups[1].Value
        if ($m.Groups[2].Value.StartsWith('h')) { $total += $n * 3600 } else { $total += $n * 60 }
        $hit = $true
    }
    if (-not $hit) { throw "Cannot read '$t' as a duration. Use e.g. 1h 30m, 90m, 1.5" }
    return [int]$total
}

try {
    $c = Get-JiraConfig -RequireTempo
    $Key = $Key.Trim().ToUpper()
    $secs = ConvertTo-Seconds $Time
    if ($secs -le 0) { throw 'Time must be more than zero.' }
    if ($secs -gt 16 * 3600) { throw 'That is more than 16 hours in one entry; split it or check the number.' }

    $day = switch -Regex ($Date) {
        '^$'          { (Get-Date).Date; break }
        '^today$'     { (Get-Date).Date; break }
        '^yesterday$' { (Get-Date).Date.AddDays(-1); break }
        default       { try { ([datetime]::Parse($Date)).Date } catch { throw "Date '$Date' is not a date (use yyyy-MM-dd)." } }
    }
    if ($day -gt (Get-Date).Date) { throw 'That date is in the future.' }
    $startDate = $day.ToString('yyyy-MM-dd')
    if ($Start -notmatch '^\d{1,2}:\d{2}$') { throw "Start '$Start' should look like 09:00." }
    $startTime = ([datetime]::ParseExact($Start.PadLeft(5, '0'), 'HH:mm', $null)).ToString('HH:mm:ss')

    $text = if ($DescriptionFile) { Read-TextFile $DescriptionFile } else { $Description }
    if (-not $text) { throw 'Give a -Description (what the time was for).' }

    $issue = Get-Issue -Config $c -Key $Key
    $me = Get-Myself $c
    $acct = Get-IssueAccount $issue

    if (-not $Yes) {
        $already = @()
        try {
            $wl = Invoke-TempoApi -Config $c -Path "/worklogs/issue/$($issue.id)?from=$startDate&to=$startDate&limit=200"
            $already = @($wl.results | Where-Object { $_.author.accountId -eq $me.accountId })
        } catch { }
        $rows = [ordered]@{
            'Ticket'      = "$Key  $($issue.fields.summary)"
            'Logged as'   = $me.displayName
            'Date'        = "$startDate $($day.DayOfWeek)  (start $($startTime.Substring(0,5)))"
            'Time'        = Format-Hours $secs
            'Account'     = if ($acct) { $acct.Name } else { '(ticket has none)' }
            'Description' = $text
        }
        if ($already.Count) {
            $sum = ($already | Measure-Object -Property timeSpentSeconds -Sum).Sum
            $rows['Already that day'] = "$(Format-Hours $sum) in $($already.Count) entr$(if ($already.Count -eq 1) {'y'} else {'ies'}): " + (($already | ForEach-Object { "$(Format-Hours $_.timeSpentSeconds) '$($_.description)'" }) -join '; ')
        }
        Write-Preview -Title 'Log time (Tempo)' -Rows $rows
        exit 0
    }

    $body = @{
        issueId          = [int]$issue.id
        timeSpentSeconds = $secs
        billableSeconds  = $secs
        startDate        = $startDate
        startTime        = $startTime
        description      = $text
        authorAccountId  = $me.accountId
    }
    if ($acct -and $acct.Key) { $body['attributes'] = @(@{ key = '_Account_'; value = $acct.Key }) }
    $r = Invoke-TempoApi -Config $c -Method POST -Path '/worklogs' -Body $body
    Write-Output ("Logged {0} on {1} for {2} ({3}), Tempo worklog {4}." -f (Format-Hours $secs), $Key, $startDate, $me.displayName, $r.tempoWorklogId)
} catch {
    Write-Output ("ERROR: " + $_.Exception.Message)
    exit 1
}
