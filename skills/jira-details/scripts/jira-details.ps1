<#
.SYNOPSIS
    Fetch JIRA ticket(s) and emit finished markdown.

.DESCRIPTION
    This exists so that a JIRA lookup costs one call and one permission prompt instead of a
    credential query per setting, a fetch per ticket, and a large JSON payload landing in the
    caller's context to be hand-formatted. The output template is fixed, so none of that work
    needed a model in the loop -- only the reading of the result does.

    Everything is written to stdout as markdown. Nothing is cached, and nothing is written to
    disk unless -OutFile or -Download asks for it.

.PARAMETER Keys
    One or more ticket keys (e.g. APP-142). Case-insensitive; uppercased before use.

.PARAMETER Deep
    Also expand each direct child in full, one level only. Grandchildren are still listed under
    their parent but never expanded, so output stays bounded on a large epic.

.PARAMETER Download
    Also save the ticket's attachments to disk. The attachment table gives a content URL, but that
    URL needs the same credentials this script already holds -- so without this the caller is left
    holding a link it cannot follow.

.PARAMETER DownloadPath
    Root directory for -Download. Defaults to %TEMP%\jira-attachments so that a fetch never drops
    files into a working copy. Each ticket gets its own subdirectory, because the same filename
    recurs across tickets -- two tickets can both carry a file called spec.pdf.

.PARAMETER DownloadFilter
    Wildcard over attachment filenames, e.g. '*.xlsm'. Without it every attachment is fetched,
    which on a ticket carrying a 3 MB PDF is rarely what was wanted.

.EXAMPLE
    .\jira-details.ps1 -Keys APP-142
    .\jira-details.ps1 -Keys APP-142,APP-118 -Deep
    .\jira-details.ps1 -Keys WEB-57 -Download -DownloadFilter *.xlsm
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string[]] $Keys,

    [switch] $Deep,

    [switch] $Full,

    # markdown = compact; the default, because the reader is usually the model rather than a
    #            person. The user usually has the ticket open in Jira already, so what matters
    #            is the whole thing landing in context, not how it looks in a terminal.
    # text     = box-drawn plain text for reading directly out of the tool result. Costs roughly
    #            40% more bytes in borders and padding, which is enough to push a busy epic past
    #            the tool-result size cap and leave the model with a truncated preview.
    [ValidateSet('text', 'markdown')]
    [string] $Render = 'markdown',

    # When set, output is written here instead of to stdout. Pairs with -Render markdown: the
    # caller renders the file rather than reproducing 20k+ characters as its own response, which
    # is far slower to generate than to fetch.
    [string] $OutFile,

    # An attachment is listed with a content URL that needs this script's own credentials to
    # follow, so a caller wanting the bytes has no way to get them. Opt-in, because the default
    # contract is that a fetch writes nothing.
    [switch] $Download,

    [string] $DownloadPath,

    [string] $DownloadFilter,

    [int] $Width = 100
)

$ErrorActionPreference = 'Stop'

# The caller relays this output as its own response text, and generating it is far slower than
# fetching it -- the API work is about 1.7s while re-emitting a big ticket takes over a minute.
# So the worklog and child-ticket TABLES, which are reference data rather than reading material,
# collapse to summaries unless -Full is asked for. On a large epic that is ~40% of the output for
# none of the substance; the description and comments, which are the parts actually read, are
# never abridged.
$script:Full = $Full.IsPresent
$script:Render = $Render
$script:Width = $Width

$script:Download = $Download.IsPresent
$script:DownloadFilter = $DownloadFilter

# Defaults under TEMP rather than the working directory: this is usually run from inside a
# repository, and fetching a ticket should not leave untracked files in it.
$script:DownloadRoot = $DownloadPath
if ([string]::IsNullOrWhiteSpace($script:DownloadRoot)) {
    $script:DownloadRoot = Join-Path $env:TEMP 'jira-attachments'
}

# Box-drawing characters by code point rather than as literals. A BOM-less .ps1 is decoded as the
# ANSI codepage by Windows PowerShell, so a literal box character in this file would arrive as
# two mojibake bytes -- the same trap that mangled em-dashes here once already.
$script:B = @{
    TL = [char]0x250C; TR = [char]0x2510; BL = [char]0x2514; BR = [char]0x2518
    H  = [char]0x2500; V  = [char]0x2502
    LT = [char]0x251C; RT = [char]0x2524; TT = [char]0x252C; BT = [char]0x2534; X = [char]0x253C
}

# Wrap on spaces so a long comment stays inside its frame. Existing line breaks are preserved --
# they are usually meaningful in a ticket body.
function Format-Wrap {
    param([string] $Text, [int] $Width)

    # Tabs measure as one character but draw as several, which pushes the box's right edge out of
    # line. Expand them before anything measures the string.
    $out = @()
    foreach ($line in (($Text -replace "`t", '  ') -split '\r?\n')) {
        if ($line.Length -le $Width) { $out += $line; continue }

        # Split the leading whitespace off explicitly. Wrapping on ' ' would otherwise swallow it
        # and drag the first line back to the margin while its own continuations stayed indented.
        $indent = ''
        $body = $line
        if ($line -match '^(\s*)(.*)$') { $indent = $matches[1]; $body = $matches[2] }

        # Continuations sit past the bullet marker, so a wrapped item still reads as one item
        # rather than starting a fresh one underneath.
        $hang = $indent
        if ($body -match '^([-*+]\s+)') { $hang = $indent + (' ' * $matches[1].Length) }

        $current = ''
        $first = $true
        foreach ($word in ($body -split '\s+' | Where-Object { $_ -ne '' })) {
            # A URL can be longer than the whole column. Break it rather than letting one word
            # push the frame's right edge out of alignment with every other line.
            while ($word.Length -gt ($Width - $hang.Length)) {
                if ($current -ne '') { $out += $current; $current = ''; $first = $false }
                $take = $Width - $hang.Length
                if ($take -lt 8) { $take = $Width }
                $out += ($hang + $word.Substring(0, $take))
                $word = $word.Substring($take)
                $first = $false
            }
            if ($word -eq '') { continue }

            if ($current -eq '') {
                $lead = $hang
                if ($first) { $lead = $indent }
                $current = $lead + $word
            } elseif (($current.Length + 1 + $word.Length) -le $Width) {
                $current = $current + ' ' + $word
            } else {
                $out += $current
                $first = $false
                $current = $hang + $word
            }
        }
        if ($current -ne '') { $out += $current }
    }

    return $out
}

