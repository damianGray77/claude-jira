<#
.SYNOPSIS
    Change fields on a Jira ticket, or link it to another ticket. Previews unless -Yes is given.

.DESCRIPTION
    Only the fields you pass are touched. "none" clears -DueDate, -Unit and -Priority.
    -LinkType takes the phrase as Jira shows it: "relates to", "blocks", "is blocked by",
    "duplicates", "is duplicated by", "clones" ... read as "<Key> <LinkType> <LinkTo>".

.EXAMPLE
    .\jira-edit.ps1 -Key APP-142 -Priority Critical -DueDate 2026-12-15
    .\jira-edit.ps1 -Key APP-142 -AddLabels needs-client -Unit "North Campus" -Yes
    .\jira-edit.ps1 -Key APP-142 -LinkTo APP-118 -LinkType "is blocked by" -Yes
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Key,
    [string] $Summary,
    [string] $DescriptionFile,
    [string] $Priority,
    [string] $DueDate,
    [string[]] $AddLabels,
    [string[]] $RemoveLabels,
    [string] $Unit,
    [string] $Parent,
    [string] $Account,
    [string] $LinkTo,
    [string] $LinkType = 'relates to',
    [switch] $Yes
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'JiraCommon.psm1') -Force -DisableNameChecking
Initialize-Console

function Split-List($v) { return @($v | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() -replace '\s+', '-' } | Where-Object { $_ }) }
function Is-None([string] $v) { return $v -match '^(none|clear|empty|-)$' }

