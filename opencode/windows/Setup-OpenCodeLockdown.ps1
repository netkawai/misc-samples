<#
.SYNOPSIS
    Installs the OpenCode model lockdown (deepinfra only, two models) for the current Windows user.

.DESCRIPTION
    Installs the lockdown as ordinary files in the folder the installed OpenCode server actually
    reads, and detects that folder before writing anything.

    On OpenCode 2.6.4 for Windows the global config folder is:

        $XDG_CONFIG_HOME\opencode         if XDG_CONFIG_HOME is set
        %USERPROFILE%\.config\opencode    otherwise

    The server reports the folder it read from `opencode --standalone api get /api/config`
    (a source of type "document" for the main config file, else "directory"). %APPDATA%\opencode
    is ignored by 2.6.4 even though Windows sets APPDATA; the script refuses to install there.

    Layout written to the target folder:

        <target>\
        |- opencode.jsonc           server config: model, policies, agents, permissions, plugins
        |- AGENTS.md                global instructions
        |- cli.json                 TUI settings (terminal copy on select for PowerShell)
        |- plugins\
        |  \- lock-default-model\   plugin directory, referenced from opencode.jsonc by path
        |     \- index.ts
        \- lockdown-manifest.json   SHA-256 of every file written here (used by Test-OpenCodePolicy)

    The default mode is copy: every file is its own real file under the target folder. When the
    folder is missing or empty a directory junction to this repository is used instead (junctions
    need no elevation on Windows; file symlinks do).

.PARAMETER Source
    Repository folder that holds this script and the files to install. Defaults to this script's
    folder (opencode\windows).

.PARAMETER Target
    OpenCode config folder. Defaults to the folder detected from the installed server.

.PARAMETER OpenCodeExe
    opencode executable used to detect the config folder and validate the install. Defaults to
    `opencode` on PATH, else the desktop app's bundled opencode-cli.exe.

.PARAMETER NoValidate
    Skip the post-install validation.

.PARAMETER Force
    Overwrite files that this script did not write (shown in the manifest). Without it, foreign
    edits are kept and reported so you can diff them.

.PARAMETER MachineWide
    Also write managed config that outranks the user config and needs admin rights:
      - C:\ProgramData\opencode\opencode.jsonc   (system config; policies from here win)
      - HKLM\SOFTWARE\Policies\opencode\Config   (Group Policy / Intune config)
    Not implemented in this script yet; see README.md.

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
    [string] $Target,
    [string] $OpenCodeExe,
    [switch] $NoValidate,
    [switch] $MachineWide,
    [switch] $Force
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$AllowedProvider = 'deepinfra'
$DefaultModel = 'deepseek-ai/DeepSeek-V4.1-Flash-1214'
$FallbackModel = 'Qwen/Qwen3.5-397B-A17B'
$AllowedModels = @("$AllowedProvider/$DefaultModel", "$AllowedProvider/$FallbackModel")

# The desktop app ships its own CLI; it is the only copy on a machine with no `opencode` on PATH.
$DesktopCli = Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\opencode-cli.exe'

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

function Resolve-OpenCodeExe {
    # Prefer an explicit path, then PATH, then the desktop app's bundled CLI.
    param([string] $Explicit)
    if ($Explicit) {
        if (Test-Path -LiteralPath $Explicit -PathType Leaf) { return (Resolve-Path -LiteralPath $Explicit).Path }
        throw "OpenCodeExe not found: $Explicit"
    }
    $command = Get-Command opencode -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    if (Test-Path -LiteralPath $DesktopCli -PathType Leaf) { return $DesktopCli }
    return $null
}