# A bordered container -- the text-mode equivalent of the markdown blockquote.
function Format-TextBox {
    param([string] $Text, [string] $Title = '')

    $inner = $script:Width - 4
    $lines = Format-Wrap -Text $Text -Width $inner

    # Size the frame to its contents rather than always to the full width. Padding every short
    # line out to 100 columns roughly doubles the output -- enough to blow past the tool-result
    # size cap on a busy ticket -- and a snug box round a short comment reads better than a
    # mostly-empty one anyway.
    $content = 0
    foreach ($line in $lines) { if ($line.Length -gt $content) { $content = $line.Length } }
    if ($Title -ne '' -and ($Title.Length + 2) -gt $content) { $content = $Title.Length + 2 }
    if ($content -gt $inner) { $content = $inner }
    if ($content -lt 16) { $content = 16 }

    $bar = [string]$script:B.H * ($content + 2)
    $out = @()

    if ($Title -ne '') {
        $label = ' ' + $Title + ' '
        $rest = ($content + 2) - $label.Length
        if ($rest -lt 0) { $rest = 0 }
        $out += ('' + $script:B.TL + $label + ([string]$script:B.H * $rest) + $script:B.TR)
    } else {
        $out += ('' + $script:B.TL + $bar + $script:B.TR)
    }

    foreach ($line in $lines) {
        $pad = $content - $line.Length
        if ($pad -lt 0) { $pad = 0 }
        $out += ('' + $script:B.V + ' ' + $line + (' ' * $pad) + ' ' + $script:B.V)
    }

    $out += ('' + $script:B.BL + $bar + $script:B.BR)
    return $out
}

# One table, rendered either as markdown pipes or as aligned plain-text columns. Keeping the
# choice here means the calling code never has to know which mode it is in.
function Format-Table2 {
    param([string[]] $Columns, [object[]] $Rows, [int] $WrapColumn = -1)

    if ($Rows.Count -eq 0) { return @() }

    if ($script:Render -eq 'markdown') {
        $out = @('| ' + ($Columns -join ' | ') + ' |')
        $out += '| ' + (($Columns | ForEach-Object { '---' }) -join ' | ') + ' |'
        foreach ($r in $Rows) {
            $cells = @($r | ForEach-Object { ('' + $_) -replace '\|', '\|' })
            $out += '| ' + ($cells -join ' | ') + ' |'
        }
        return $out
    }

    # Natural width of every column, then give whatever is left to the wrapped one.
    $widths = @()
    for ($i = 0; $i -lt $Columns.Count; $i++) {
        $w = $Columns[$i].Length
        foreach ($r in $Rows) {
            $len = ('' + $r[$i]).Length
            if ($len -gt $w) { $w = $len }
        }
        $widths += $w
    }

    if ($WrapColumn -ge 0) {
        $fixed = 0
        for ($i = 0; $i -lt $widths.Count; $i++) { if ($i -ne $WrapColumn) { $fixed += $widths[$i] } }
        $overhead = 3 * ($Columns.Count - 1)
        $room = $script:Width - $fixed - $overhead
        if ($room -lt 20) { $room = 20 }
        if ($widths[$WrapColumn] -gt $room) { $widths[$WrapColumn] = $room }
    }

    function Pad { param([string] $S, [int] $W) if ($S.Length -ge $W) { return $S.Substring(0, $W) } return $S + (' ' * ($W - $S.Length)) }

    $sep = ' ' + $script:B.V + ' '
    $out = @()

    $head = @()
    for ($i = 0; $i -lt $Columns.Count; $i++) { $head += (Pad $Columns[$i] $widths[$i]) }
    $out += ($head -join $sep)

    $rule = @()
    foreach ($w in $widths) { $rule += ([string]$script:B.H * $w) }
    $out += ($rule -join ('' + $script:B.H + $script:B.X + $script:B.H))

    foreach ($r in $Rows) {
        $wrapped = @()
        $height = 1
        for ($i = 0; $i -lt $Columns.Count; $i++) {
            $cell = '' + $r[$i]
            if ($i -eq $WrapColumn) {
                $parts = Format-Wrap -Text $cell -Width $widths[$i]
                $wrapped += , $parts
                if ($parts.Count -gt $height) { $height = $parts.Count }
            } else {
                $wrapped += , @($cell)
            }
        }

        for ($line = 0; $line -lt $height; $line++) {
            $cells = @()
            for ($i = 0; $i -lt $Columns.Count; $i++) {
                $val = ''
                if ($line -lt $wrapped[$i].Count) { $val = $wrapped[$i][$line] }
                $cells += (Pad $val $widths[$i])
            }
            $out += ($cells -join $sep)
        }
    }

    return $out
}

