<#
.SYNOPSIS
    Add a comment to a Jira ticket. Previews unless -Yes is given.

.EXAMPLE
    .\jira-comment.ps1 -Key APP-142 -BodyFile C:\temp\comment.md
    .\jira-comment.ps1 -Key APP-142 -BodyFile C:\temp\comment.md -Yes

    The body is Markdown. @[Full Name] becomes a Jira @mention that notifies that person.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Key,
    [string] $BodyFile,
    [string] $Text,
    [switch] $Yes
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'JiraCommon.psm1') -Force -DisableNameChecking
Initialize-Console

try {
    $c = Get-JiraConfig
    $Key = $Key.Trim().ToUpper()
    if (-not $BodyFile -and -not $Text) { throw 'Give the comment with -BodyFile <path> (preferred) or -Text.' }

    $issue = Get-Issue -Config $c -Key $Key -Fields 'summary,status,assignee'
    $body = Get-TextBody -Config $c -File $BodyFile -Text $Text -IssueKey $Key
    if (-not $body) { throw 'The comment is empty.' }

    if (-not $Yes) {
        $rows = [ordered]@{
            'Ticket'   = "$Key  $($issue.fields.summary)"
            'Status'   = $issue.fields.status.name
            'Assignee' = Format-User $issue.fields.assignee
            'Posted as'= (Get-Myself $c).displayName
            'Notifies' = ($body.Mentioned -join ', ')
        }
        Write-Preview -Title 'Add comment' -Rows $rows -Body $body.Markdown -BodyLabel 'Comment'
        exit 0
    }

    $r = Invoke-JiraApi -Config $c -Method POST -Path "/rest/api/2/issue/$Key/comment" -Body @{ body = $body.Wiki }
    Write-Output ("Posted comment on {0}: {1}?focusedCommentId={2}" -f $Key, (Get-IssueUrl $c $Key), $r.id)
} catch {
    Write-Output ("ERROR: " + $_.Exception.Message)
    exit 1
}