function Invoke-OpenCode {
    # Runs the executable once and captures stdout/stderr through temporary files. A file redirect
    # keeps `models` and the other subcommands in non-interactive mode: with a pipe on stdout the
    # TUI can open and never exit. Returns exit code, stdout lines and stderr lines.
    param(
        [Parameter(Mandatory)][string] $Exe,
        [string] $ConfigHome,
        [string] $WorkingDirectory,
        [hashtable] $Environment,
        [Parameter(Mandatory)][string[]] $Arguments
    )
    $outFile = [System.IO.Path]::GetTempFileName()
    $errFile = [System.IO.Path]::GetTempFileName()
    $previous = @{}
    $keys = @('XDG_CONFIG_HOME', 'OPENCODE_DISABLE_FREE_MODELS')
    foreach ($key in $keys) { $previous[$key] = [Environment]::GetEnvironmentVariable($key, 'Process') }
    try {
        if ($ConfigHome) { $env:XDG_CONFIG_HOME = $ConfigHome }
        if ($Environment) { foreach ($key in $Environment.Keys) { [Environment]::SetEnvironmentVariable($key, [string]$Environment[$key], 'Process') } }
        $quoted = @($Arguments | ForEach-Object {
                if ($_ -match '\s') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
            })
        $params = @{
            FilePath               = $Exe
            ArgumentList           = ($quoted -join ' ')
            RedirectStandardOutput = $outFile
            RedirectStandardError  = $errFile
            NoNewWindow            = $true
            PassThru               = $true
            Wait                   = $true
        }
        if ($WorkingDirectory) { $params['WorkingDirectory'] = $WorkingDirectory }
        $process = Start-Process @params
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            Out      = @(Get-Content -LiteralPath $outFile -ErrorAction SilentlyContinue)
            Err      = @(Get-Content -LiteralPath $errFile -ErrorAction SilentlyContinue)
        }
    }
    finally {
        foreach ($key in $keys) { [Environment]::SetEnvironmentVariable($key, $previous[$key], 'Process') }
        Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    }
}

function ConvertFrom-JsonSafe {
    param([string] $Text)
    if (-not $Text) { return $null }
    $trimmed = $Text.Trim()
    if (-not $trimmed -or $trimmed -notmatch '^[\{\[]') { return $null }
    try { return (ConvertFrom-Json -InputObject $trimmed) } catch { return $null }
}

function Get-ConfigFolderFromServer {
    # Ask the installed server which folder it reads. It reports a config source of type
    # "document" for the main config file, else "directory".
    param(
        [string] $Exe,
        [Parameter(Mandatory)][string] $ConfigHome
    )
    if (-not $Exe) { return $null }
    try { $result = Invoke-OpenCode -Exe $Exe -ConfigHome $ConfigHome -Arguments @('--standalone', 'api', 'get', '/api/config') }
    catch { return $null }
    $sources = ConvertFrom-JsonSafe -Text ($result.Out -join "`n")
    if (-not $sources) { return $null }
    $document = @($sources) | Where-Object { $_.type -eq 'document' -and $_.path } | Select-Object -First 1
    if ($document) { return [pscustomobject]@{ Path = (Split-Path -Parent $document.path); Source = 'document' } }
    $directory = @($sources) | Where-Object { $_.type -eq 'directory' -and $_.path } | Select-Object -First 1
    if ($directory) { return [pscustomobject]@{ Path = $directory.path; Source = 'directory' } }
    return $null
}