# Section heading: markdown hashes, or an underlined caption in text mode.
function Format-Heading {
    param([string] $Text, [string] $Prefix = '##')

    if ($script:Render -eq 'markdown') { return @($Prefix + ' ' + $Text) }
    return @('', $Text, ([string]$script:B.H * [Math]::Min($script:Width, $Text.Length + 4)))
}
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Ticket text routinely contains smart quotes, dashes and accented names. Without this the
# console codepage mangles them on the way out. Note the script itself deliberately stays
# ASCII-only: Windows PowerShell decodes a BOM-less .ps1 as the ANSI codepage, so a non-ASCII
# literal in this file would be corrupted before it was ever printed.
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# --- credentials -------------------------------------------------------------------------
# The API credentials live in credentials.psd1 beside this script, written by
# setup-credentials.ps1. The values sit in a separate data file rather than inline so that reading or editing this
# script -- which happens routinely -- never copies a token into a session transcript.
$script:CredentialFile = Join-Path $PSScriptRoot 'credentials.psd1'
# A credentials.path file (written by install.ps1 -CredentialsFrom) names a credentials file kept
# elsewhere, so a machine that already has one doesn't end up with a second copy of the tokens.
$script:CredentialPointer = Join-Path $PSScriptRoot 'credentials.path'
if (-not (Test-Path -LiteralPath $script:CredentialFile) -and (Test-Path -LiteralPath $script:CredentialPointer)) {
    $script:CredentialFile = ([IO.File]::ReadAllText($script:CredentialPointer)).Trim()
}
if ($env:CLAUDE_JIRA_CREDENTIALS) { $script:CredentialFile = $env:CLAUDE_JIRA_CREDENTIALS }

function Get-JiraCredentials {
    if (-not (Test-Path -LiteralPath $script:CredentialFile)) {
        throw "Jira credentials file not found: $script:CredentialFile"
    }

    # Import-PowerShellDataFile evaluates the file as restricted data -- no commands run, unlike
    # dot-sourcing a .ps1. Its parse errors quote the offending source line, which here would be
    # a token, so the original error is replaced rather than passed through.
    try {
        $data = Import-PowerShellDataFile -LiteralPath $script:CredentialFile -ErrorAction Stop
    } catch {
        throw "$script:CredentialFile is not a valid PowerShell data file -- check its quoting (values are single-quoted; a literal ' is written '')"
    }

    $creds = @{}
    foreach ($name in $data.Keys) {
        $value = [string] $data[$name]
        if (-not [string]::IsNullOrWhiteSpace($value)) { $creds[$name] = $value.Trim() }
    }

    foreach ($required in @('jira_url', 'jira_email', 'jira_api_token')) {
        if (-not $creds.ContainsKey($required)) {
            throw "Missing $required in $script:CredentialFile"
        }
    }

    $creds['jira_url'] = $creds['jira_url'].TrimEnd('/')

    # Tempo is optional. Without it the worklog section still renders from Jira's own worklog
    # data -- just without the author or description, which Jira does not carry for time logged
    # through Tempo.
    if ($creds.ContainsKey('tempo_url')) { $creds['tempo_url'] = $creds['tempo_url'].TrimEnd('/') }

    return $creds
}

# A 401 almost always means a token was rotated on the live app and credentials.psd1 was not
# updated to match -- say so, rather than leaving a bare "(401) Unauthorized".
function Get-ApiErrorText {
    param([System.Management.Automation.ErrorRecord] $ErrorRecord, [string] $Setting)

    $text = $ErrorRecord.Exception.Message
    $response = $ErrorRecord.Exception.Response
    if ($null -ne $response -and [int] $response.StatusCode -eq 401) {
        $text += ' -- ' + $Setting + ' in ' + $script:CredentialFile + ' was rejected (expired, revoked or rotated) -- make a new token and run setup-credentials.ps1 in a PowerShell window'
    }
    return $text
}

# --- rendering ---------------------------------------------------------------------------
# JIRA v3 returns descriptions and comment bodies as Atlassian Document Format (a JSON tree).
# Asking for renderedFields gets HTML instead, which is far closer to what we want -- so the
# HTML path is preferred and the ADF walker below is only a fallback for fields that were not
# rendered.
function Convert-HtmlToMarkdown {
    param([string] $Html)

    if ([string]::IsNullOrWhiteSpace($Html)) { return '' }
    $t = $Html

    $t = $t -replace '(?is)<br\s*/?>', "`n"
    $t = $t -replace '(?is)</p\s*>', "`n`n"
    $t = $t -replace '(?is)<p[^>]*>', ''
    $t = $t -replace '(?is)<li[^>]*>', '- '
    $t = $t -replace '(?is)</li\s*>', "`n"
    $t = $t -replace '(?is)</(ul|ol)\s*>', "`n"
    $t = $t -replace '(?is)<(ul|ol)[^>]*>', "`n"

    for ($i = 6; $i -ge 1; $i--) {
        $t = $t -replace ('(?is)<h' + $i + '[^>]*>'), ("`n" + ('#' * $i) + ' ')
        $t = $t -replace ('(?is)</h' + $i + '\s*>'), "`n"
    }

    $t = $t -replace '(?is)<(strong|b)[^>]*>', '**'
    $t = $t -replace '(?is)</(strong|b)\s*>', '**'
    $t = $t -replace '(?is)<(em|i)[^>]*>', '*'
    $t = $t -replace '(?is)</(em|i)\s*>', '*'
    $t = $t -replace '(?is)<code[^>]*>', '`'
    $t = $t -replace '(?is)</code\s*>', '`'
    $t = $t -replace '(?is)<a [^>]*href="([^"]*)"[^>]*>(.*?)</a\s*>', '[$2]($1)'

    # Anything left is structural noise (tables, spans, media wrappers); drop the tags but keep
    # the text so nothing silently disappears from a ticket.
    $t = $t -replace '(?s)<[^>]+>', ''

    # Rendered HTML carries literal U+00A0 as well as the entity, and a line holding nothing but
    # one is not blank to a regex that only knows about spaces and tabs -- which is what left
    # runs of empty quoted lines in the output. Normalise both to a plain space first.
    $t = $t -replace '&nbsp;', ' '
    $t = $t -replace '\u00A0', ' '
    $t = $t -replace '&amp;',  '&'
    $t = $t -replace '&lt;',   '<'
    $t = $t -replace '&gt;',   '>'
    $t = $t -replace '&quot;', '"'
    $t = $t -replace '&#39;',  "'"

    $t = $t -replace "[ `t]+`n", "`n"
    $t = $t -replace "`n{3,}", "`n`n"

    return $t.Trim()
}

