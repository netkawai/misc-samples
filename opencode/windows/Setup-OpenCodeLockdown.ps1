<#
.SYNOPSIS
    Installs the OpenCode model lockdown (deepinfra only, two models) for the current Windows user.

.DESCRIPTION
    Windows has no dependable symlinks for this setup: real symlinks need Developer Mode or
    elevation, and a junction only works for folders. This script therefore installs the lockdown
    as ordinary files in the per-user OpenCode config folder:

        %APPDATA%\opencode\                       (= C:\Users\<you>\AppData\Roaming\opencode)
        |- opencode.jsonc           server config: model, policies, agents, permissions
        |- AGENTS.md                global instructions, no symlink needed
        |- cli.json                 TUI settings (terminal copy on select for PowerShell)
        |- plugins\
        |  \- lock-default-model\   plugin directory, referenced from opencode.jsonc by path
        |     \- index.ts
        |- lockdown-manifest.json   SHA-256 of every file written here (used by Test-OpenCodePolicy)
        \- config\                  @sst/opencode provider settings + lock-default-model.ts (legacy CLI)

    The PowerShell script is the single source of truth. Every folder is put in "junctions"
    mode first (C:\Users\..., C:\ProgramData\..., see Move-JunctionIfNeeded), so the real setup is
    a classic junction from the config folder into this repository and Windows Explorer,
    editors, and future runs all follow the same files. That is what keeps the desktop app and
    the CLI in sync: both read %APPDATA%\opencode (see README.md).

.PARAMETER Source
    Repository folder that holds this script and the files to install. Defaults to this script's
    folder (opencode\windows).

.PARAMETER Target
    OpenCode config folder. Defaults to $env:APPDATA\opencode.

.PARAMETER MachineWide
    Also write managed config that outranks the user config and needs admin rights:
      - C:\ProgramData\opencode\opencode.jsonc   (system config; policies from here win)
      - HKLM\SOFTWARE\Policies\opencode\Config   (Group Policy / Intune config)
    Implemented in phase 2, see README.md.

.PARAMETER Force
    Overwrite files that this script did not write (shown in the manifest). Without it, foreign
    edits are kept and reported so you can diff them.

.PARAMETER WhatIf
    Show what would change without writing anything.

.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\Setup-OpenCodeLockdown.ps1

.EXAMPLE
    .\Setup-OpenCodeLockdown.ps1 -WhatIf

.NOTES
    Windows PowerShell 5.1 and PowerShell 7 both work. No admin rights needed for the default mode.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string] $Source = $PSScriptRoot,
    [string] $Target = (Join-Path $env:APPDATA 'opencode'),
    [switch] $MachineWide,
    [switch] $Force
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$AllowedProvider = 'deepinfra'
$DefaultModel = 'deepseek-ai/DeepSeek-V4.1-Flash-1214'
$FallbackModel = 'Qwen/Qwen3.5-397B-A17B'

# ---------------------------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------------------------

