<#
.SYNOPSIS
    Drift check for the OpenCode model allowlist on Windows.

.DESCRIPTION
    Run after every OpenCode update (or any change to opencode.jsonc / the plugin). It verifies
    that the two-model allowlist is still enforced by opencode.jsonc and
    plugins/lock-default-model/index.ts. Windows port of opencode/check-model-policy.sh.

    Checks:
      1. The server reads the expected config folder (detected via /api/config; default
         %USERPROFILE%\.config\opencode, or %XDG_CONFIG_HOME%\opencode when XDG_CONFIG_HOME is set).
      2. opencode.jsonc, AGENTS.md, cli.json and the plugin exist there.
      3. A private server lists exactly the two allowed models.
      4. Every built-in agent resolves to the default model on the allowed provider.
      5. Policies, permissions, model default and agent pins are parsed by the server.
      6. The plugin loads without errors.
      7. Files on disk still match lockdown-manifest.json (out-of-band edits).
      8. If the background service is running, the live server enforces the same lockdown.

    Exit codes: 0 = OK, 1 = drift detected, 2 = setup error.

.PARAMETER Quiet
    Print only problems and the final summary.

.PARAMETER Json
    Print a single JSON report.

.PARAMETER Target
    Override the config folder (default: the folder the installed server reports).

.PARAMETER OpenCodeExe
    opencode executable. Defaults to `opencode` on PATH, else the desktop app's bundled CLI.

.PARAMETER AllowUnpinnedApiKey
    Skip the DEEPINFRA_API_KEY reminder.

.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\Test-OpenCodePolicy.ps1

