<#
.SYNOPSIS
    Install (or update) the claude-jira skills into Claude Code.

.DESCRIPTION
    Copies every folder under .\skills into your Claude skills folder (default
    %USERPROFILE%\.claude\skills), filling in the scripts' location in each SKILL.md. Safe to
    re-run after a `git pull`: it updates the skills and never touches your credentials.psd1.

    Also adds two "deny" rules to %USERPROFILE%\.claude\settings.json so Claude's file tools
    refuse to open or edit credentials.psd1 -- a backstop behind the skills' own instructions.
    A backup of settings.json is written first. Skip with -NoPermissionRule.

.PARAMETER SkillsDir
    Where Claude Code looks for personal skills. Leave the default unless you know otherwise.

.PARAMETER CredentialsFrom
    Use a credentials.psd1 that already exists somewhere else instead of creating a new one: the
    installer writes a one-line credentials.path file naming it, so there is still only one copy
    of the tokens. For a machine where another tool already keeps them.

.PARAMETER NoPermissionRule
    Don't touch settings.json.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
#>
[CmdletBinding()]
param(
    [string] $SkillsDir = (Join-Path $env:USERPROFILE '.claude\skills'),
    [string] $CredentialsFrom,
    [switch] $NoPermissionRule
)

$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot 'skills'
if (-not (Test-Path $source)) { throw "Can't find the skills folder next to install.ps1 ($source)." }

$SkillsDir = [IO.Path]::GetFullPath($SkillsDir)
$scriptsDir = Join-Path $SkillsDir 'jira-details\scripts'
$utf8NoBom = New-Object Text.UTF8Encoding($false)

Write-Host ''
Write-Host "Installing claude-jira skills into $SkillsDir" -ForegroundColor Cyan

$installed = @()
foreach ($skill in Get-ChildItem -Path $source -Directory) {
    $dest = Join-Path $SkillsDir $skill.Name
    New-Item -ItemType Directory -Force -Path $dest | Out-Null

    foreach ($file in Get-ChildItem -Path $skill.FullName -Recurse -File) {
        $rel = $file.FullName.Substring($skill.FullName.Length).TrimStart('\')
        if ($file.Name -eq 'credentials.psd1') { continue }   # never ship or overwrite tokens
        $target = Join-Path $dest $rel
        New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null

        if ($file.Name -eq 'SKILL.md') {
            $text = [IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8)
            $text = $text.Replace('{{SCRIPTS}}', $scriptsDir)
            [IO.File]::WriteAllText($target, $text, $utf8NoBom)
        } else {
            Copy-Item -LiteralPath $file.FullName -Destination $target -Force
        }
        # A repo downloaded as a ZIP marks every file as "from the internet"; PowerShell then
        # refuses to run the scripts. Clearing the mark is what "Unblock" in file Properties does.
        try { Unblock-File -LiteralPath $target } catch { }
    }
    $installed += $skill.Name
}
Write-Host ("  installed: " + ($installed -join ', ')) -ForegroundColor Green

# --- credentials location ------------------------------------------------------------------------
$localCreds = Join-Path $scriptsDir 'credentials.psd1'
$pointer = Join-Path $scriptsDir 'credentials.path'
if ($CredentialsFrom) {
    $CredentialsFrom = [IO.Path]::GetFullPath($CredentialsFrom)
    if (-not (Test-Path -LiteralPath $CredentialsFrom)) { throw "-CredentialsFrom: no file at $CredentialsFrom" }
    if (Test-Path -LiteralPath $localCreds) {
        Write-Host "  $localCreds already exists, so -CredentialsFrom was ignored (that file wins)." -ForegroundColor Yellow
    } else {
        [IO.File]::WriteAllText($pointer, $CredentialsFrom, $utf8NoBom)
        Write-Host "  credentials: using $CredentialsFrom (via credentials.path)" -ForegroundColor Green
    }
}
$credPaths = @($localCreds)
if (-not (Test-Path -LiteralPath $localCreds) -and (Test-Path -LiteralPath $pointer)) {
    $credPaths = @(([IO.File]::ReadAllText($pointer)).Trim())
}

# --- permission backstop -------------------------------------------------------------------------
if (-not $NoPermissionRule) {
    $settingsPath = Join-Path $env:USERPROFILE '.claude\settings.json'
    $home2 = $env:USERPROFILE.TrimEnd('\')
    $rules = @()
    foreach ($credPath in $credPaths) {
        if ($credPath.StartsWith($home2, [StringComparison]::OrdinalIgnoreCase)) {
            $rulePath = '~' + $credPath.Substring($home2.Length).Replace('\', '/')
        } else {
            $rulePath = '/' + $credPath.Replace('\', '/')
        }
        $rules += "Read($rulePath)"
        $rules += "Edit($rulePath)"
    }

    $settings = $null
    if (Test-Path $settingsPath) {
        $raw = [IO.File]::ReadAllText($settingsPath, [Text.Encoding]::UTF8)
        if ($raw.Trim()) {
            try { $settings = $raw | ConvertFrom-Json } catch {
                Write-Host "  settings.json isn't valid JSON, so the deny rules were NOT added. Add these by hand under permissions.deny: $($rules -join ', ')" -ForegroundColor Yellow
                $settings = 'skip'
            }
        }
    }
    if ($settings -ne 'skip') {
        if ($null -eq $settings) { $settings = New-Object PSObject }
        if (-not $settings.PSObject.Properties['permissions']) {
            $settings | Add-Member -NotePropertyName permissions -NotePropertyValue (New-Object PSObject)
        }
        $perm = $settings.permissions
        $deny = @()
        if ($perm.PSObject.Properties['deny']) { $deny = @($perm.deny) }
        $missing = @($rules | Where-Object { $deny -notcontains $_ })
        if ($missing.Count -gt 0) {
            if (Test-Path $settingsPath) {
                $backup = $settingsPath + '.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
                Copy-Item $settingsPath $backup
                Write-Host "  backed up settings.json to $backup" -ForegroundColor DarkGray
            } else {
                New-Item -ItemType Directory -Force -Path (Split-Path $settingsPath) | Out-Null
            }
            $newDeny = @($deny) + $missing
            if ($perm.PSObject.Properties['deny']) { $perm.deny = $newDeny }
            else { $perm | Add-Member -NotePropertyName deny -NotePropertyValue $newDeny }
            $json = $settings | ConvertTo-Json -Depth 64
            [IO.File]::WriteAllText($settingsPath, $json, $utf8NoBom)
            Write-Host "  settings.json: Claude's file tools may not open or edit credentials.psd1" -ForegroundColor Green
        } else {
            Write-Host "  settings.json already protects credentials.psd1" -ForegroundColor DarkGray
        }
    }
}

# --- next step ------------------------------------------------------------------------------------
Write-Host ''
if (Test-Path -LiteralPath $credPaths[0]) {
    Write-Host 'Credentials are already set up. Checking the connection...' -ForegroundColor Cyan
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scriptsDir 'jira-check.ps1')
    Write-Host ''
    Write-Host 'Done. Restart Claude (or start a new session) to pick up the skills.' -ForegroundColor Green
} else {
    Write-Host 'Next: save your Jira and Tempo tokens (see the README for how to get them):' -ForegroundColor Cyan
    Write-Host ''
    Write-Host ("    powershell -NoProfile -ExecutionPolicy Bypass -File `"" + (Join-Path $scriptsDir 'setup-credentials.ps1') + "`"")
    Write-Host ''
    Write-Host 'Then restart Claude (or start a new session) to pick up the skills.'
}