function Convert-AdfToText {
    param($Node)

    if ($null -eq $Node) { return '' }
    $sb = New-Object System.Text.StringBuilder

    if ($null -ne $Node.text) { [void]$sb.Append($Node.text) }

    if ($null -ne $Node.content) {
        foreach ($child in $Node.content) {
            [void]$sb.Append((Convert-AdfToText -Node $child))
        }
    }

    if ($null -ne $Node.type) {
        if ($Node.type -eq 'paragraph' -or $Node.type -eq 'heading' -or $Node.type -eq 'listItem') {
            [void]$sb.Append("`n")
        }
    }

    return $sb.ToString()
}

function Get-BodyText {
    param($Rendered, $Raw)

    if ($null -ne $Rendered -and -not [string]::IsNullOrWhiteSpace([string]$Rendered)) {
        return (Convert-HtmlToMarkdown -Html ([string]$Rendered))
    }
    if ($null -ne $Raw) {
        if ($Raw -is [string]) { return $Raw.Trim() }
        return (Convert-AdfToText -Node $Raw).Trim()
    }
    return '_none_'
}

# Wraps a block of prose in a markdown blockquote so it renders inside a bordered container.
# Two reasons this matters on a busy ticket: a long comment thread runs together into one wall
# of text without it, and ticket bodies routinely contain their own '## Heading' lines, which
# would otherwise outrank the section headings this script emits and wreck the outline. Quoted,
# they stay contained.
function Format-Blockquote {
    param([string] $Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return @('> _none_') }

    $lines = $Text -split "`r?`n"
    $out = @()
    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { $out += '>' } else { $out += ('> ' + $line) }
    }
    return $out
}

# Tempo stamps every entry it creates with the literal string 'time-tracking', which carries no
# information. Treat that as empty so the column can be dropped entirely.
function Get-WorklogComment {
    param($Worklog)

    if ($null -eq $Worklog.comment) { return '' }

    $text = (Convert-AdfToText -Node $Worklog.comment).Trim()
    if ($text -eq 'time-tracking') { return '' }

    # Collapse to a single line: this lands in a table cell.
    return (($text -replace "`r?`n", ' ') -replace '\s{2,}', ' ')
}

function Format-Size {
    param([long] $Bytes)
    if ($Bytes -ge 1048576) { return ('{0:N1} MB' -f ($Bytes / 1048576)) }
    if ($Bytes -ge 1024)    { return ('{0:N1} KB' -f ($Bytes / 1024)) }
    return ("$Bytes B")
}

function Format-Duration {
    param([int] $Seconds)
    $h = [math]::Floor($Seconds / 3600)
    $m = [math]::Floor(($Seconds % 3600) / 60)
    if ($h -gt 0 -and $m -eq 0) { return ("{0}h" -f $h) }
    if ($h -gt 0) { return ("{0}h {1}m" -f $h, $m) }
    return ("{0}m" -f $m)
}

function Get-Name {
    param($Person)
    if ($null -eq $Person) { return 'Unassigned' }
    if ($null -eq $Person.displayName) { return 'Unassigned' }
    return $Person.displayName
}

# --- api ---------------------------------------------------------------------------------
function Invoke-Jira {
    param([hashtable] $Creds, [string] $Path)

    $pair  = $Creds['jira_email'] + ':' + $Creds['jira_api_token']
    $token = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($pair))
    $headers = @{ Authorization = ('Basic ' + $token); Accept = 'application/json' }

    return Invoke-RestMethod -Uri ($Creds['jira_url'] + $Path) -Headers $headers -Method Get
}

function Get-Issue {
    param([hashtable] $Creds, [string] $Key)
    $fields = 'summary,status,assignee,priority,description,comment,worklog,attachment,issuetype,created,updated,reporter,parent'
    return Invoke-Jira -Creds $Creds -Path ('/rest/api/3/issue/' + $Key + '?expand=renderedFields&fields=' + $fields)
}

# Worklogs come from Tempo rather than Jira for two reasons. Jira only knows that "Timesheets by
# Tempo" wrote the entry -- the person and their description live solely in Tempo. And Jira embeds
# at most 20 worklogs in an issue payload, silently, so a busy ticket's total comes out short.
# Tempo returns them all, paged.
function Get-TempoWorklogs {
    param([hashtable] $Creds, [string] $IssueId)

    if (-not $Creds.ContainsKey('tempo_url') -or -not $Creds.ContainsKey('tempo_auth')) { return $null }

    $headers = @{ Authorization = ('Bearer ' + $Creds['tempo_auth']); Accept = 'application/json' }
    $all = @()
    $offset = 0
    $limit = 50

    while ($true) {
        $uri = $Creds['tempo_url'] + '/worklogs/issue/' + $IssueId + '?limit=' + $limit + '&offset=' + $offset
        $page = Invoke-RestMethod -Uri $uri -Headers $headers -Method Get

        if ($null -eq $page.results) { break }
        $all += @($page.results)

        $count = 0
        if ($null -ne $page.metadata -and $null -ne $page.metadata.count) { $count = [int]$page.metadata.count }

        $offset += $limit
        if ($offset -ge $count) { break }
    }

    # The unary comma matters. A plain "return $all" goes through the output pipeline, which
    # unrolls arrays: one entry arrives as a bare PSCustomObject (no .Count in Windows PowerShell
    # 5.1, so the heading read "Worklogs ()"), and zero entries arrive as $null, which the caller
    # takes to mean "Tempo is not configured". Wrapping keeps the array intact either way, while
    # the explicit "return $null" above still signals the unconfigured case.
    return , $all
}

