<#
    JiraCommon.psm1 -- shared plumbing for the claude-jira write scripts.

    The one rule this module exists to enforce: credentials are loaded HERE, inside the script
    process, and never printed, returned to the caller's output, or passed on a command line.
    Claude runs the scripts; it never reads credentials.psd1 and never sees a token.

    Keep this file ASCII-only. Windows PowerShell 5.1 decodes a BOM-less .ps1/.psm1 as the ANSI
    codepage, so a literal em dash or non-breaking space in the source turns into mojibake.
#>

Set-StrictMode -Version 2

# Atlassian and Tempo accept only TLS 1.2+. Windows PowerShell 5.1 on an older or unpatched .NET
# Framework can still default to TLS 1.0, which fails every call with "could not create SSL/TLS
# secure channel". Runs on import, so every script that loads this module gets it. -bor ADDS
# TLS 1.2 rather than replacing the list, so a machine that already allows TLS 1.3 keeps it.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$script:CredentialFile = Join-Path $PSScriptRoot 'credentials.psd1'
# A credentials.path file (written by install.ps1 -CredentialsFrom) names a credentials file kept
# elsewhere, so a machine that already has one doesn't end up with a second copy of the tokens.
$script:CredentialPointer = Join-Path $PSScriptRoot 'credentials.path'
if (-not (Test-Path -LiteralPath $script:CredentialFile) -and (Test-Path -LiteralPath $script:CredentialPointer)) {
    $script:CredentialFile = ([IO.File]::ReadAllText($script:CredentialPointer)).Trim()
}
# Testing hook: point at a credentials file elsewhere without copying it next to the scripts.
if ($env:CLAUDE_JIRA_CREDENTIALS) { $script:CredentialFile = $env:CLAUDE_JIRA_CREDENTIALS }
$script:AccountFieldId = 'customfield_10700'   # Tempo "Account" -- required on every project
$script:UnitFieldId    = 'customfield_11719'   # "Unit" -- free text: which client unit/site the work is for
$script:AccountStyle   = $null                 # 'number' or 'object', learned on first write
$script:Myself         = $null

# --- console ---------------------------------------------------------------------------------

function Initialize-Console {
    # Ticket text is full of smart quotes and dashes; without this they print as '?'.
    try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
}

# --- credentials -------------------------------------------------------------------------------

function Get-JiraConfig {
    param([switch] $RequireTempo)

    if (-not (Test-Path $script:CredentialFile)) {
        throw ("No credentials file yet ($script:CredentialFile). " +
               "Run setup-credentials.ps1 in a PowerShell window (not through Claude) to create it.")
    }
    $c = Import-PowerShellDataFile $script:CredentialFile
    foreach ($k in 'jira_url', 'jira_email', 'jira_api_token') {
        if (-not $c.ContainsKey($k) -or [string]::IsNullOrWhiteSpace([string]$c[$k])) {
            throw "credentials.psd1 is missing '$k'. Re-run setup-credentials.ps1."
        }
    }
    $c['jira_url'] = ([string]$c['jira_url']).TrimEnd('/')
    $hasTempo = $c.ContainsKey('tempo_auth') -and -not [string]::IsNullOrWhiteSpace([string]$c['tempo_auth'])
    if (-not $c.ContainsKey('tempo_url') -or [string]::IsNullOrWhiteSpace([string]$c['tempo_url'])) {
        $c['tempo_url'] = 'https://api.us.tempo.io/4/'
    }
    $c['tempo_url'] = ([string]$c['tempo_url']).TrimEnd('/')
    $c['has_tempo'] = $hasTempo
    if ($RequireTempo -and -not $hasTempo) {
        throw "This needs a Tempo API token, and credentials.psd1 has none. Re-run setup-credentials.ps1 and add one."
    }
    return $c
}

# --- HTTP ----------------------------------------------------------------------------------------

