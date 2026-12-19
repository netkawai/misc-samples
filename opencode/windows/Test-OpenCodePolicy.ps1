<#
.SYNOPSIS
    Drift check for the OpenCode model allowlist on Windows.

.DESCRIPTION
    Run after every OpenCode update (or any change to opencode.jsonc / the plugin). It verifies
    that the two-model allowlist is still enforced by opencode.jsonc and
    plugins/lock-default-model/index.ts. Windows port of opencode/check-model-policy.sh.

    Checks:
      1. The effective config folder is %APPDATA%\opencode (setup went to the right place).
      2. opencode.jsonc and the plugin exist where the desktop app and CLI read them.
      3. `opencode --standalone models` lists exactly the two allowed models.
      4. Every built-in agent resolves to the default model on the allowed provider.
      5. Policies and the experimental keys are still parsed by the server.
      6. The plugin loads without errors.
      7. Files on disk still match lockdown-manifest.json (out-of-band edits).

    Exit codes: 0 = OK, 1 = drift detected, 2 = setup error.

.PARAMETER Quiet
    Print only problems and the final summary.

.PARAMETER Json
    Print a single JSON report.

.PARAMETER Target
    Override the config folder (default: %APPDATA%\opencode).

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
    [string] $Target = (Join-Path $env:APPDATA 'opencode'),
    [switch] $AllowUnpinnedApiKey
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$Script:AllowedProvider = 'deepinfra'
$Script:DefaultModel = 'deepseek-ai/DeepSeek-V4.1-Flash-1017'
$Script:FallbackModel = 'Qwen/Qwen3.5-397B-A17B'
$Script:RequiredAgents = @('build', 'compaction', 'explore', 'general', 'plan', 'summary', 'title')
$Script:Fail = 0
$Script:Notes = New-Object System.Collections.Generic.List[string]
$Script:Detail = New-Object System.Collections.Generic.List[string]
$Script:TargetFull = [System.IO.Path]::GetFullPath($Target)
# ProcessStartInfo template prepared after the PATH check; every opencode call clones it.
$Script:OpenCodeStartInfo = $null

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

function Invoke-OpenCode {
    # Runs opencode with a private server so the check sees a fresh, complete plugin load rather
    # than a long-running shared service that predates an update.
    param([Parameter(Mandatory)][string[]] $Arguments)
    # Start from the prepared StartInfo so every call inherits XDG_CONFIG_HOME = -Target.
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $Script:OpenCodeStartInfo
    if (-not $process.StartInfo.EnvironmentVariables.ContainsKey('XDG_CONFIG_HOME')) {
        $process.StartInfo.EnvironmentVariables['XDG_CONFIG_HOME'] = $Script:TargetFull
    }
    if ($process.StartInfo.PSObject.Properties['ArgumentList']) {
        $process.StartInfo.ArgumentList.Add('--standalone')
        foreach ($argument in $Arguments) { $process.StartInfo.ArgumentList.Add($argument) }
    }
    else {
        # Windows PowerShell 5.1 has no ArgumentList; quote by hand (no embedded quotes expected).
        $process.StartInfo.Arguments = (@('--standalone') + $Arguments | ForEach-Object {
                if ($_ -match '\s') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
            }) -join ' '
    }
    [void] $process.Start()
    # Async pumps: `opencode --print-logs` writes a lot to stderr, so never read one stream to the
    # end before the other (that deadlocks at the pipe buffer limit).
    $outTask = $process.StandardOutput.ReadToEndAsync()
    $errTask = $process.StandardError.ReadToEndAsync()
    [void] $process.WaitForExit()
    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        Out      = @(($outTask.Result -split "\r?\n") | Where-Object { $_ -ne $null })
        Err      = @(($errTask.Result -split "\r?\n") | Where-Object { $_ -ne $null })
    }
}

# ---------------------------------------------------------------------------------------------

if (-not (Get-Command opencode -ErrorAction SilentlyContinue)) {
    Write-Host 'opencode not found in PATH. Open a new terminal after installing OpenCode (or restart the desktop app installer).' -ForegroundColor Red
    exit 2
}