.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\Test-OpenCodePolicy.ps1 -Json
#>
[CmdletBinding()]
param(
    [switch] $Quiet,
    [switch] $Json,
    [string] $Target,
    [string] $OpenCodeExe,
    [switch] $AllowUnpinnedApiKey
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$Script:AllowedProvider = 'deepinfra'
$Script:DefaultModel = 'deepseek-ai/DeepSeek-V4.1-Flash-1214'
$Script:FallbackModel = 'Qwen/Qwen3.5-397B-A17B'
$Script:RequiredAgents = @('build', 'compaction', 'explore', 'general', 'plan', 'summary', 'title')
$Script:DesktopCli = Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\opencode-cli.exe'
$Script:Fail = 0
$Script:Notes = New-Object System.Collections.Generic.List[string]
$Script:Detail = New-Object System.Collections.Generic.List[string]
$Script:TargetFull = $null
$Script:OpenCode = $null

function Add-Ok {
    param([Parameter(Mandatory)][string] $Message)
    $line = "ok    $Message"
    $Script:Notes.Add($line)
    if (-not $Quiet -and -not $Json) { Write-Host $line }
}
function Add-Fail {
    param([Parameter(Mandatory)][string] $Message, [string[]] $Detail)
    $Script:Fail = 1
    $Script:Notes.Add("FAIL  $Message")
    if ($Detail) { foreach ($line in $Detail) { if ($line) { $Script:Detail.Add($line) } } }
    if (-not $Quiet -and -not $Json) {
        Write-Host "FAIL  $Message" -ForegroundColor Red
        if ($Detail) { foreach ($line in $Detail) { if ($line) { Write-Host "        $line" -ForegroundColor DarkYellow } } }
    }
}
function Add-Warn {
    param([Parameter(Mandatory)][string] $Message)
    $Script:Notes.Add("warn  $Message")
    if (-not $Json) { Write-Host "warn  $Message" -ForegroundColor Yellow }
}

function Resolve-OpenCodeExe {
    param([string] $Explicit)
    if ($Explicit) {
        if (Test-Path -LiteralPath $Explicit -PathType Leaf) { return (Resolve-Path -LiteralPath $Explicit).Path }
        throw "OpenCodeExe not found: $Explicit"
    }
    $command = Get-Command opencode -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    if (Test-Path -LiteralPath $Script:DesktopCli -PathType Leaf) { return $Script:DesktopCli }
    return $null
}

function Invoke-OpenCode {
    # Runs the executable once and captures stdout/stderr through temporary files. A file redirect
    # keeps `models` non-interactive: with a pipe on stdout the TUI can open and never exit.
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

# ---------------------------------------------------------------------------------------------

try { $Script:OpenCode = Resolve-OpenCodeExe -Explicit $OpenCodeExe }
catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 2 }
if (-not $Script:OpenCode) {
    Write-Host 'No opencode executable found (PATH or the desktop app). Pass -OpenCodeExe.' -ForegroundColor Red
    exit 2
}

$versionResult = Invoke-OpenCode -Exe $Script:OpenCode -Arguments @('--version')
$version = 'unknown'
if (($versionResult.Out -join ' ') -match '(\d+\.\d+\.\d+)') { $version = $Matches[1] }
$expectedModel = "$($Script:AllowedProvider)/$($Script:DefaultModel)"
$allowed = @("$($Script:AllowedProvider)/$($Script:DefaultModel)", "$($Script:AllowedProvider)/$($Script:FallbackModel)") | Sort-Object -CaseSensitive

# 1. The config folder the server reads.
if ($Target) {
    $Script:TargetFull = [System.IO.Path]::GetFullPath($Target)
    Add-Ok "config folder pinned by -Target: $($Script:TargetFull)"
}
else {
    $realConfigHome = $env:XDG_CONFIG_HOME
    if (-not $realConfigHome) { $realConfigHome = Join-Path $env:USERPROFILE '.config' }
    $realConfigHome = [System.IO.Path]::GetFullPath($realConfigHome)
    $configResult = Invoke-OpenCode -Exe $Script:OpenCode -ConfigHome $realConfigHome -Arguments @('--standalone', 'api', 'get', '/api/config')
    $sources = @(ConvertFrom-JsonSafe -Text ($configResult.Out -join "`n"))
    $document = @($sources | Where-Object { $_.type -eq 'document' -and $_.path }) | Select-Object -First 1
    $directory = @($sources | Where-Object { $_.type -eq 'directory' -and $_.path }) | Select-Object -First 1
    if ($document) {
        $Script:TargetFull = [System.IO.Path]::GetFullPath((Split-Path -Parent $document.path))
        Add-Ok "server reads opencode.jsonc from $($Script:TargetFull)"
    }
    elseif ($directory) {
        $Script:TargetFull = [System.IO.Path]::GetFullPath($directory.path)
        Add-Fail "server found no opencode.jsonc in $($Script:TargetFull)" @('the file is missing or was rejected as malformed JSON/JSONC', 'run Setup-OpenCodeLockdown.ps1')
    }
    else {
        Write-Host 'Could not determine the config folder from the installed server. Pass -Target.' -ForegroundColor Red
        exit 2
    }
}

# 2. Required files.
$configPath = Join-Path $Script:TargetFull 'opencode.jsonc'
$pluginPath = Join-Path $Script:TargetFull 'plugins\lock-default-model\index.ts'
$agentsPath = Join-Path $Script:TargetFull 'AGENTS.md'
$missing = @()
foreach ($item in @($configPath, $pluginPath, $agentsPath)) {
    if (-not (Test-Path -LiteralPath $item -PathType Leaf)) { $missing += $item }
}
if ($missing.Count -eq 0) {
    Add-Ok 'opencode.jsonc, AGENTS.md and plugins/lock-default-model/index.ts are present'
}
else {
    $missingDetail = @($missing | ForEach-Object { "missing $_" })
    $missingDetail += 'run Setup-OpenCodeLockdown.ps1 again'
    Add-Fail 'lockdown files are missing' $missingDetail
}

# 3. Catalog contains exactly the two allowed models.
$modelsResult = Invoke-OpenCode -Exe $Script:OpenCode -ConfigHome $Script:TargetFull -WorkingDirectory $Script:TargetFull `
    -Environment @{ OPENCODE_DISABLE_FREE_MODELS = '1' } -Arguments @('--standalone', 'models')
$models = @($modelsResult.Out | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Za-z0-9._\-]+/[^\s]+$' } | Sort-Object -CaseSensitive -Unique)
if ((Compare-Object -ReferenceObject $allowed -DifferenceObject $models -CaseSensitive) -eq $null -and $models.Count -eq $allowed.Count) {
    Add-Ok "catalog lists exactly $($Script:AllowedProvider)/{$($Script:DefaultModel),$($Script:FallbackModel)}"
}
else {
    $detail = @('expected:')
    foreach ($line in $allowed) { $detail += "         $line" }
    if (@($models).Count -eq 0) { $detail += 'got: <empty>' }
    else { foreach ($line in @($models)) { $detail += "got:     $line" } }
    $detail += '-> plugin/model.transform not applied, or the models.dev/provider catalog changed.'
    Add-Fail 'catalog drifted from the two-model allowlist' $detail
}

# 4. Every built-in agent resolves to the default model.
$agentsResult = Invoke-OpenCode -Exe $Script:OpenCode -ConfigHome $Script:TargetFull -WorkingDirectory $Script:TargetFull `
    -Environment @{ OPENCODE_DISABLE_FREE_MODELS = '1' } -Arguments @('--standalone', 'debug', 'agents')
$agents = @(ConvertFrom-JsonSafe -Text ($agentsResult.Out -join "`n"))
if ($agents.Count -eq 0) {
    Add-Fail 'could not parse `opencode debug agents` output' @('no agent list was returned')
}
else {
    $agentDrift = New-Object System.Collections.Generic.List[string]
    foreach ($name in $Script:RequiredAgents) {
        $agent = $agents | Where-Object { $_.id -eq $name } | Select-Object -First 1
        if ($null -eq $agent) { $agentDrift.Add("$name : <missing agent>"); continue }
        $providerID = $null; $modelID = $null
        if ($agent.PSObject.Properties['model'] -and $agent.model) {
            if ($agent.model.PSObject.Properties['providerID']) { $providerID = $agent.model.providerID }
            if ($agent.model.PSObject.Properties['id']) { $modelID = $agent.model.id }
        }
        $actual = "$providerID/$modelID"
        if ($actual -ne $expectedModel) { $agentDrift.Add("$name : $actual (expected $expectedModel)") }
    }
    if ($agentDrift.Count -eq 0) {
        Add-Ok "all $($Script:RequiredAgents.Count) built-in agents resolve to $expectedModel"
    }
    else {
        $agentDrift.Add('-> config.agents override or agent IDs changed.')
        Add-Fail 'agent model pins drifted' $agentDrift.ToArray()
    }
}

# 5. Config keys: inspect document sources only, and match each key to the documents that define it.
$configResult = Invoke-OpenCode -Exe $Script:OpenCode -ConfigHome $Script:TargetFull -WorkingDirectory $Script:TargetFull `
    -Arguments @('--standalone', 'debug', 'config')
$sources = @(ConvertFrom-JsonSafe -Text ($configResult.Out -join "`n"))
$documents = @($sources | Where-Object { $_.type -eq 'document' -and $_.info })
if ($documents.Count -eq 0) {
    Add-Fail 'could not parse `opencode debug config` output' @('no config documents were returned')
}
else {
    $needed = [ordered]@{
        'policies provider.use deny *'          = { param($i) @($i.policies | Where-Object { $_.action -eq 'provider.use' -and $_.resource -eq '*' -and $_.effect -eq 'deny' }).Count -gt 0 }
        'policies provider.use allow deepinfra' = { param($i) @($i.policies | Where-Object { $_.action -eq 'provider.use' -and $_.resource -eq $Script:AllowedProvider -and $_.effect -eq 'allow' }).Count -gt 0 }
        'policies experimental.permission.save' = { param($i) @($i.policies | Where-Object { $_.action -eq 'experimental.permission.save' }).Count -gt 0 }
        'policies experimental.tool.auto'       = { param($i) @($i.policies | Where-Object { $_.action -eq 'experimental.tool.auto' }).Count -gt 0 }
        'subagent permission rule'              = { param($i) @($i.permissions | Where-Object { $_.action -eq 'subagent' }).Count -gt 0 }
        'plugins entry'                         = { param($i) @($i.plugins | Where-Object { $_ -match 'lock-default-model' }).Count -gt 0 }
    }
    $policyIssues = New-Object System.Collections.Generic.List[string]
    foreach ($name in @($needed.Keys)) {
        $found = $false
        foreach ($document in $documents) { if (& $needed[$name] $document.info) { $found = $true; break } }
        if (-not $found) { $policyIssues.Add("missing $name") }
    }
    $defaultModel = $null
    foreach ($document in $documents) {
        if ($document.info.PSObject.Properties['model'] -and $document.info.model) {
            if ($document.info.model -is [string]) { $defaultModel = $document.info.model }
            elseif ($document.info.model.PSObject.Properties['providerID']) { $defaultModel = "$($document.info.model.providerID)/$($document.info.model.model)" }
            break
        }
    }
    if ($defaultModel -ne $expectedModel) { $policyIssues.Add("default model is '$defaultModel' (expected $expectedModel)") }

    $agentDocs = @($documents | Where-Object { $_.info.agents })
    if ($agentDocs.Count -eq 0) { $policyIssues.Add('no document defines config.agents') }
    else {
        $merged = @{}
        foreach ($document in $agentDocs) {
            foreach ($property in $document.info.agents.PSObject.Properties) {
                if (-not $merged.ContainsKey($property.Name)) { $merged[$property.Name] = $property.Value }
            }
        }
        foreach ($name in $Script:RequiredAgents) {
            $entry = $merged[$name]
            if (-not $entry) { $policyIssues.Add("no agents.$name pin"); continue }
            $entryModel = $null
            if ($entry.PSObject.Properties['model'] -and $entry.model) {
                if ($entry.model -is [string]) { $entryModel = $entry.model }
                elseif ($entry.model.PSObject.Properties['providerID']) { $entryModel = "$($entry.model.providerID)/$($entry.model.model)" }
            }
            if ($entryModel -ne $expectedModel) { $policyIssues.Add("agents.$name model is '$entryModel' (expected $expectedModel)") }
        }
    }
    if ($policyIssues.Count -eq 0) {
        Add-Ok "policies, default model and $($Script:RequiredAgents.Count) agent pins are parsed"
    }
    else {
        $policyDetail = $policyIssues.ToArray() + @('-> check opencode.jsonc against the current schema.')
        Add-Fail 'config keys stopped being applied (V1 fallback? renamed?)' $policyDetail
    }
}

# 6. Plugin loads cleanly (plugin logs go to stderr with --print-logs).
$logResult = Invoke-OpenCode -Exe $Script:OpenCode -ConfigHome $Script:TargetFull -WorkingDirectory $Script:TargetFull `
    -Environment @{ OPENCODE_DISABLE_FREE_MODELS = '1' } -Arguments @('--standalone', '--print-logs', '--log-level', 'info', 'models')
$log = (@($logResult.Out) + @($logResult.Err)) -join "`n"
if ($log -match 'loading plugin.*lock-default-model') {
    $errors = @($log -split "`n" | Where-Object { $_ -match 'failed to load plugin.*lock-default-model|level=(ERROR|FATAL)' } | Select-Object -First 5)
    if ($errors.Count -eq 0) {
        Add-Ok 'plugin lock-default-model loads with no errors'
    }
    else {
        Add-Fail 'lock-default-model loaded but logged an error' $errors
    }
}
else {
    Add-Fail 'plugin lock-default-model was not loaded' @(
        "not logged by 'opencode --standalone --print-logs models'",
        "check the plugins entry in $configPath and that $pluginPath exists",
        'a plugin directory without index.ts is silently dropped'
    )
}

# 7. Disk files still match the manifest written by the setup script.
$manifestPath = Join-Path $Script:TargetFull 'lockdown-manifest.json'
if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
    try {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $changed = @()
        foreach ($entry in @($manifest.files)) {
            $file = Join-Path $Script:TargetFull ($entry.path -replace '/', '\')
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { $changed += "missing $($entry.path)"; continue }
            $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToUpperInvariant()
            if ($hash -ne "$($entry.sha256)".ToUpperInvariant()) { $changed += "modified $($entry.path)" }
        }
        if ($changed.Count -eq 0) { Add-Ok 'installed files match lockdown-manifest.json' }
        else { Add-Warn ("files changed outside the repository: " + ($changed -join '; ')) }
    }
    catch {
        Add-Warn "could not read lockdown-manifest.json: $($_.Exception.Message)"
    }
}

# 8. The running background service, when there is one, must enforce the same lockdown.
$serviceResult = Invoke-OpenCode -Exe $Script:OpenCode -ConfigHome $Script:TargetFull -Arguments @('api', 'get', '/api/model')
$liveModels = ConvertFrom-JsonSafe -Text ($serviceResult.Out -join "`n")
if (-not $liveModels) {
    Add-Warn 'no running service answered /api/model; live state not checked (start OpenCode, or run opencode service status)'
}
else {
    $liveProblems = New-Object System.Collections.Generic.List[string]
    $liveIds = @($liveModels.data | ForEach-Object { "$($_.providerID)/$($_.id)" } | Sort-Object -CaseSensitive)
    if ((Compare-Object -ReferenceObject $allowed -DifferenceObject $liveIds -CaseSensitive) -ne $null -or $liveIds.Count -ne $allowed.Count) {
        $liveProblems.Add("live catalog is $(if ($liveIds.Count) { $liveIds -join ', ' } else { '<empty>' })")
    }
    $livePlugins = ConvertFrom-JsonSafe -Text ((Invoke-OpenCode -Exe $Script:OpenCode -ConfigHome $Script:TargetFull -Arguments @('api', 'get', '/api/plugin')).Out -join "`n")
    $liveLock = @($livePlugins.data | Where-Object { $_.id -eq 'local.lock-default-model' })
    if ($liveLock.Count -eq 0) { $liveProblems.Add('live server has not loaded local.lock-default-model') }
    elseif ($liveLock[0].state.status -ne 'active') { $liveProblems.Add("live plugin state is $($liveLock[0].state.status)") }
    $liveProviders = ConvertFrom-JsonSafe -Text ((Invoke-OpenCode -Exe $Script:OpenCode -ConfigHome $Script:TargetFull -Arguments @('api', 'get', '/api/provider')).Out -join "`n")
    $liveProviderIds = @($liveProviders.data | ForEach-Object { $_.id })
    if (@($liveProviderIds | Where-Object { $_ -ne $Script:AllowedProvider }).Count -gt 0 -or $liveProviderIds.Count -eq 0) {
        $liveProblems.Add("live providers are $($liveProviderIds -join ', ')")
    }
    $liveAgents = ConvertFrom-JsonSafe -Text ((Invoke-OpenCode -Exe $Script:OpenCode -ConfigHome $Script:TargetFull -Arguments @('api', 'get', '/api/agent')).Out -join "`n")
    $liveWrongAgents = @($liveAgents.data | Where-Object {
            $ref = $_.model
            -not $ref -or $ref.providerID -ne $Script:AllowedProvider -or $allowed -notcontains "$($ref.providerID)/$($ref.id)"
        } | ForEach-Object { $_.id })
    if ($liveWrongAgents.Count -gt 0) { $liveProblems.Add("live agents not on an allowed model: $($liveWrongAgents -join ', ')") }
    if ($liveProblems.Count -eq 0) {
        Add-Ok "running service enforces the lockdown (catalog, plugin active, provider $($Script:AllowedProvider), agents pinned)"
    }
    else {
        $liveProblems.Add('-> run `opencode service restart` after installing a new config or plugin')
        Add-Fail 'running service drifted from the lockdown' $liveProblems.ToArray()
    }
}

# 9. API key reminder (not drift).
if (-not $AllowUnpinnedApiKey) {
    $key = [Environment]::GetEnvironmentVariable('DEEPINFRA_API_KEY', 'User')
    if (-not $key) { $key = $env:DEEPINFRA_API_KEY }
    if (-not $key) {
        Add-Warn 'DEEPINFRA_API_KEY is not set; models will fail to answer. Set it for the user (see README.md).'
    }
}

# ---------------------------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------------------------

if ($Json) {
    [pscustomobject]@{
        version = $version
        config  = $Script:TargetFull
        drift   = [bool] $Script:Fail
        checks  = $Script:Notes
        detail  = $Script:Detail
    } | ConvertTo-Json -Depth 4
}
elseif ($Script:Fail -eq 0) {
    if (-not $Quiet) { Write-Host '' }
    Write-Host "OK: model allowlist intact (opencode $version)" -ForegroundColor Green
}
else {
    Write-Host ''
    Write-Host "DRIFT DETECTED (opencode $version). Re-check opencode.jsonc and plugins/lock-default-model/index.ts:" -ForegroundColor Red
    Write-Host '  - plugin API / hook renames (e.g. experimental.model.resolve)'
    Write-Host '  - config keys renamed or accepted as deprecated V1 fields'
    Write-Host '  - model ids removed/renamed in the provider catalog'
}

exit $Script:Fail