function Get-ApiErrorDetail {
    param($ErrorRecord)
    $status = $null
    $body = $null
    try { $status = [int]$ErrorRecord.Exception.Response.StatusCode } catch { }
    if ($ErrorRecord.ErrorDetails -and $ErrorRecord.ErrorDetails.Message) {
        $body = $ErrorRecord.ErrorDetails.Message
    }
    $msg = $null
    if ($body) {
        try {
            $j = $body | ConvertFrom-Json
            $parts = @()
            if ($j.PSObject.Properties['errorMessages'] -and $j.errorMessages) { $parts += @($j.errorMessages) }
            if ($j.PSObject.Properties['errors'] -and $j.errors -is [array]) {
                # Tempo: errors is a list of { message }
                foreach ($e in $j.errors) { if ($e.PSObject.Properties['message']) { $parts += [string]$e.message } else { $parts += [string]$e } }
            } elseif ($j.PSObject.Properties['errors'] -and $j.errors) {
                # Jira: errors is an object keyed by field
                foreach ($p in $j.errors.PSObject.Properties) {
                    if ($p.Value -is [string]) { $parts += ($p.Name + ': ' + $p.Value) }
                    else { $parts += ($p.Name + ': ' + ($p.Value | ConvertTo-Json -Compress -Depth 5)) }
                }
            }
            if ($j.PSObject.Properties['message'] -and $j.message) { $parts += [string]$j.message }
            if ($parts.Count -gt 0) { $msg = $parts -join '; ' }
        } catch { }
        if (-not $msg) { $msg = $body }
    }
    if (-not $msg) { $msg = $ErrorRecord.Exception.Message }
    return [pscustomobject]@{ Status = $status; Message = $msg }
}

function Invoke-JiraApi {
    param(
        [Parameter(Mandatory)] [hashtable] $Config,
        [Parameter(Mandatory)] [string] $Path,
        [string] $Method = 'GET',
        $Body = $null
    )
    $pair  = $Config['jira_email'] + ':' + $Config['jira_api_token']
    $token = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($pair))
    $req = @{
        Uri     = $Config['jira_url'] + $Path
        Method  = $Method
        Headers = @{ Authorization = 'Basic ' + $token; Accept = 'application/json' }
    }
    if ($null -ne $Body) {
        # Windows PowerShell sends a [string] body as ISO-8859-1, which mangles any non-ASCII
        # character in a comment. Sending the UTF-8 bytes ourselves avoids that.
        $json = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 20 -Compress }
        $req['Body'] = [Text.Encoding]::UTF8.GetBytes($json)
        $req['ContentType'] = 'application/json; charset=utf-8'
    }
    try {
        return Invoke-RestMethod @req
    } catch {
        $d = Get-ApiErrorDetail $_
        $hint = ''
        if ($d.Status -eq 401) { $hint = ' -- the Jira API token in credentials.psd1 was rejected (expired or revoked?). Make a new one and re-run setup-credentials.ps1.' }
        elseif ($d.Status -eq 403) { $hint = ' -- your Jira account does not have permission for this.' }
        elseif ($d.Status -eq 404) { $hint = ' -- not found, or you cannot see it.' }
        $ex = New-Object System.Exception ("Jira $Method $Path failed ($($d.Status)): $($d.Message)$hint")
        $ex.Data['Status'] = $d.Status
        $ex.Data['Detail'] = $d.Message
        throw $ex
    }
}