function Get-FileHashString {
    param([Parameter(Mandatory)][string] $Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToUpperInvariant()
}


function Test-IsReparsePoint {
    # Missing paths are not reparse points; callers check existence first.
    param([string] $Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force
    return [bool] ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

function Get-JunctionTarget {
    param([Parameter(Mandatory)][string] $Path)
    $value = (Get-Item -LiteralPath $Path -Force).Target
    if ($value -is [System.Array]) { return [string] $value[0] } # PowerShell 7 returns a list
    return [string] $value
}

<#
    Windows has no symlink for ordinary users (it needs SeCreateSymbolicLinkPrivilege, i.e.
    Developer Mode or elevation) and a directory junction cannot point at a *file*. Instead of
    copying files around, keep one real folder per directory:

      C:\Users\...\AppData\Roaming\opencode            -> junction -> <repo>\opencode\windows
      C:\Users\...\AppData\Roaming\opencode\plugins\... -> junction -> <repo>\opencode\windows\plugins\...

    A junction is created by every process without privileges (-ItemType Junction) and is
    resolved by OpenCode, Windows Explorer, and editors like a normal directory. If the folder
    already exists with real content (an earlier copy-mode install), it is left alone and
    reported.
#>
function Move-JunctionIfNeeded {
    param(
        [Parameter(Mandatory)][string] $Link,
        [Parameter(Mandatory)][string] $Real
    )

    if (Test-Path -LiteralPath $Link -PathType Leaf) {
        Write-Warning "Not linking $Link because a file already exists there. Delete it and re-run if it should be a junction."
        return
    }

    if (Test-Path -LiteralPath $Link -PathType Container) {
        if (Test-IsReparsePoint $Link) {
            $current = Get-JunctionTarget $Link
            if ($current -eq $Real) {
                Write-Verbose "Junction already correct: $Link -> $Real"
                return
            }
            Write-Host "Repointing junction $Link -> $Real (was $current)"
            if ($PSCmdlet.ShouldProcess($Link, 'Remove old junction')) { Remove-Item -LiteralPath $Link -Force }
        }
        else {
            $children = @(Get-ChildItem -LiteralPath $Link -Force)
            if ($children.Count -gt 0) {
                Write-Warning "Leaving the real folder $Link alone (it has $($children.Count) entries). Copy mode keeps working; move it to $Real and re-run to get junctions."
                return
            }
            if ($PSCmdlet.ShouldProcess($Link, 'Remove empty folder')) { Remove-Item -LiteralPath $Link -Force }
        }
    }

    if (-not (Test-Path -LiteralPath $Real -PathType Container)) {
        return # Real folder missing, nothing to link to (done by the copy pass instead).
    }

    if ($PSCmdlet.ShouldProcess($Link, "Create junction -> $Real")) {
        New-Item -ItemType Junction -Path $Link -Target $Real | Out-Null
        Write-Host "Linked $Link -> $Real"
    }
}

function Copy-LockdownFile {
    param(
        [Parameter(Mandatory)][string] $RelativePath,
        [Parameter(Mandatory)][string] $From,
        [Parameter(Mandatory)][string] $To
    )

    if (-not (Test-Path -LiteralPath $From -PathType Leaf)) {
        Write-Warning "Source file missing: $From (skipping $RelativePath)"
        return $false
    }

    $exists = Test-Path -LiteralPath $To -PathType Leaf
    if ($exists -and -not $Force) {
        # Keep hand edits made directly in the installed copy; make them visible instead.
        $same = (Get-FileHashString $From) -eq (Get-FileHashString $To)
        if (-not $same) {
            Write-Warning "$To differs from $From. Re-run with -Force to overwrite with the repository version."
        }
    }

    if ($exists -and -not $Force -and (Get-FileHashString $From) -eq (Get-FileHashString $To)) {
        Write-Verbose "Up to date: $To"
        return $true
    }

    if ($PSCmdlet.ShouldProcess($To, "Copy $RelativePath")) {
        $parent = Split-Path -Parent $To
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        Copy-Item -LiteralPath $From -Destination $To -Force
    }
    return $true
}


# ---------------------------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------------------------

$Source = (Resolve-Path -LiteralPath $Source).Path
$TargetFull = [System.IO.Path]::GetFullPath($Target)

Write-Host "OpenCode lockdown for Windows"
Write-Host "  Source: $Source"
Write-Host "  Target: $TargetFull"
Write-Host ''

if (-not (Get-Command opencode -ErrorAction SilentlyContinue)) {
    Write-Warning 'The opencode executable is not on PATH. Files will still be installed; install OpenCode, open a new terminal, then run Test-OpenCodePolicy.ps1.'
}

if ($MachineWide) {
    $admin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { throw '-MachineWide needs an elevated PowerShell (Run as Administrator).' }
    # Not implemented yet: see README.md ("Optional: machine-wide" section) for the artifacts.
    throw '-MachineWide is documented but not implemented in this script yet.'
}

# ---------------------------------------------------------------------------------------------
# Phase 1: junctions, so the config folder can be the repository folder itself
# ---------------------------------------------------------------------------------------------

Move-JunctionIfNeeded -Link $TargetFull -Real $Source
Move-JunctionIfNeeded -Link (Join-Path $TargetFull 'plugins') -Real (Join-Path $Source 'plugins')
Move-JunctionIfNeeded -Link (Join-Path $TargetFull 'plugins\lock-default-model') -Real (Join-Path $Source 'plugins\lock-default-model')

# ---------------------------------------------------------------------------------------------
# Phase 2: copy files (no-op when a junction already makes them reachable)
# ---------------------------------------------------------------------------------------------

$installed = @()
$files = @(
    @{ Relative = 'opencode.jsonc'; From = 'opencode.jsonc'; To = 'opencode.jsonc' },
    @{ Relative = 'AGENTS.md';      From = 'AGENTS.md';      To = 'AGENTS.md' },
    @{ Relative = 'cli.json';       From = 'cli.json';       To = 'cli.json' },
    @{ Relative = 'plugins\lock-default-model\index.ts'; From = 'plugins\lock-default-model\index.ts'; To = 'plugins\lock-default-model\index.ts' }
)

if ((Test-Path -LiteralPath $TargetFull -PathType Container) -and -not (Test-IsReparsePoint $TargetFull)) {
    foreach ($file in $files) {
        $from = Join-Path $Source $file.From
        $to = Join-Path $TargetFull $file.To
        if (Copy-LockdownFile -RelativePath $file.Relative -From $from -To $to) {
            $installed += [pscustomobject]@{
                path   = $file.Relative.Replace('\', '/')
                sha256 = (Get-FileHashString (Join-Path $Source $file.From))
            }
        }
    }

    # Legacy per-project provider settings (read by the @sst/opencode core under opencode\config).
    if (Test-Path -LiteralPath (Join-Path $Source 'config\lock-default-model.ts') -PathType Leaf) {
        foreach ($legacy in @(
            @{ From = 'config\opencode.json';      To = 'config\opencode.json' },
            @{ From = 'config\lock-default-model.ts'; To = 'config\lock-default-model.ts' })) {
            if (Test-Path -LiteralPath (Join-Path $Source $legacy.From) -PathType Leaf) {
                if (Copy-LockdownFile -RelativePath $legacy.To -From (Join-Path $Source $legacy.From) -To (Join-Path $TargetFull $legacy.To)) {
                    $installed += [pscustomobject]@{
                        path   = $legacy.To.Replace('\', '/')
                        sha256 = (Get-FileHashString (Join-Path $Source $legacy.From))
                    }
                }
            }
        }
    }

    $manifest = [pscustomobject]@{
        schema     = 1
        installed  = (Get-Date).ToString('o')
        source     = $Source
        target     = $TargetFull
        mode       = 'copy'
        provider   = $AllowedProvider
        models     = @("$AllowedProvider/$DefaultModel", "$AllowedProvider/$FallbackModel")
        files      = @($installed)
    }
    $manifestPath = Join-Path $TargetFull 'lockdown-manifest.json'
    if ($PSCmdlet.ShouldProcess($manifestPath, 'Write manifest')) {
        # The manifest has no // comments, so Windows PowerShell 5.1's ConvertFrom-Json reads it as-is.
        $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifestPath -Encoding UTF8
    }
}

# ---------------------------------------------------------------------------------------------
# Phase 3: API key + next steps
# ---------------------------------------------------------------------------------------------

<#
    Remember the key for the current user so both the CLI and a GUI-launched Desktop app see it.
    Never echo it, never write it to disk.
#>
Write-Host ''
Write-Host 'DEEPINFRA_API_KEY setup (optional, stored in the user environment)...'
$existingKey = [Environment]::GetEnvironmentVariable('DEEPINFRA_API_KEY', 'User')
if (-not $existingKey) { $existingKey = $env:DEEPINFRA_API_KEY }
if ($existingKey) {
    Write-Host 'DEEPINFRA_API_KEY is already set.'
}
elseif ($PSCmdlet.ShouldProcess('User environment', 'Set DEEPINFRA_API_KEY')) {
    $secure = Read-Host -AsSecureString 'DeepInfra API key (leave empty to skip)'
    if ($secure.Length -gt 0) {
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        try {
            $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
            [Environment]::SetEnvironmentVariable('DEEPINFRA_API_KEY', $plain, 'User')
            [Environment]::SetEnvironmentVariable('DEEPINFRA_API_KEY', $plain, 'Process')
        }
        finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
            $plain = $null
        }
        Write-Host 'Saved. New terminals and the next OpenCode start pick it up.'
    }
    else {
        Write-Host 'Skipped. Set it later with: [Environment]::SetEnvironmentVariable(''DEEPINFRA_API_KEY'', ''sk-di-...'', ''User'')'
    }
}

Write-Host ''
Write-Host 'Done. In a project directory run: opencode'
Write-Host 'The Windows TUI needs a real terminal: Windows Terminal (wt.exe), not the legacy console host.'
Write-Host 'OpenCode Desktop and the CLI share this config because both read %APPDATA%\opencode.'