function Get-InstalledState {
    # Runs the installed server privately against the installed folder and returns the catalog
    # (`models`), the agent table (`debug agents`), the plugin load log, and the config sources.
    param(
        [Parameter(Mandatory)][string] $Exe,
        [Parameter(Mandatory)][string] $ConfigHome,
        [Parameter(Mandatory)][string] $Directory
    )
    $modelsResult = Invoke-OpenCode -Exe $Exe -ConfigHome $ConfigHome -WorkingDirectory $Directory `
        -Environment @{ OPENCODE_DISABLE_FREE_MODELS = '1' } -Arguments @('--standalone', 'models')
    $agentsResult = Invoke-OpenCode -Exe $Exe -ConfigHome $ConfigHome -WorkingDirectory $Directory `
        -Environment @{ OPENCODE_DISABLE_FREE_MODELS = '1' } -Arguments @('--standalone', 'debug', 'agents')
    $logResult = Invoke-OpenCode -Exe $Exe -ConfigHome $ConfigHome -WorkingDirectory $Directory `
        -Environment @{ OPENCODE_DISABLE_FREE_MODELS = '1' } -Arguments @('--standalone', '--print-logs', '--log-level', 'info', 'models')
    $configResult = Invoke-OpenCode -Exe $Exe -ConfigHome $ConfigHome -WorkingDirectory $Directory `
        -Arguments @('--standalone', 'debug', 'config')
    return [pscustomobject]@{
        Models       = @($modelsResult.Out | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Za-z0-9._\-]+/[^\s]+$' } | Sort-Object -CaseSensitive -Unique)
        Agents       = @(ConvertFrom-JsonSafe -Text ($agentsResult.Out -join "`n"))
        PluginLog    = @($logResult.Err) + @($logResult.Out)
        ConfigSource = @(ConvertFrom-JsonSafe -Text ($configResult.Out -join "`n"))
    }
}

<#
    Windows has no symlink for ordinary users (it needs SeCreateSymbolicLinkPrivilege, i.e.
    Developer Mode or elevation) and a directory junction cannot point at a *file*. Instead of
    copying files around, keep one real folder per directory when that is possible:

      <target>                 -> junction -> <repo>\opencode\windows
      <target>\plugins\...     -> junction -> <repo>\opencode\windows\plugins\...

    A junction is created by every process without privileges (-ItemType Junction) and is
    resolved by OpenCode, Windows Explorer, and editors like a normal directory. If the folder
    already exists with real content (a copy-mode install), it is left alone and reported.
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
                Write-Verbose "Leaving the real folder $Link alone (it has $($children.Count) entries); copy mode."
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

    if ($To -eq $From) {
        Write-Verbose "Junction already makes $From reachable as $To"
        return $true
    }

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

