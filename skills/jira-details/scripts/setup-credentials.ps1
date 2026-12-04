<#
.SYNOPSIS
    Save your Jira and Tempo API tokens for the claude-jira skills.

.DESCRIPTION
    Run this YOURSELF in a PowerShell window -- not through Claude. It asks for your tokens with
    hidden input and writes them to credentials.psd1 beside this script, where the skill scripts
    read them. Claude never sees the tokens: it runs the scripts, and the scripts load the file.

    Run it again any time a token expires; it replaces the old values.
#>
[CmdletBinding()]
param(
    # Your Jira Cloud address, e.g. https://yourcompany.atlassian.net. Asked for when not given.
    [string] $JiraUrl
)

$ErrorActionPreference = 'Stop'
$target = Join-Path $PSScriptRoot 'credentials.psd1'
# If install.ps1 -CredentialsFrom pointed this folder at a credentials file elsewhere, update that one.
$pointer = Join-Path $PSScriptRoot 'credentials.path'
if (-not (Test-Path -LiteralPath $target) -and (Test-Path -LiteralPath $pointer)) { $target = ([IO.File]::ReadAllText($pointer)).Trim() }

function Read-Secret([string] $Prompt) {
    $s = Read-Host -Prompt $Prompt -AsSecureString
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b).Trim() }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

function Quote([string] $v) { return "'" + $v.Replace("'", "''") + "'" }

Write-Host ''
Write-Host 'claude-jira credential setup' -ForegroundColor Cyan
Write-Host 'Tokens are typed (or pasted) with hidden input. Right-click pastes in most consoles.'
Write-Host ''

if (-not $JiraUrl) {
    $JiraUrl = (Read-Host -Prompt 'Your Jira address (e.g. https://yourcompany.atlassian.net)').Trim()
}
if (-not $JiraUrl) { throw 'The Jira address is required.' }
if ($JiraUrl -notmatch '^https?://') { $JiraUrl = 'https://' + $JiraUrl }
$JiraUrl = ([uri]$JiraUrl).GetLeftPart([UriPartial]::Authority)   # drop any /browse/... path

$email = (Read-Host -Prompt 'Your Atlassian login email').Trim()
if (-not $email) { throw 'An email is required.' }

$jiraToken = Read-Secret 'Jira API token'
if (-not $jiraToken) { throw 'A Jira API token is required.' }

Write-Host 'Tempo token is optional: without it, worklogs show from Jira only and Log time will not work.'
$tempoToken = Read-Secret 'Tempo API token (Enter to skip)'

$lines = @(
    '# claude-jira credentials. Written by setup-credentials.ps1. Do not share, commit, or paste into chat.',
    '@{',
    ('    jira_url       = ' + (Quote $JiraUrl.TrimEnd('/'))),
    ('    jira_email     = ' + (Quote $email)),
    ('    jira_api_token = ' + (Quote $jiraToken)),
    ('    tempo_url      = ' + (Quote 'https://api.us.tempo.io/4/')),
    ('    tempo_auth     = ' + (Quote $tempoToken)),
    '}'
)
[IO.File]::WriteAllText($target, ($lines -join "`r`n") + "`r`n", (New-Object Text.UTF8Encoding($false)))

# Owner-only access: strip inherited permissions, grant the current user full control.
# icacls by SID rather than Set-Acl: Set-Acl resolves every account on the file and fails on a
# laptop that has lost contact with the domain.
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$null = & icacls $target /inheritance:r /grant:r "*${sid}:(F)" 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "(Could not restrict the file to your account; it is still in your private profile folder.)" -ForegroundColor Yellow
}

$jiraToken = $null; $tempoToken = $null
Write-Host ''
Write-Host "Saved to $target" -ForegroundColor Green
Write-Host 'Checking the connection...'
Write-Host ''
& (Join-Path $PSScriptRoot 'jira-check.ps1')