# Tempo identifies authors only by accountId. One bulk call resolves every id on the ticket at
# once, rather than a request per worklog.
function Resolve-UserNames {
    param([hashtable] $Creds, [string[]] $AccountIds)

    $names = @{}
    $ids = @($AccountIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
    if ($ids.Count -eq 0) { return $names }

    $query = ($ids | ForEach-Object { 'accountId=' + [Uri]::EscapeDataString($_) }) -join '&'

    try {
        $result = Invoke-Jira -Creds $Creds -Path ('/rest/api/3/user/bulk?maxResults=200&' + $query)
        foreach ($user in $result.values) { $names[$user.accountId] = $user.displayName }
    } catch {
        # A failed lookup costs the names, not the worklogs -- the caller falls back to the id.
    }

    return $names
}

function Get-ChildIssues {
    param($Children)
    if ($null -eq $Children) { return @() }
    if ($null -eq $Children.issues) { return @() }
    return @($Children.issues)
}

function Get-Children {
    param([hashtable] $Creds, [string] $Key)
    # /search/jql is the current Cloud endpoint; the legacy /search was retired. The response
    # has no "total" -- count issues[] and use isLast to detect a further page.
    $path = '/rest/api/3/search/jql?jql=parent%3D' + $Key + '&fields=summary,status,issuetype,assignee&maxResults=100'
    return Invoke-Jira -Creds $Creds -Path $path
}

# --- attachments on disk -------------------------------------------------------------------
# A filename comes from whoever uploaded it, so it is untrusted input about to become a path.
# Strip any directory structure and anything Windows rejects, so a crafted name cannot write
# outside the target directory.
function Get-SafeFileName {
    param([string] $Name)

    $leaf = ('' + $Name) -replace '^.*[\\/]', ''
    foreach ($ch in [System.IO.Path]::GetInvalidFileNameChars()) { $leaf = $leaf.Replace($ch, '_') }
    $leaf = $leaf.Trim()

    # '.' and '..' survive the filter above but name directories, not files.
    if ($leaf -match '^\.*$') { return 'attachment' }
    if ([string]::IsNullOrWhiteSpace($leaf)) { return 'attachment' }

    return $leaf
}

# The content endpoint answers 302 with a pre-signed S3 URL. The Basic auth header must NOT
# follow that redirect -- S3 rejects a request carrying both its own signature and an
# Authorization header -- so the redirect is caught here and the second leg is issued bare.
function Save-Attachment {
    param([hashtable] $Creds, [string] $Url, [string] $Destination)

    $pair    = $Creds['jira_email'] + ':' + $Creds['jira_api_token']
    $token   = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($pair))
    $headers = @{ Authorization = ('Basic ' + $token) }

    # Windows PowerShell is inconsistent about -MaximumRedirection 0: sometimes it throws on the
    # 302, sometimes it hands the redirect response straight back. Both have to be handled, or
    # the 1-byte redirect body gets written to disk as though it were the attachment.
    $location = ''
    $direct = $null
    try {
        $direct = Invoke-WebRequest -Uri $Url -Headers $headers -UseBasicParsing -MaximumRedirection 0 -ErrorAction Stop
    } catch {
        $response = $_.Exception.Response
        if ($null -eq $response) { throw }

        $code = [int] $response.StatusCode
        if ($code -lt 300 -or $code -ge 400) { throw }

        $location = '' + $response.Headers['Location']
    }

    if ($null -ne $direct) {
        $code = [int] $direct.StatusCode
        if ($code -ge 300 -and $code -lt 400) {
            $location = '' + $direct.Headers['Location']
        } else {
            # Served inline rather than redirected. Re-issue with -OutFile rather than writing
            # $direct.Content, which is a byte[] for binaries but a string for text.
            Invoke-WebRequest -Uri $Url -Headers $headers -OutFile $Destination -UseBasicParsing -ErrorAction Stop | Out-Null
            return
        }
    }

    if ([string]::IsNullOrWhiteSpace($location)) { throw 'Redirected without a Location header.' }

    # Issued bare: the pre-signed URL carries its own signature, and S3 rejects a request that
    # also presents an Authorization header.
    Invoke-WebRequest -Uri $location -OutFile $Destination -UseBasicParsing -ErrorAction Stop | Out-Null
}