function Invoke-TempoApi {
    param(
        [Parameter(Mandatory)] [hashtable] $Config,
        [Parameter(Mandatory)] [string] $Path,
        [string] $Method = 'GET',
        $Body = $null
    )
    if (-not $Config['has_tempo']) { throw 'No Tempo token in credentials.psd1. Re-run setup-credentials.ps1 and add one.' }
    $req = @{
        Uri     = $Config['tempo_url'] + $Path
        Method  = $Method
        Headers = @{ Authorization = 'Bearer ' + $Config['tempo_auth']; Accept = 'application/json' }
    }
    if ($null -ne $Body) {
        $json = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 20 -Compress }
        $req['Body'] = [Text.Encoding]::UTF8.GetBytes($json)
        $req['ContentType'] = 'application/json; charset=utf-8'
    }
    try {
        return Invoke-RestMethod @req
    } catch {
        $d = Get-ApiErrorDetail $_
        $hint = ''
        if ($d.Status -eq 401) { $hint = ' -- the Tempo token in credentials.psd1 was rejected (expired or revoked?). Make a new one and re-run setup-credentials.ps1.' }
        throw "Tempo $Method $Path failed ($($d.Status)): $($d.Message)$hint"
    }
}

# --- people ---------------------------------------------------------------------------------------

function Get-Myself {
    param([hashtable] $Config)
    if (-not $script:Myself) { $script:Myself = Invoke-JiraApi -Config $Config -Path '/rest/api/2/myself' }
    return $script:Myself
}

# Turns a name the user typed ("Jordan", "sam patel", "me", "nobody") into a Jira user.
# Returns $null for unassigned. Throws, listing the candidates, when the name is ambiguous --
# guessing between two people is exactly the mistake that must not happen silently.
function Resolve-JiraUser {
    param(
        [Parameter(Mandatory)] [hashtable] $Config,
        [Parameter(Mandatory)] [string] $Name,
        [string] $IssueKey,
        [string] $ProjectKey
    )
    $n = $Name.Trim()
    if ($n -match '^(me|myself|self)$') { return (Get-Myself $Config) }
    if ($n -match '^(none|nobody|unassigned|unassign|-)$') { return $null }

    $q = [uri]::EscapeDataString($n)
    $users = @()
    if ($IssueKey) {
        $users = @(Invoke-JiraApi -Config $Config -Path "/rest/api/2/user/assignable/search?issueKey=$IssueKey&query=$q&maxResults=20" | ForEach-Object { $_ })
    } elseif ($ProjectKey) {
        $users = @(Invoke-JiraApi -Config $Config -Path "/rest/api/2/user/assignable/search?project=$ProjectKey&query=$q&maxResults=20" | ForEach-Object { $_ })
    }
    if ($users.Count -eq 0) {
        $users = @(Invoke-JiraApi -Config $Config -Path "/rest/api/2/user/search?query=$q&maxResults=20" | ForEach-Object { $_ })
    }
    # Invoke-RestMethod hands back a JSON array as ONE object in Windows PowerShell; the
    # ForEach-Object above unrolls it. Without that, four matches looked like a single user.
    $users = @($users | Where-Object { $_.active -and $_.accountType -eq 'atlassian' })
    if ($users.Count -eq 0) { throw "No active Jira user matches '$n'." }
    if ($users.Count -eq 1) { return $users[0] }

    $exact = @($users | Where-Object { $_.displayName -ieq $n })
    if ($exact.Count -eq 1) { return $exact[0] }
    $first = @($users | Where-Object { $_.displayName -imatch ('^' + [regex]::Escape($n) + '\b') })
    if ($first.Count -eq 1) { return $first[0] }

    $list = ($users | ForEach-Object { $_.displayName }) -join ', '
    throw "'$n' matches more than one person: $list. Use the full name."
}

function Format-User {
    param($User)
    if ($null -eq $User) { return 'Unassigned' }
    return [string]$User.displayName
}

# For sentences: "assigned to Jordan Lee" / "unassigned".
function Format-AssignedTo {
    param($User)
    if ($null -eq $User) { return 'unassigned' }
    return 'assigned to ' + [string]$User.displayName
}