# 0. The server reads the config folder; do not point the checks at anyone's personal setup.
#    The desktop app and the CLI resolve the global folder the same way (XDG_CONFIG_HOME, else
#    %APPDATA%), so pin it for every opencode process started below.
$startInfo = New-Object System.Diagnostics.ProcessStartInfo
$startInfo.FileName = 'opencode.exe'
if (-not (Get-Command opencode.exe -ErrorAction SilentlyContinue)) { $startInfo.FileName = 'opencode' }
$startInfo.UseShellExecute = $false
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true
$startInfo.CreateNoWindow = $true
$startInfo.EnvironmentVariables['XDG_CONFIG_HOME'] = $Script:TargetFull
$Script:OpenCodeStartInfo = $startInfo

$versionResult = Invoke-OpenCode -Arguments @('--version')
$version = 'unknown'
if ($versionResult.Out -match '(\S+)\s*$') { $version = $Matches[1] }
$expectedModel = "$($Script:AllowedProvider)/$($Script:DefaultModel)"

# 1. The config folder the servers read.
$expectedConfig = [System.IO.Path]::GetFullPath((Join-Path $env:APPDATA 'opencode'))
if ($Script:TargetFull -eq $expectedConfig) {
    Add-Ok 'config folder is %APPDATA%\opencode'
}
else {
    Add-Fail 'config folder is not %APPDATA%\opencode' @("got $($Script:TargetFull); the desktop app and CLI read $expectedConfig")
}

# 2. Required files (junction or copy both fine).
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
$allowed = @("$($Script:AllowedProvider)/$($Script:DefaultModel)", "$($Script:AllowedProvider)/$($Script:FallbackModel)") | Sort-Object -CaseSensitive
$modelsResult = Invoke-OpenCode -Arguments @('models')
$models = @($modelsResult.Out | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -CaseSensitive -Unique)
if ((Compare-Object -ReferenceObject $allowed -DifferenceObject $models -CaseSensitive) -eq $null -and $models.Count -eq $allowed.Count) {
    Add-Ok "catalog lists exactly $($Script:AllowedProvider)/{$($Script:DefaultModel),$($Script:FallbackModel)}"
}
else {
    $detail = @('expected:')
    foreach ($line in $allowed) { $detail += "         $line" }
    if (@($models).Count -eq 0) {
        $detail += 'got: <empty>'
    }
    else {
        foreach ($line in @($models)) { $detail += "got:     $line" }
    }
    $detail += '-> plugin/model.transform not applied, or models.dev/provider catalog changed.'
    Add-Fail 'catalog drifted from the two-model allowlist' $detail
}