function Save-Attachments {
    param([hashtable] $Creds, [string] $Key, $Attachments)

    $list = @()
    if ($null -ne $Attachments) { $list = @($Attachments) }
    if ($list.Count -eq 0) { return }

    if (-not [string]::IsNullOrWhiteSpace($script:DownloadFilter)) {
        $list = @($list | Where-Object { ('' + $_.filename) -like $script:DownloadFilter })
    }

    Write-Output ''
    if ($list.Count -eq 0) {
        Write-Output ('_No attachment on ' + $Key + ' matches ' + $script:DownloadFilter + '._')
        return
    }

    $dir = Join-Path $script:DownloadRoot $Key
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $rows = @()
    foreach ($a in $list) {
        $name   = Get-SafeFileName -Name ('' + $a.filename)
        $target = Join-Path $dir $name

        # One ticket can carry the same filename twice -- e.g. two uploads of the same
        # estimate. Suffix the attachment id rather than letting the second silently win.
        if (Test-Path -LiteralPath $target) {
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($name)
            $ext  = [System.IO.Path]::GetExtension($name)
            $name = $stem + ' (' + $a.id + ')' + $ext
            $target = Join-Path $dir $name
        }

        try {
            Save-Attachment -Creds $Creds -Url ('' + $a.content) -Destination $target
            $rows += , @($name, (Format-Size -Bytes ([long](Get-Item -LiteralPath $target).Length)))
        } catch {
            # One unreadable attachment should not cost the caller the rest of them.
            $rows += , @($name, ('FAILED: ' + $_.Exception.Message))
        }
    }

    Write-Output (Format-Heading -Text 'Downloaded' -Prefix '###')
    Write-Output ''
    # The directory goes on its own line rather than into a column: the caller needs the path
    # exactly, and Format-Table2 truncates any column that outgrows the frame.
    Write-Output ('Saved to ' + $dir)
    Write-Output ''
    Write-Output (Format-Table2 -Columns @('File', 'Size') -Rows $rows)
}

# --- output ------------------------------------------------------------------------------
# One label/value line: bulleted in markdown, column-aligned in text.
function Format-Field {
    param([string] $Label, [string] $Value)

    if ($script:Render -eq 'markdown') { return ('- **' + $Label + ':** ' + $Value) }
    return ($Label + ':' + (' ' * [Math]::Max(1, 11 - $Label.Length)) + $Value)
}

# Nothing is clickable in a terminal, so markdown syntax there is pure noise -- and a long URL is
# one unbreakable word that forces the frame open. Keep the link label; when the label IS the URL
# the capture returns it unchanged, so bare links survive.
function Convert-MarkdownToPlain {
    param([string] $Text)

    $t = $Text -replace '\[([^\]]*)\]\(([^)]*)\)', '$1'
    $t = $t -replace '\*\*([^*]+)\*\*', '$1'
    $t = $t -replace '`([^`]+)`', '$1'

    # Ticket bodies carry their own '## Heading' lines. In markdown mode the surrounding blockquote
    # contains them; here the hashes are just litter.
    $t = $t -replace '(?m)^\s{0,3}#{1,6}\s+', ''

    return $t
}

function Format-Container {
    param([string] $Text, [string] $Title = '')

    if ([string]::IsNullOrWhiteSpace($Text)) { $Text = '(none)' }
    if ($script:Render -eq 'markdown') { return (Format-Blockquote -Text $Text) }
    return (Format-TextBox -Text (Convert-MarkdownToPlain -Text $Text) -Title $Title)
}