# @[Full Name] -> Jira wiki mention. Square brackets keep multi-word names unambiguous.
function Expand-Mentions {
    param([hashtable] $Config, [string] $Text, [string] $IssueKey)
    $mentioned = New-Object System.Collections.Generic.List[string]
    $result = [regex]::Replace($Text, '@\[([^\]]+)\]', {
        param($m)
        $u = Resolve-JiraUser -Config $Config -Name $m.Groups[1].Value -IssueKey $IssueKey
        if ($null -eq $u) { return $m.Value }
        $mentioned.Add([string]$u.displayName) | Out-Null
        return '[~accountid:' + $u.accountId + ']'
    })
    return [pscustomobject]@{ Text = $result; Mentioned = @($mentioned) }
}

# Same idea for JQL: @[Name] -> the person's account id, so "assignee = @[Jordan Lee]" works.
function Expand-JqlNames {
    param([hashtable] $Config, [string] $Jql)
    return [regex]::Replace($Jql, '@\[([^\]]+)\]', {
        param($m)
        $u = Resolve-JiraUser -Config $Config -Name $m.Groups[1].Value
        if ($null -eq $u) { return 'EMPTY' }
        return '"' + $u.accountId + '"'
    })
}

# --- text ------------------------------------------------------------------------------------------

function Read-TextFile {
    param([Parameter(Mandatory)] [string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "File not found: $Path" }
    $full = (Resolve-Path -LiteralPath $Path).ProviderPath
    return [IO.File]::ReadAllText($full, [Text.Encoding]::UTF8).Trim()
}

function Convert-InlineMarkdown {
    param([string] $Line)
    # Leave `code` spans alone: split on them, convert the rest, put {{code}} back.
    $parts = [regex]::Split($Line, '(`[^`]+`)')
    $out = New-Object System.Text.StringBuilder
    $B = [string][char]1
    foreach ($p in $parts) {
        if ($p -match '^`([^`]+)`$') { [void]$out.Append('{{' + $Matches[1] + '}}'); continue }
        $s = $p
        $s = [regex]::Replace($s, '\[([^\]]+)\]\((https?://[^)\s]+)\)', '[$1|$2]')
        $s = [regex]::Replace($s, '\*\*(.+?)\*\*', ($B + '$1' + $B))
        $s = [regex]::Replace($s, '__(.+?)__', ($B + '$1' + $B))
        $s = [regex]::Replace($s, '(?<![\*\w])\*(?!\s)([^*\r\n]+?)(?<!\s)\*(?![\*\w])', '_$1_')
        $s = [regex]::Replace($s, '~~(.+?)~~', '-$1-')
        $s = $s.Replace($B, '*')
        [void]$out.Append($s)
    }
    return $out.ToString()
}

# Claude writes Markdown; Jira's v2 API takes wiki markup. This covers what tickets actually use:
# headings, bullets and numbered lists (nested by indent), bold/italic/strike, inline code, code
# blocks, links, quotes and tables. Anything else passes through as plain text.
function Convert-MarkdownToWiki {
    param([string] $Markdown)
    $lines = $Markdown -replace "`r`n", "`n" -split "`n"
    $out = New-Object System.Collections.Generic.List[string]
    $inCode = $false
    foreach ($line in $lines) {
        if ($line -match '^\s*```\s*([\w+#-]*)\s*$') {
            if ($inCode) { $out.Add('{code}'); $inCode = $false }
            else {
                $lang = $Matches[1]
                if ($lang) { $out.Add('{code:' + $lang + '}') } else { $out.Add('{code}') }
                $inCode = $true
            }
            continue
        }
        if ($inCode) { $out.Add($line); continue }

        if ($line -match '^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?\s*$') {
            # table separator: the row above it was the header
            if ($out.Count -gt 0 -and $out[$out.Count - 1] -match '^\|') {
                $hdr = $out[$out.Count - 1].Trim().Trim('|') -split '\|'
                $out[$out.Count - 1] = '||' + (($hdr | ForEach-Object { $_.Trim() }) -join '||') + '||'
            }
            continue
        }
        if ($line -match '^\s*\|.*\|\s*$') {
            $cells = $line.Trim().Trim('|') -split '\|'
            $out.Add('|' + (($cells | ForEach-Object { Convert-InlineMarkdown $_.Trim() }) -join '|') + '|')
            continue
        }
        if ($line -match '^(#{1,6})\s+(.*)$') {
            $out.Add('h' + $Matches[1].Length + '. ' + (Convert-InlineMarkdown $Matches[2]))
            continue
        }
        if ($line -match '^(\s*)[-*+]\s+(.*)$') {
            $level = [math]::Floor($Matches[1].Replace("`t", '  ').Length / 2) + 1
            $out.Add(('*' * $level) + ' ' + (Convert-InlineMarkdown $Matches[2]))
            continue
        }
        if ($line -match '^(\s*)\d+[.)]\s+(.*)$') {
            $level = [math]::Floor($Matches[1].Replace("`t", '  ').Length / 2) + 1
            $out.Add(('#' * $level) + ' ' + (Convert-InlineMarkdown $Matches[2]))
            continue
        }
        if ($line -match '^>\s?(.*)$') { $out.Add('bq. ' + (Convert-InlineMarkdown $Matches[1])); continue }
        if ($line -match '^\s*(-{3,}|\*{3,})\s*$') { $out.Add('----'); continue }
        $out.Add((Convert-InlineMarkdown $line))
    }
    if ($inCode) { $out.Add('{code}') }
    return ($out -join "`n")
}

function Get-TextBody {
    # One place that turns -BodyFile / -Text into wiki markup with mentions resolved.
    param([hashtable] $Config, [string] $File, [string] $Text, [string] $IssueKey, [string] $What = 'text')
    $raw = $null
    if ($File) { $raw = Read-TextFile $File }
    elseif ($Text) { $raw = $Text.Trim() }
    if (-not $raw) { return $null }
    $m = Expand-Mentions -Config $Config -Text $raw -IssueKey $IssueKey
    return [pscustomobject]@{ Markdown = $raw; Wiki = (Convert-MarkdownToWiki $m.Text); Mentioned = $m.Mentioned }
}

# --- issues and accounts ------------------------------------------------------------------------------

function Get-Issue {
    param([hashtable] $Config, [string] $Key, [string] $Fields = 'summary,status,assignee,issuetype,project,priority,customfield_10700,customfield_11719,parent,labels,duedate,reporter')
    return Invoke-JiraApi -Config $Config -Path ("/rest/api/2/issue/" + $Key.ToUpper() + "?fields=" + $Fields)
}

function Get-IssueUrl {
    param([hashtable] $Config, [string] $Key)
    return $Config['jira_url'] + '/browse/' + $Key
}

function Get-FieldValue {
    param($Fields, [string] $Name)
    if ($null -eq $Fields) { return $null }
    $p = $Fields.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

# An issue's Account, as { Id; Key; Name }. $null when the field is empty.
function Get-IssueAccount {
    param($Issue)
    $a = Get-FieldValue $Issue.fields $script:AccountFieldId
    if ($null -eq $a) { return $null }
    $key = $null
    try { $key = $a.optionProperties.key } catch { }
    return [pscustomobject]@{ Id = [int]$a.id; Key = $key; Name = [string]$a.value }
}

# Account by key, name or id. Uses Tempo's account list when there is a Tempo token; without one,
# only a numeric id can be given explicitly (the default-from-project path still works).
function Resolve-Account {
    param([hashtable] $Config, [string] $Account)
    $a = $Account.Trim()
    if ($Config['has_tempo']) {
        $all = @((Invoke-TempoApi -Config $Config -Path '/accounts?limit=1000').results | Where-Object { $_.status -eq 'OPEN' })
        $hit = @($all | Where-Object { [string]$_.id -eq $a -or $_.key -ieq $a -or $_.name -ieq $a })
        if ($hit.Count -eq 0) { $hit = @($all | Where-Object { $_.name -ilike "*$a*" -or $_.key -ilike "*$a*" }) }
        if ($hit.Count -eq 1) { return [pscustomobject]@{ Id = [int]$hit[0].id; Key = $hit[0].key; Name = $hit[0].name } }
        if ($hit.Count -gt 1) { throw ("Account '$a' matches several: " + (($hit | ForEach-Object { "$($_.key) ($($_.name))" }) -join ', ') + '. Use the key.') }
        throw "No open Tempo account matches '$a'."
    }
    if ($a -match '^\d+$') { return [pscustomobject]@{ Id = [int]$a; Key = $null; Name = "account id $a" } }
    throw "Looking up an Account by name needs a Tempo token. Pass the numeric account id, or leave -Account off to use the project's usual one."
}

# The Account the project's most recent tickets use. Every project bills to one account in
# practice (every APP ticket bills to the same client), so this is the right default.
function Get-ProjectDefaultAccount {
    param([hashtable] $Config, [string] $ProjectKey)
    $jql = [uri]::EscapeDataString("project = $ProjectKey AND cf[10700] is not EMPTY ORDER BY created DESC")
    $r = Invoke-JiraApi -Config $Config -Path "/rest/api/3/search/jql?jql=$jql&maxResults=1&fields=customfield_10700"
    if ($r.issues -and @($r.issues).Count -gt 0) { return Get-IssueAccount @($r.issues)[0] }
    return $null
}

function New-AccountValue {
    param([int] $Id, [string] $Style)
    if ($Style -eq 'object') { return @{ id = $Id } }
    return $Id
}

# Writes that carry the Account field go through here. The field is a Tempo app field, and the
# shape it accepts (bare number vs {id}) is not documented in the create metadata, so try one and
# fall back to the other when Jira rejects the Account field specifically. A 400 creates nothing,
# so the retry is safe.
function Invoke-WithAccountStyle {
    param([scriptblock] $Action)
    $styles = if ($script:AccountStyle) { @($script:AccountStyle) } else { @('number', 'object') }
    $last = $null
    foreach ($s in $styles) {
        try {
            $r = & $Action $s
            $script:AccountStyle = $s
            return $r
        } catch {
            $last = $_
            $detail = [string]$_.Exception.Data['Detail']
            if ($_.Exception.Data['Status'] -eq 400 -and $detail -match $script:AccountFieldId) { continue }
            throw
        }
    }
    throw $last
}

# --- preview / output ---------------------------------------------------------------------------------

function Write-Preview {
    param([string] $Title, [System.Collections.Specialized.OrderedDictionary] $Rows, [string] $Body, [string] $BodyLabel = 'Text')
    Write-Output "PREVIEW -- nothing has been sent to Jira yet."
    Write-Output ""
    Write-Output $Title
    $w = 0
    foreach ($k in $Rows.Keys) { if ($k.Length -gt $w) { $w = $k.Length } }
    foreach ($k in $Rows.Keys) {
        $v = $Rows[$k]
        if ($null -eq $v -or [string]$v -eq '') { continue }
        Write-Output ('  ' + $k.PadRight($w) + ' : ' + $v)
    }
    if ($Body) {
        Write-Output ""
        Write-Output ("  " + $BodyLabel + ":")
        foreach ($l in ($Body -split "`n")) { Write-Output ('    ' + $l) }
    }
    Write-Output ""
    Write-Output "Show this to the user. Run the same command again with -Yes only after they say to send it."
}

function Format-Hours {
    param([int] $Seconds)
    $h = [math]::Floor($Seconds / 3600); $m = [math]::Floor(($Seconds % 3600) / 60)
    if ($h -and $m) { return "${h}h ${m}m" }
    if ($h) { return "${h}h" }
    return "${m}m"
}

Export-ModuleMember -Function * -Variable AccountFieldId, UnitFieldId