try {
    $c = Get-JiraConfig
    $Key = $Key.Trim().ToUpper()
    $issue = Get-Issue -Config $c -Key $Key -Fields 'summary,status,priority,duedate,labels,customfield_10700,customfield_11719,parent,description,project,issuetype'
    $f = $issue.fields

    $fields = @{}
    $update = @{}
    $rows = [ordered]@{ 'Ticket' = "$Key  $($f.summary)" }
    $newAccount = $null
    $desc = $null

    if ($Summary) { $fields['summary'] = $Summary; $rows['Summary'] = "$($f.summary) -> $Summary" }
    if ($DescriptionFile) {
        $desc = Get-TextBody -Config $c -File $DescriptionFile -IssueKey $Key
        if (-not $desc) { throw 'The description file is empty.' }
        $fields['description'] = $desc.Wiki
        $rows['Description'] = 'replaced (new text below; the old text is overwritten)'
    }
    if ($Priority) {
        $old = if ($f.priority) { $f.priority.name } else { 'none' }
        if (Is-None $Priority) { $fields['priority'] = $null; $rows['Priority'] = "$old -> none" }
        else { $fields['priority'] = @{ name = $Priority }; $rows['Priority'] = "$old -> $Priority" }
    }
    if ($DueDate) {
        $old = if ($f.duedate) { $f.duedate } else { 'none' }
        if (Is-None $DueDate) { $fields['duedate'] = $null; $rows['Due'] = "$old -> none" }
        else {
            try { $d = ([datetime]::Parse($DueDate)).ToString('yyyy-MM-dd') } catch { throw "Due date '$DueDate' is not a date (use yyyy-MM-dd)." }
            $fields['duedate'] = $d; $rows['Due'] = "$old -> $d"
        }
    }
    $add = Split-List $AddLabels; $rem = Split-List $RemoveLabels
    if ($add.Count -or $rem.Count) {
        $ops = @()
        foreach ($l in $add) { $ops += @{ add = $l } }
        foreach ($l in $rem) { $ops += @{ remove = $l } }
        $update['labels'] = $ops
        $rows['Labels'] = (@($add | ForEach-Object { "+$_" }) + @($rem | ForEach-Object { "-$_" })) -join ' '
    }
    if ($Unit) {
        $old = Get-FieldValue $f $UnitFieldId; if (-not $old) { $old = 'none' }
        if (Is-None $Unit) { $fields[$UnitFieldId] = $null; $rows['Unit'] = "$old -> none" }
        else { $fields[$UnitFieldId] = $Unit; $rows['Unit'] = "$old -> $Unit" }
    }
    if ($Parent) {
        $Parent = $Parent.Trim().ToUpper()
        $p = Get-Issue -Config $c -Key $Parent -Fields 'summary'
        $fields['parent'] = @{ key = $Parent }
        $old = if ($f.parent) { $f.parent.key } else { 'none' }
        $rows['Parent'] = "$old -> $Parent  $($p.fields.summary)"
    }
    if ($Account) {
        $newAccount = Resolve-Account -Config $c -Account $Account
        $old = Get-IssueAccount $issue
        $rows['Account'] = "$(if ($old) { $old.Name } else { 'none' }) -> $($newAccount.Name)"
    }

    $link = $null
    if ($LinkTo) {
        $LinkTo = $LinkTo.Trim().ToUpper()
        $other = Get-Issue -Config $c -Key $LinkTo -Fields 'summary'
        $lt = @((Invoke-JiraApi -Config $c -Path '/rest/api/2/issueLinkType').issueLinkTypes)
        $phrase = $LinkType.Trim()
        $out = @($lt | Where-Object { $_.outward -ieq $phrase -or $_.name -ieq $phrase })
        $in  = @($lt | Where-Object { $_.inward -ieq $phrase })
        if ($out.Count -ge 1) { $link = @{ type = $out[0]; dir = 'outward'; text = $out[0].outward } }
        elseif ($in.Count -ge 1) { $link = @{ type = $in[0]; dir = 'inward'; text = $in[0].inward } }
        else {
            $opts = ($lt | ForEach-Object { "'$($_.outward)' / '$($_.inward)'" }) -join ', '
            throw "Unknown link type '$LinkType'. Use one of: $opts"
        }
        $rows['Link'] = "$Key $($link.text) $LinkTo  ($($other.fields.summary))"
    }

    if ($rows.Count -le 1) { throw 'Nothing to change. Pass at least one field to edit or -LinkTo.' }

    if (-not $Yes) {
        $rows['Edited by'] = (Get-Myself $c).displayName
        $db = if ($desc) { $desc.Markdown } else { $null }
        Write-Preview -Title 'Edit ticket' -Rows $rows -Body $db -BodyLabel 'New description'
        exit 0
    }

    if ($fields.Count -or $update.Count -or $newAccount) {
        $null = Invoke-WithAccountStyle {
            param($style)
            $f2 = @{} + $fields
            if ($newAccount) { $f2[$AccountFieldId] = New-AccountValue -Id $newAccount.Id -Style $style }
            $req = @{}
            if ($f2.Count) { $req['fields'] = $f2 }
            if ($update.Count) { $req['update'] = $update }
            Invoke-JiraApi -Config $c -Method PUT -Path "/rest/api/2/issue/$Key" -Body $req
        }
        Write-Output ("Updated {0}: {1}" -f $Key, (Get-IssueUrl $c $Key))
    }
    if ($link) {
        # Jira stores "A blocks B" as outwardIssue=B seen from A, which in the POST body means
        # inwardIssue=A, outwardIssue=B. Verified by reading the link back after the live test.
        if ($link.dir -eq 'outward') { $body = @{ type = @{ name = $link.type.name }; inwardIssue = @{ key = $Key }; outwardIssue = @{ key = $LinkTo } } }
        else { $body = @{ type = @{ name = $link.type.name }; inwardIssue = @{ key = $LinkTo }; outwardIssue = @{ key = $Key } } }
        $null = Invoke-JiraApi -Config $c -Method POST -Path '/rest/api/2/issueLink' -Body $body
        Write-Output ("Linked: {0} {1} {2}" -f $Key, $link.text, $LinkTo)
    }
} catch {
    Write-Output ("ERROR: " + $_.Exception.Message)
    exit 1
}
