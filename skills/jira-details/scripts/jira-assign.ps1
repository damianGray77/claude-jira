<#
.SYNOPSIS
    Assign one or more Jira tickets to someone. Previews unless -Yes is given.

.EXAMPLE
    .\jira-assign.ps1 -Keys APP-142 -To "Jordan Lee"
    .\jira-assign.ps1 -Keys APP-142,APP-143 -To me -Yes
    .\jira-assign.ps1 -Keys APP-142 -To none -Yes      # unassign
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string[]] $Keys,
    [Parameter(Mandatory)] [string] $To,
    [switch] $Yes
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'JiraCommon.psm1') -Force -DisableNameChecking
Initialize-Console

try {
    $c = Get-JiraConfig
    $list = @($Keys | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ } | Select-Object -Unique)
    $user = Resolve-JiraUser -Config $c -Name $To -IssueKey $list[0]
    $issues = @($list | ForEach-Object { Get-Issue -Config $c -Key $_ -Fields 'summary,status,assignee' })

    if (-not $Yes) {
        Write-Output "PREVIEW -- nothing has been sent to Jira yet."
        Write-Output ""
        Write-Output ("Assign to: " + (Format-User $user))
        foreach ($i in $issues) {
            $note = ''
            $cur = $i.fields.assignee
            if (($null -eq $cur -and $null -eq $user) -or ($cur -and $user -and $cur.accountId -eq $user.accountId)) { $note = '  (already)' }
            Write-Output ("  {0}  [{1}]  {2} -> {3}{4}  {5}" -f $i.key, $i.fields.status.name, (Format-User $cur), (Format-User $user), $note, $i.fields.summary)
        }
        Write-Output ""
        Write-Output "Show this to the user. Run the same command again with -Yes only after they say to send it."
        exit 0
    }

    $accountId = if ($user) { $user.accountId } else { $null }
    foreach ($i in $issues) {
        $null = Invoke-JiraApi -Config $c -Method PUT -Path "/rest/api/2/issue/$($i.key)/assignee" -Body (@{ accountId = $accountId } | ConvertTo-Json -Compress)
        Write-Output ("{0} {1}: {2}" -f $i.key, (Format-AssignedTo $user), (Get-IssueUrl $c $i.key))
    }
} catch {
    Write-Output ("ERROR: " + $_.Exception.Message)
    exit 1
}