function Write-Issue {
    param([hashtable] $Creds, $Issue, [string] $HeadingPrefix = '##', [switch] $SkipHeading)

    $f  = $Issue.fields
    $rf = $Issue.renderedFields
    $base = $Creds['jira_url'] + '/browse/'

    Write-Output ''
    # In deep mode the caller has already written a "Child: KEY - summary" heading, so printing
    # another one here would duplicate it immediately underneath.
    if (-not $SkipHeading) {
        Write-Output (Format-Heading -Text ($Issue.key + ' - ' + $f.summary) -Prefix $HeadingPrefix)
        Write-Output ''
    }

    $priority = 'None'
    if ($null -ne $f.priority) { $priority = $f.priority.name }

    Write-Output (Format-Field 'Link' ($base + $Issue.key))
    Write-Output (Format-Field 'Type' ($f.issuetype.name + '   Status: ' + $f.status.name + '   Priority: ' + $priority))
    Write-Output (Format-Field 'Assignee' ((Get-Name $f.assignee) + '   Reporter: ' + (Get-Name $f.reporter)))
    if ($null -ne $f.parent) {
        Write-Output (Format-Field 'Parent' ($f.parent.key + ' - ' + $f.parent.fields.summary))
    }
    Write-Output (Format-Field 'Created' ($f.created + '   Updated: ' + $f.updated))

    # --- description ---
    Write-Output ''
    Write-Output (Format-Heading -Text 'Description' -Prefix ($HeadingPrefix + '#'))
    Write-Output ''
    Write-Output (Format-Container -Text (Get-BodyText -Rendered $rf.description -Raw $f.description))

    # --- comments ---
    Write-Output ''
    $comments = @()
    if ($null -ne $f.comment -and $null -ne $f.comment.comments) { $comments = @($f.comment.comments) }
    Write-Output (Format-Heading -Text ('Comments (' + $comments.Count + ')') -Prefix ($HeadingPrefix + '#'))

    if ($comments.Count -eq 0) {
        Write-Output ''
        Write-Output '(none)'
    } else {
        $renderedComments = @()
        if ($null -ne $rf.comment -and $null -ne $rf.comment.comments) { $renderedComments = @($rf.comment.comments) }

        for ($i = 0; $i -lt $comments.Count; $i++) {
            $c = $comments[$i]
            $renderedBody = $null
            if ($i -lt $renderedComments.Count) { $renderedBody = $renderedComments[$i].body }

            $body = Get-BodyText -Rendered $renderedBody -Raw $c.body

            Write-Output ''
            if ($script:Render -eq 'markdown') {
                Write-Output ('**' + (Get-Name $c.author) + '** - ' + $c.created)
                Write-Output ''
                Write-Output (Format-Blockquote -Text $body)
            } else {
                # The author sits in the frame's title bar. That is what makes a long thread
                # scannable -- the boundary between two comments is visible at a glance.
                Write-Output (Format-Container -Text $body -Title ((Get-Name $c.author) + '  ' + $c.created))
            }
        }
    }

    # --- worklogs: Tempo first, because Jira carries neither the person nor the description, and
    # caps the worklogs it embeds in an issue at 20 without saying so. ---
    Write-Output ''

    $tempoLogs = $null
    $tempoError = ''
    try {
        $tempoLogs = Get-TempoWorklogs -Creds $Creds -IssueId $Issue.id
    } catch {
        $tempoError = Get-ApiErrorText -ErrorRecord $_ -Setting 'tempo_auth'
    }

    if ($null -ne $tempoLogs) {
        Write-Output (Format-Heading -Text ('Worklogs (' + $tempoLogs.Count + ')') -Prefix ($HeadingPrefix + '#'))

        if ($tempoLogs.Count -eq 0) {
            Write-Output ''
            Write-Output '(none)'
        } else {
            $names = Resolve-UserNames -Creds $Creds -AccountIds @($tempoLogs | ForEach-Object { $_.author.accountId })

            $totalSeconds = 0
            foreach ($w in $tempoLogs) { $totalSeconds += [int]$w.timeSpentSeconds }

            Write-Output ''
            if ($script:Full) {
                $rows = @()
                foreach ($w in ($tempoLogs | Sort-Object startDate, startTime)) {
                    $who = $w.author.accountId
                    if ($names.ContainsKey($who)) { $who = $names[$who] }
                    $what = ('' + $w.description) -replace '\r?\n', ' '
                    $rows += , @($who, $w.startDate, (Format-Duration -Seconds ([int]$w.timeSpentSeconds)), $what)
                }
                Write-Output (Format-Table2 -Columns @('Author', 'Date', 'Time', 'Description') -Rows $rows -WrapColumn 3)
            } else {
                # Who spent the time, and over what span. Individual entries are available with
                # -Full; per person is what a reader almost always actually wants.
                $rows = @()
                $byAuthor = $tempoLogs | Group-Object { $_.author.accountId } | Sort-Object {
                    -1 * (($_.Group | Measure-Object timeSpentSeconds -Sum).Sum)
                }
                foreach ($g in $byAuthor) {
                    $who = $g.Name
                    if ($names.ContainsKey($who)) { $who = $names[$who] }
                    $sum = ($g.Group | Measure-Object timeSpentSeconds -Sum).Sum
                    $rows += , @($who, ('' + $g.Count), (Format-Duration -Seconds ([int]$sum)))
                }
                Write-Output (Format-Table2 -Columns @('Author', 'Entries', 'Time') -Rows $rows)

                $dates = @($tempoLogs | ForEach-Object { $_.startDate } | Sort-Object)
                Write-Output ''
                Write-Output ($dates[0] + ' to ' + $dates[-1] + '. Pass --full for every entry with its description.')
            }

            Write-Output ''
            Write-Output ('Total logged: ' + (Format-Duration -Seconds $totalSeconds))
        }
    } else {
        $worklogs = @()
        if ($null -ne $f.worklog -and $null -ne $f.worklog.worklogs) { $worklogs = @($f.worklog.worklogs) }
        Write-Output (Format-Heading -Text ('Worklogs (' + $worklogs.Count + ')') -Prefix ($HeadingPrefix + '#'))

        if ($worklogs.Count -eq 0) {
            Write-Output ''
            Write-Output '(none)'
        } else {
            $rows = @()
            $totalSeconds = 0
            foreach ($w in $worklogs) {
                $totalSeconds += [int]$w.timeSpentSeconds
                $rows += , @(('' + $w.started), ('' + $w.timeSpent))
            }
            Write-Output ''
            Write-Output (Format-Table2 -Columns @('Date', 'Time') -Rows $rows)
            Write-Output ''
            Write-Output ('Total logged: ' + (Format-Duration -Seconds $totalSeconds))
        }

        $why = 'Tempo is not configured'
        if ($tempoError -ne '') { $why = 'Tempo could not be reached (' + $tempoError + ')' }
        Write-Output ''
        Write-Output ($why + ', so these came from Jira, which carries neither the person who logged' +
                      ' the time nor their description, and embeds at most 20 worklogs per issue --' +
                      ' the total above may be short.')
    }

    # --- attachments ---
    Write-Output ''
    $attachments = @()
    if ($null -ne $f.attachment) { $attachments = @($f.attachment) }
    Write-Output (Format-Heading -Text ('Attachments (' + $attachments.Count + ')') -Prefix ($HeadingPrefix + '#'))

    if ($attachments.Count -eq 0) {
        Write-Output ''
        Write-Output '(none)'
    } else {
        Write-Output ''
        if ($script:Render -eq 'markdown') {
            $rows = @()
            foreach ($a in $attachments) {
                $rows += , @(('' + $a.filename), (Get-Name $a.author), ('' + $a.created), (Format-Size -Bytes ([long]$a.size)), ('' + $a.content))
            }
            Write-Output (Format-Table2 -Columns @('File', 'Author', 'Created', 'Size', 'URL') -Rows $rows)
        } else {
            # The content URL is long and not clickable as plain text, so it only earns its width
            # in markdown mode.
            $rows = @()
            foreach ($a in $attachments) {
                $rows += , @(('' + $a.filename), (Get-Name $a.author), (('' + $a.created) -replace 'T.*$', ''), (Format-Size -Bytes ([long]$a.size)))
            }
            Write-Output (Format-Table2 -Columns @('File', 'Author', 'Created', 'Size') -Rows $rows -WrapColumn 0)
        }
    }

    if ($script:Download) { Save-Attachments -Creds $Creds -Key ('' + $Issue.key) -Attachments $attachments }
}