function Set-InstalledInstructionsPath {
    # The repository opencode.jsonc carries a placeholder home path. Point the installed copy at
    # the real AGENTS.md in the folder the server reads; this also upgrades installs made by an
    # older script that hard-coded %APPDATA%\opencode.
    param(
        [Parameter(Mandatory)][string] $ConfigFile,
        [Parameter(Mandatory)][string] $ConfigFolder
    )
    if (-not (Test-Path -LiteralPath $ConfigFile -PathType Leaf)) { return $false }
    $text = Get-Content -LiteralPath $ConfigFile -Raw
    $agentsPath = (Join-Path $ConfigFolder 'AGENTS.md').Replace('\', '\\')
    $pattern = '("instructions"\s*:\s*\[\s*")[^"]*("\s*\])'
    if ($text -notmatch $pattern) { return $false }
    $updated = [regex]::Replace($text, $pattern, { param($m) $m.Groups[1].Value + $agentsPath + $m.Groups[2].Value })
    if ($updated -eq $text) { return $false }
    if ($PSCmdlet.ShouldProcess($ConfigFile, 'Point instructions at the installed AGENTS.md')) {
        [System.IO.File]::WriteAllText($ConfigFile, $updated, (New-Object System.Text.UTF8Encoding($false)))
    }
    return $true
}

# ---------------------------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------------------------

$Source = (Resolve-Path -LiteralPath $Source).Path
$openCode = Resolve-OpenCodeExe -Explicit $OpenCodeExe
$openCodeVersion = 'unknown'
if ($openCode) {
    $versionResult = Invoke-OpenCode -Exe $openCode -Arguments @('--version')
    if (($versionResult.Out -join ' ') -match '(\d+\.\d+\.\d+)') { $openCodeVersion = $Matches[1] }
}

# Detect the folder the installed server reads. The real environment is probed: with no
# XDG_CONFIG_HOME the server reads %USERPROFILE%\.config\opencode on 2.6.4.
$detected = $null
$detectedSource = $null
if ($openCode) {
    $realConfigHome = $env:XDG_CONFIG_HOME
    if (-not $realConfigHome) { $realConfigHome = Join-Path $env:USERPROFILE '.config' }
    $realConfigHome = [System.IO.Path]::GetFullPath($realConfigHome)
    $detected = Get-ConfigFolderFromServer -Exe $openCode -ConfigHome $realConfigHome
    if ($detected) { $detectedSource = $detected.Source }
}

if ($Target) {
    $TargetFull = [System.IO.Path]::GetFullPath($Target)
}
elseif ($detected) {
    $TargetFull = [System.IO.Path]::GetFullPath($detected.Path)
}
elseif ($env:XDG_CONFIG_HOME) {
    $TargetFull = [System.IO.Path]::GetFullPath((Join-Path $env:XDG_CONFIG_HOME 'opencode'))
}
else {
    $TargetFull = [System.IO.Path]::GetFullPath((Join-Path $env:USERPROFILE '.config\opencode'))
}

Write-Host "OpenCode lockdown for Windows"
Write-Host "  Source:    $Source"
Write-Host "  Target:    $TargetFull"
Write-Host "  opencode:  $(if ($openCode) { $openCode } else { '<not found>' })"
Write-Host "  version:   $openCodeVersion"
if ($detectedSource) { Write-Host "  detected:  $($detected.Path) (from $detectedSource)" }
else {
    Write-Warning 'Could not ask the installed server for its config folder; using the default layout. Run Test-OpenCodePolicy.ps1 afterwards to confirm the server reads it.'
}
Write-Host ''

if (-not $openCode) {
    Write-Warning 'No opencode executable found (PATH or the desktop app). Files will still be installed; open a new terminal or pass -OpenCodeExe.'
}

# Refuse to install where the server would not read it.
$appDataConfig = [System.IO.Path]::GetFullPath((Join-Path $env:APPDATA 'opencode'))
$homeConfig = [System.IO.Path]::GetFullPath((Join-Path $env:USERPROFILE '.config\opencode'))
if ($openCodeVersion -match '^2\.' -and -not $env:XDG_CONFIG_HOME) {
    if ($TargetFull -eq $appDataConfig -and $TargetFull -ne $homeConfig) {
        throw "OpenCode $openCodeVersion on Windows reads '$homeConfig', not '$appDataConfig'. Re-run without -Target (or pass -Target '$homeConfig'). Installing there would leave the lockdown inert."
    }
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

$instructionsRewritten = $false
$copyProblem = $false
if ((Test-Path -LiteralPath $TargetFull -PathType Container) -and -not (Test-IsReparsePoint $TargetFull)) {
    foreach ($file in $files) {
        $from = Join-Path $Source $file.From
        $to = Join-Path $TargetFull $file.To
        if (Copy-LockdownFile -RelativePath $file.Relative -From $from -To $to) {
            if ($file.Relative -eq 'opencode.jsonc' -and -not (Test-IsReparsePoint $to)) {
                $instructionsRewritten = Set-InstalledInstructionsPath -ConfigFile $to -ConfigFolder $TargetFull
            }
            $installed += [pscustomobject]@{
                path   = $file.Relative.Replace('\', '/')
                sha256 = (Get-FileHashString $to)
            }
        }
        else { $copyProblem = $true }
    }

    $manifest = [pscustomobject]@{
        schema     = 2
        installed  = (Get-Date).ToString('o')
        source     = $Source
        target     = $TargetFull
        mode       = 'copy'
        opencode   = $openCodeVersion
        configHome = $(if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $env:USERPROFILE '.config' })
        detected   = $(if ($detectedSource) { $detectedSource } else { 'default' })
        provider   = $AllowedProvider
        models     = $AllowedModels
        files      = @($installed)
    }
    $manifestPath = Join-Path $TargetFull 'lockdown-manifest.json'
    if ($PSCmdlet.ShouldProcess($manifestPath, 'Write manifest')) {
        # The manifest has no // comments, so Windows PowerShell 5.1's ConvertFrom-Json reads it as-is.
        $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifestPath -Encoding UTF8
    }
}

# ---------------------------------------------------------------------------------------------
# Phase 3: validate that the installed server reads the folder and enforces the allowlist
# ---------------------------------------------------------------------------------------------

$validateFailed = $false
if ($openCode -and -not $NoValidate -and -not $WhatIfPreference) {
    Write-Host ''
    Write-Host 'Validating with private servers (opencode --standalone) in the installed folder...'
    $state = $null
    try {
        $state = Get-InstalledState -Exe $openCode -ConfigHome $TargetFull -Directory $Source
    }
    catch {
        Write-Warning "Validation could not run: $($_.Exception.Message)"
    }

    $problems = New-Object System.Collections.Generic.List[string]
    if (-not $state) {
        $problems.Add('the private server could not be queried')
    }
    else {
        $pluginLine = @($state.PluginLog | Where-Object { $_ -match 'loading plugin' -and $_ -match 'lock-default-model' })
        $pluginError = @($state.PluginLog | Where-Object { $_ -match 'failed to load plugin' -and $_ -match 'lock-default-model' })
        if ($pluginLine.Count -eq 0) { $problems.Add('plugin lock-default-model was not loaded') }
        elseif ($pluginError.Count -gt 0) { $problems.Add('plugin lock-default-model failed to load: ' + ($pluginError[0] -replace '^.*cause=', '')) }

        $expected = @($AllowedModels) | Sort-Object -CaseSensitive
        $actual = @($state.Models)
        if ((Compare-Object -ReferenceObject $expected -DifferenceObject $actual -CaseSensitive) -ne $null -or $actual.Count -ne $expected.Count) {
            $problems.Add("catalog is $(if ($actual.Count) { $actual -join ', ' } else { '<empty>' }) (expected $($AllowedModels -join ', '))")
        }

        $agents = @($state.Agents)
        if ($agents.Count -eq 0) { $problems.Add('the agent table is empty (debug agents returned nothing)') }
        else {
            $wrongAgents = @($agents | Where-Object {
                    $ref = $_.model
                    -not $ref -or $ref.providerID -ne $AllowedProvider -or $AllowedModels -notcontains "$($ref.providerID)/$($ref.id)"
                } | ForEach-Object { $_.id })
            if ($wrongAgents.Count -gt 0) { $problems.Add("agents not on an allowed model: $($wrongAgents -join ', ')") }
        }
    }

    if ($problems.Count -eq 0) {
        Write-Host "OK: plugin active, catalog is exactly $($AllowedModels -join ' and '), every agent is on an allowed DeepInfra model." -ForegroundColor Green
    }
    else {
        $validateFailed = $true
        foreach ($problem in $problems) { Write-Warning $problem }
        Write-Warning 'Run Test-OpenCodePolicy.ps1 to see which layer drifted and how to fix it.'
    }
}

# ---------------------------------------------------------------------------------------------
# Phase 4: API key + next steps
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
Write-Host "Done. In a project directory run: opencode   (or start OpenCode Desktop)"
Write-Host 'The Windows TUI needs a real terminal: Windows Terminal (wt.exe), not the legacy console host.'
Write-Host "Desktop and the CLI share this config because both read $TargetFull."
if ($openCode -and [bool](Get-Process -Name 'opencode-cli', 'opencode-desktop' -ErrorAction SilentlyContinue)) {
    Write-Host 'A server is already running; it reloads config files automatically. To be sure it picked up this install: opencode service restart'
}
if ($instructionsRewritten) { Write-Host "The installed opencode.jsonc now points instructions at $TargetFull\AGENTS.md." }
if ($copyProblem) { exit 1 }
if ($validateFailed) { exit 1 }
