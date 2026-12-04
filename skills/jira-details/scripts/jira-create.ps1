<#
.SYNOPSIS
    Create a Jira ticket. Previews unless -Yes is given.

.DESCRIPTION
    Account (required on every project) defaults to the parent ticket's Account, or failing that
    to the one the project's recent tickets use. -Account overrides it by key, name or id.

    With -Parent: a sub-task type makes a sub-task of that ticket; any other type under an Epic
    makes a child of the epic. The project defaults to the parent's.

.EXAMPLE
    .\jira-create.ps1 -ListTypes -Project APP
    .\jira-create.ps1 -Project APP -Type Bug -Summary "Booking page shows 0 hours" -DescriptionFile C:\temp\desc.md -Assignee "Jordan Lee" -Unit "North Campus"
    .\jira-create.ps1 -Parent APP-120 -Type "Improvement Sub-task" -Summary "Export one row per email" -Yes
#>
[CmdletBinding()]
param(
    [string] $Project,
    [string] $Type = 'Task',
    [string] $Summary,
    [string] $DescriptionFile,
    [string] $Parent,
    [string] $Assignee,
    [string] $Priority,
    [string] $Account,
    [string] $Unit,
    [string[]] $Labels,
    [string] $DueDate,
    [switch] $ListTypes,
    [switch] $Yes
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'JiraCommon.psm1') -Force -DisableNameChecking
Initialize-Console

try {
    $c = Get-JiraConfig

    $parentIssue = $null
    if ($Parent) {
        $Parent = $Parent.Trim().ToUpper()
        $parentIssue = Get-Issue -Config $c -Key $Parent
        if (-not $Project) { $Project = $parentIssue.fields.project.key }
    }
    if (-not $Project) { throw 'Give -Project (e.g. APP, WEB, OPS) or -Parent.' }
    $Project = $Project.Trim().ToUpper()

    $types = @((Invoke-JiraApi -Config $c -Path "/rest/api/2/issue/createmeta/$Project/issuetypes").issueTypes)
    if ($ListTypes) {
        Write-Output "Issue types in ${Project}:"
        foreach ($t in $types) { Write-Output ("  - " + $t.name + $(if ($t.subtask) { '  (sub-task: needs -Parent)' } else { '' })) }
        exit 0
    }
    if (-not $Summary) { throw 'Give a -Summary (the ticket title).' }

    $itype = @($types | Where-Object { $_.name -ieq $Type.Trim() })
    if ($itype.Count -eq 0) { $itype = @($types | Where-Object { $_.name -ilike ($Type.Trim() + '*') }) }
    if ($itype.Count -ne 1) { throw ("Issue type '$Type' not found (or ambiguous) in $Project. Types: " + (($types | ForEach-Object { $_.name }) -join ', ')) }
    $itype = $itype[0]

    if ($itype.subtask -and -not $parentIssue) { throw "'$($itype.name)' is a sub-task type, so it needs -Parent <KEY>." }
    if ($parentIssue -and -not $itype.subtask -and $parentIssue.fields.issuetype.name -ne 'Epic') {
        $subs = ($types | Where-Object { $_.subtask } | ForEach-Object { $_.name }) -join ', '
        throw "$Parent is a $($parentIssue.fields.issuetype.name), not an Epic, so the new ticket must be a sub-task type: $subs"
    }
    if ($parentIssue -and $parentIssue.fields.project.key -ne $Project) { throw "$Parent is in project $($parentIssue.fields.project.key), not $Project." }

    # Account: explicit > parent's > project's usual
    $acct = $null; $acctWhy = ''
    if ($Account) { $acct = Resolve-Account -Config $c -Account $Account; $acctWhy = 'as given' }
    elseif ($parentIssue) { $acct = Get-IssueAccount $parentIssue; $acctWhy = "from $Parent" }
    if (-not $acct) { $acct = Get-ProjectDefaultAccount -Config $c -ProjectKey $Project; $acctWhy = "$Project's usual account" }
    if (-not $acct) { throw "No Account could be inferred for $Project. Pass -Account <key or name>." }

    $assigneeUser = $null
    if ($Assignee) { $assigneeUser = Resolve-JiraUser -Config $c -Name $Assignee -ProjectKey $Project }

    $desc = Get-TextBody -Config $c -File $DescriptionFile

    $due = $null
    if ($DueDate) {
        try { $due = ([datetime]::Parse($DueDate)).ToString('yyyy-MM-dd') } catch { throw "Due date '$DueDate' is not a date (use yyyy-MM-dd)." }
    }
    $labelList = @($Labels | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() -replace '\s+', '-' } | Where-Object { $_ })

    if (-not $Yes) {
        # With no -Assignee, Jira applies the project's default -- often the project lead, not
        # nobody. Say who that will be rather than promising "Unassigned".
        $defaultAssignee = 'Unassigned'
        if (-not $Assignee) {
            try {
                $proj = Invoke-JiraApi -Config $c -Path "/rest/api/2/project/$Project"
                if ($proj.assigneeType -eq 'PROJECT_LEAD' -and $proj.lead) { $defaultAssignee = "$($proj.lead.displayName) (project default)" }
                else { $defaultAssignee = 'Unassigned (project default)' }
            } catch { $defaultAssignee = "project default" }
        }
        $rows = [ordered]@{
            'Project'  = "$Project"
            'Type'     = $itype.name
            'Parent'   = if ($parentIssue) { "$Parent  $($parentIssue.fields.summary)" } else { $null }
            'Summary'  = $Summary
            'Account'  = "$($acct.Name) ($acctWhy)"
            'Unit'     = $Unit
            'Assignee' = if ($Assignee) { Format-User $assigneeUser } else { $defaultAssignee }
            'Priority' = $Priority
            'Due'      = $due
            'Labels'   = ($labelList -join ', ')
            'Reporter' = (Get-Myself $c).displayName
            'Notifies' = if ($desc) { $desc.Mentioned -join ', ' } else { $null }
        }
        $db = if ($desc) { $desc.Markdown } else { '(no description)' }
        Write-Preview -Title 'Create ticket' -Rows $rows -Body $db -BodyLabel 'Description'
        exit 0
    }

    $created = Invoke-WithAccountStyle {
        param($style)
        $f = @{
            project   = @{ key = $Project }
            issuetype = @{ id = $itype.id }
            summary   = $Summary
        }
        $f[$AccountFieldId] = New-AccountValue -Id $acct.Id -Style $style
        if ($parentIssue) { $f['parent'] = @{ key = $Parent } }
        if ($desc) { $f['description'] = $desc.Wiki }
        if ($assigneeUser) { $f['assignee'] = @{ accountId = $assigneeUser.accountId } }
        if ($Priority) { $f['priority'] = @{ name = $Priority } }
        if ($Unit) { $f[$UnitFieldId] = $Unit }
        if ($due) { $f['duedate'] = $due }
        if ($labelList.Count) { $f['labels'] = $labelList }
        Invoke-JiraApi -Config $c -Method POST -Path '/rest/api/2/issue' -Body @{ fields = $f }
    }

    $after = Get-Issue -Config $c -Key $created.key -Fields 'status,assignee'
    Write-Output ("Created {0} ({1}, status {2}, {3}): {4}" -f $created.key, $itype.name, $after.fields.status.name, (Format-AssignedTo $after.fields.assignee), (Get-IssueUrl $c $created.key))
} catch {
    Write-Output ("ERROR: " + $_.Exception.Message)
    exit 1
}