# 4. Every built-in agent resolves to the default model.
$agentsResult = Invoke-OpenCode -Arguments @('debug', 'agents')
try {
    # debug agents prints the raw API response; the agent list may sit at the top level or in .data.
    $parsed = ($agentsResult.Out -join "`n") | ConvertFrom-Json
    if ($parsed -is [System.Array]) { $agents = @($parsed) }
    elseif ($parsed.PSObject.Properties['data']) { $agents = @($parsed.data) }
    else { $agents = @($parsed) }
    $agentDrift = New-Object System.Collections.Generic.List[string]
    foreach ($name in $Script:RequiredAgents) {
        $agent = $agents | Where-Object { $_.id -eq $name } | Select-Object -First 1
        if ($null -eq $agent) { $agentDrift.Add("$name : <missing agent>"); continue }
        $providerID = $null; $modelID = $null
        if ($agent.PSObject.Properties['model'] -and $agent.model) {
            if ($agent.model.PSObject.Properties['providerID']) { $providerID = $agent.model.providerID }
            if ($agent.model.PSObject.Properties['id']) { $modelID = $agent.model.id }
            if (-not $modelID -and $agent.model.PSObject.Properties['model']) { $modelID = $agent.model.model }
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
catch {
    Add-Fail 'could not parse `opencode debug agents` output' @($_.Exception.Message)
}

# 5 config keys: inspect document infos only. A lower-priority config (or an internal one) can
# contribute these keys, so match each key to the documents that actually define it.
$configResult = Invoke-OpenCode -Arguments @('debug', 'config')
try {
    $documents = @((($configResult.Out -join "`n") | ConvertFrom-Json) |
        Where-Object { $_.type -eq 'document' -and $_.info })
    $needed = [ordered]@{
        'policies provider.use'             = { param($i) @($i.policies | Where-Object { $_.action -eq 'provider.use' }).Count -gt 0 }
        'policies experimental.permission.save' = { param($i) @($i.policies | Where-Object { $_.action -eq 'experimental.permission.save' }).Count -gt 0 }
        'policies experimental.tool.auto'   = { param($i) @($i.policies | Where-Object { $_.action -eq 'experimental.tool.auto' }).Count -gt 0 }
        'subagent permission rule'          = { param($i) @($i.permissions | Where-Object { $_.action -eq 'subagent' }).Count -gt 0 }
    }
    $policyIssues = New-Object System.Collections.Generic.List[string]
    foreach ($name in @($needed.Keys)) {
        $found = $false
        foreach ($document in $documents) { if (& $needed[$name] $document.info) { $found = $true; break } }
        if (-not $found) { $policyIssues.Add("missing $name") }
    }
    $policyDetail = $policyIssues.ToArray() + @('-> check opencode.jsonc against the current schema.')
    if ($policyIssues.Count -eq 0) {
        Add-Ok 'policies and permissions are still parsed'
    }
    else {
        Add-Fail 'config keys stopped being applied (V1 fallback? renamed?)' $policyDetail
    }

    $agentDocs = @($documents | Where-Object { $_.info.agents })
    $agentIssues = New-Object System.Collections.Generic.List[string]
    if ($agentDocs.Count -eq 0) { $agentIssues.Add('no document defines config.agents') }
    else {
        # Merge agent entries by name; the first document that defines an agent wins, like the
        # highest-priority config file.
        $merged = @{}
        foreach ($document in $agentDocs) {
            foreach ($property in $document.info.agents.PSObject.Properties) {
                if (-not $merged.ContainsKey($property.Name)) { $merged[$property.Name] = $property.Value }
            }
        }
        foreach ($name in $Script:RequiredAgents) {
            $entry = $merged[$name]
            if (-not $entry) { $agentIssues.Add("no agents.$name pin"); continue }
            # The server normalizes "provider/model" strings to { providerID, model }.
            $entryModel = $null
            if ($entry.PSObject.Properties['model'] -and $entry.model) {
                if ($entry.model -is [string]) { $entryModel = $entry.model }
                elseif ($entry.model.PSObject.Properties['providerID']) { $entryModel = "$($entry.model.providerID)/$($entry.model.model)" }
            }
            if ($entryModel -ne $expectedModel) { $agentIssues.Add("agents.$name model is '$entryModel' (expected $expectedModel)") }
        }
    }
    if ($agentIssues.Count -eq 0) {
        Add-Ok "config pins $($Script:RequiredAgents.Count) agents to $expectedModel"
    }
    else {
        $agentDetail = $agentIssues.ToArray() + @('-> config.agents override or agent IDs changed.')
        Add-Fail 'config agents block drifted' $agentDetail
    }
}
catch {
    Add-Fail 'could not parse `opencode debug config` output' @($_.Exception.Message)
}

# 6. Plugin loads cleanly (plugin logs go to stderr).
$logResult = Invoke-OpenCode -Arguments @('--print-logs', '--log-level', 'info', 'models')
$log = ($logResult.Out + $logResult.Err) -join "`n"
if ($log -match 'loading plugin.*lock-default-model') {
    $errors = @($log -split "`n" | Where-Object { $_ -match '(?i)level=(ERROR|FATAL)|plugin.*(error|failed|invalid)' } | Select-Object -First 5)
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

# 8. API key reminder (not drift).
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
