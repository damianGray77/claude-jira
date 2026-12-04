<#
.SYNOPSIS
    Move a Jira ticket to another status (a workflow transition). Previews unless -Yes is given.

.DESCRIPTION
    -List (or no -To) shows the current status and the moves available from it. Which moves exist
    depends on the ticket's current status and type, so always list first when unsure.

    Moves into Closed or Deployed require a Resolution; it defaults to Done. The Account those
    screens also demand is filled from the ticket's own Account.

.EXAMPLE
    .\jira-status.ps1 -Key APP-142 -List
    .\jira-status.ps1 -Key APP-142 -To "Ready For QA" -Assignee "Sam Patel"
    .\jira-status.ps1 -Key APP-142 -To Closed -Resolution Fixed -CommentFile C:\temp\note.md -Yes
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Key,
    [string] $To,
    [string] $Resolution,
    [string] $Assignee,
    [string] $CommentFile,
    [switch] $List,
    [switch] $Yes
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'JiraCommon.psm1') -Force -DisableNameChecking
Initialize-Console

function Get-RequiredFieldNames($t) {
    $names = @()
    if ($t.PSObject.Properties['fields'] -and $t.fields) {
        foreach ($p in $t.fields.PSObject.Properties) {
            if ($p.Value.required -and -not $p.Value.hasDefaultValue) { $names += $p.Name }
        }
    }
    return $names
}

try {
    $c = Get-JiraConfig
    $Key = $Key.Trim().ToUpper()
    $issue = Get-Issue -Config $c -Key $Key
    $ts = @((Invoke-JiraApi -Config $c -Path "/rest/api/2/issue/$Key/transitions?expand=transitions.fields").transitions)

    if ($List -or -not $To) {
        Write-Output ("{0}  {1}" -f $Key, $issue.fields.summary)
        Write-Output ("Current status: {0}   Type: {1}   Assignee: {2}" -f $issue.fields.status.name, $issue.fields.issuetype.name, (Format-User $issue.fields.assignee))
        Write-Output "Moves available from here:"
        foreach ($t in $ts) {
            $req = @(Get-RequiredFieldNames $t | ForEach-Object { if ($_ -eq $AccountFieldId) { 'Account (auto)' } else { $_ } })
            $label = if ($t.name -ieq $t.to.name) { $t.name } else { "$($t.name) -> $($t.to.name)" }
            $extra = if ($req.Count) { '   needs: ' + ($req -join ', ') } else { '' }
            Write-Output ("  - " + $label + $extra)
        }
        exit 0
    }

    $want = $To.Trim()
    $match = @($ts | Where-Object { $_.name -ieq $want -or $_.to.name -ieq $want })
    if ($match.Count -eq 0) { $match = @($ts | Where-Object { $_.name -ilike "*$want*" -or $_.to.name -ilike "*$want*" }) }
    if ($issue.fields.status.name -ieq $want -and $match.Count -eq 0) { throw "$Key is already in '$($issue.fields.status.name)'." }
    if ($match.Count -eq 0) {
        $avail = ($ts | ForEach-Object { $_.to.name } | Select-Object -Unique) -join ', '
        throw "From '$($issue.fields.status.name)', $Key cannot move to '$want'. Available: $avail"
    }
    if ($match.Count -gt 1) {
        $exactTo = @($match | Where-Object { $_.to.name -ieq $want })
        if ($exactTo.Count -eq 1) { $match = $exactTo }
        else { throw ("'$want' matches several moves: " + (($match | ForEach-Object { $_.name }) -join ', ') + '. Be more specific.') }
    }
    $t = $match[0]

    # Required screen fields
    $fields = @{}
    $resolutionName = $null
    $account = $null
    foreach ($f in (Get-RequiredFieldNames $t)) {
        if ($f -eq 'resolution') {
            $allowed = @($t.fields.resolution.allowedValues | ForEach-Object { $_.name })
            $resolutionName = if ($Resolution) { $Resolution } else { 'Done' }
            $hit = @($allowed | Where-Object { $_ -ieq $resolutionName })
            if ($hit.Count -eq 0) { throw "Resolution '$resolutionName' is not allowed here. Choose one of: $($allowed -join ', ')" }
            $resolutionName = $hit[0]
            $fields['resolution'] = @{ name = $resolutionName }
        } elseif ($f -eq $AccountFieldId) {
            $account = Get-IssueAccount $issue
            if (-not $account) { $account = Get-ProjectDefaultAccount -Config $c -ProjectKey $issue.fields.project.key }
            if (-not $account) { throw "$Key has no Account and none could be inferred; set one first with jira-edit -Account." }
        } else {
            throw "The '$($t.name)' move needs field '$f', which this script does not fill. Do this move in Jira directly."
        }
    }
    if ($Resolution -and -not $resolutionName) {
        Write-Verbose "Ignoring -Resolution: this move does not ask for one."
    }

    $newAssignee = $null
    $changeAssignee = $false
    if ($Assignee) { $newAssignee = Resolve-JiraUser -Config $c -Name $Assignee -IssueKey $Key; $changeAssignee = $true }
    $comment = Get-TextBody -Config $c -File $CommentFile -IssueKey $Key

    if (-not $Yes) {
        $rows = [ordered]@{
            'Ticket'     = "$Key  $($issue.fields.summary)"
            'Status'     = "$($issue.fields.status.name) -> $($t.to.name)"
            'Resolution' = $resolutionName
            'Account'    = if ($account) { "$($account.Name) (kept)" } else { $null }
            'Assignee'   = if ($changeAssignee) { "$(Format-User $issue.fields.assignee) -> $(Format-User $newAssignee)$(if ((Format-User $issue.fields.assignee) -eq (Format-User $newAssignee)) { ' (no change)' })" } else { "$(Format-User $issue.fields.assignee) (unchanged)" }
            'Done as'    = (Get-Myself $c).displayName
            'Notifies'   = if ($comment) { $comment.Mentioned -join ', ' } else { $null }
        }
        $cb = if ($comment) { $comment.Markdown } else { $null }
        Write-Preview -Title 'Change status' -Rows $rows -Body $cb -BodyLabel 'Comment'
        exit 0
    }

    $null = Invoke-WithAccountStyle {
        param($style)
        $f2 = @{} + $fields
        if ($account) { $f2[$AccountFieldId] = New-AccountValue -Id $account.Id -Style $style }
        $req = @{ transition = @{ id = $t.id } }
        if ($f2.Count) { $req['fields'] = $f2 }
        if ($comment) { $req['update'] = @{ comment = @(@{ add = @{ body = $comment.Wiki } }) } }
        Invoke-JiraApi -Config $c -Method POST -Path "/rest/api/2/issue/$Key/transitions" -Body $req
    }
    if ($changeAssignee) {
        $aid = if ($newAssignee) { $newAssignee.accountId } else { $null }
        $null = Invoke-JiraApi -Config $c -Method PUT -Path "/rest/api/2/issue/$Key/assignee" -Body (@{ accountId = $aid } | ConvertTo-Json -Compress)
    }
    $after = Get-Issue -Config $c -Key $Key -Fields 'status,assignee,resolution'
    $res = if ($after.fields.resolution) { " ($($after.fields.resolution.name))" } else { '' }
    Write-Output ("{0} is now {1}{2}, {3}: {4}" -f $Key, $after.fields.status.name, $res, (Format-AssignedTo $after.fields.assignee), (Get-IssueUrl $c $Key))
    if ($comment) { Write-Output "Comment added." }
} catch {
    Write-Output ("ERROR: " + $_.Exception.Message)
    exit 1
}