# Prints only, and deliberately returns nothing. Assigning the result of a function that uses
# Write-Output captures the output into the variable instead of printing it, which silently
# swallowed this entire table once. Callers read the child list from the response object instead.
function Write-ChildTable {
    param([hashtable] $Creds, $Children, [string] $HeadingPrefix = '##')

    $issues = Get-ChildIssues -Children $Children
    $base = $Creds['jira_url'] + '/browse/'

    Write-Output ''
    if ($issues.Count -eq 0) {
        Write-Output (Format-Heading -Text 'Child Tickets' -Prefix ($HeadingPrefix + '#'))
        Write-Output ''
        Write-Output '(none)'
        return
    }

    Write-Output (Format-Heading -Text ('Child Tickets (' + $issues.Count + ')') -Prefix ($HeadingPrefix + '#'))

    # A finished epic can carry fifty children that all say "Closed", which is a lot of output
    # saying very little. Unless -Full is asked for, count them by status and list only the ones
    # still live -- the rows someone would actually act on.
    $settled = @('closed', 'deployed', 'done', 'resolved', 'cancelled', 'canceled')
    $live = @($issues | Where-Object { $settled -notcontains ('' + $_.fields.status.name).ToLower() })

    $rows = $issues
    if (-not $script:Full) { $rows = $live }

    if (-not $script:Full) {
        $counts = $issues | Group-Object { $_.fields.status.name } | Sort-Object Count -Descending
        Write-Output ''
        Write-Output ('By status: ' + (($counts | ForEach-Object { $_.Name + ' ' + $_.Count }) -join '  |  '))
    }

    if ($rows.Count -gt 0) {
        $table = @()
        foreach ($c in $rows) {
            $key = $c.key
            if ($script:Render -eq 'markdown') { $key = '[' + $c.key + '](' + $base + $c.key + ')' }
            $table += , @($key, $c.fields.issuetype.name, $c.fields.status.name, (Get-Name $c.fields.assignee), ('' + $c.fields.summary))
        }
        Write-Output ''
        Write-Output (Format-Table2 -Columns @('Key', 'Type', 'Status', 'Assignee', 'Summary') -Rows $table -WrapColumn 4)
    }

    if (-not $script:Full) {
        Write-Output ''
        if ($live.Count -eq 0) {
            Write-Output 'All children are in a settled state. Pass --full to list them.'
        } else {
            Write-Output ('Showing the ' + $live.Count + ' still open. Pass --full for all ' + $issues.Count + '.')
        }
    }

    if ($null -ne $Children.isLast -and -not $Children.isLast) {
        Write-Output ''
        Write-Output 'More than 100 children exist; only the first 100 are listed.'
    }
}


# --- main --------------------------------------------------------------------------------
$creds = Get-JiraCredentials

# Accept comma- or space-separated keys, and tolerate lowercase.
$expanded = @()
foreach ($k in $Keys) {
    foreach ($piece in ($k -split '[,\s]+')) {
        if (-not [string]::IsNullOrWhiteSpace($piece)) { $expanded += $piece.Trim().ToUpper() }
    }
}
$expanded = @($expanded | Select-Object -Unique)

# Named $emit, not $render: PowerShell variables are case-insensitive, so $render would
# clobber the $Render parameter and trip its ValidateSet.
# -OutFile was a declared parameter that nothing ever read, so the documented "write to a file
# instead of stdout" behaviour silently did nothing. Collect the run, then write it once.
$emit = {
foreach ($key in $expanded) {
    try {
        $issue = Get-Issue -Creds $creds -Key $key
    } catch {
        Write-Output ''
        Write-Output ('## ' + $key)
        Write-Output ''
        Write-Output ('_Could not fetch: ' + (Get-ApiErrorText -ErrorRecord $_ -Setting 'jira_api_token') + '_')
        continue
    }

    Write-Issue -Creds $creds -Issue $issue -HeadingPrefix '##'

    $children = $null
    try {
        $children = Get-Children -Creds $creds -Key $key
    } catch {
        Write-Output ''
        Write-Output ('_Could not fetch children: ' + $_.Exception.Message + '_')
    }

    $childIssues = @()
    if ($null -ne $children) {
        Write-ChildTable -Creds $creds -Children $children -HeadingPrefix '##'
        $childIssues = Get-ChildIssues -Children $children
    }

    # Deep expands one level only. Grandchildren still appear in each child's own table, so the
    # shape of the tree stays visible without the output growing without bound.
    if ($Deep -and $childIssues.Count -gt 0) {
        foreach ($child in $childIssues) {
            Write-Output ''
            Write-Output '---'
            try {
                $childFull = Get-Issue -Creds $creds -Key $child.key
                Write-Output ''
                Write-Output ('#### Child: ' + $child.key + ' - ' +$child.fields.summary)
                Write-Issue -Creds $creds -Issue $childFull -HeadingPrefix '####' -SkipHeading

                $grand = Get-Children -Creds $creds -Key $child.key
                Write-ChildTable -Creds $creds -Children $grand -HeadingPrefix '####'
            } catch {
                Write-Output ('_Could not expand ' + $child.key + ': ' + $_.Exception.Message + '_')
            }
        }
    }

    Write-Output ''
    Write-Output '---'
}
}

if ([string]::IsNullOrWhiteSpace($OutFile)) {
    & $emit
} else {
    $target = $OutFile
    if (-not [System.IO.Path]::IsPathRooted($target)) { $target = Join-Path (Get-Location).Path $target }

    $parent = Split-Path -Parent $target
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    # UTF-8 without a BOM: box-drawing characters need UTF-8, and a BOM is just noise to whatever
    # reads the file back.
    $lines = @(& $emit)
    [System.IO.File]::WriteAllLines($target, $lines, (New-Object System.Text.UTF8Encoding($false)))

    Write-Output ('Written to ' + $target + ' (' + $lines.Count + ' lines)')
}
