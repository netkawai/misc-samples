# Global agent instructions (Windows)

<!--
Source of truth: misc-samples/opencode/windows/AGENTS.md
Installed by opencode/windows/Setup-OpenCodeLockdown.ps1 as
  %USERPROFILE%\.config\opencode\AGENTS.md
(the Windows equivalent of ~/.config/opencode/AGENTS.md). It is loaded for every project.
OpenCode 2.6.4 reads %XDG_CONFIG_HOME%\opencode when XDG_CONFIG_HOME is set, otherwise
%USERPROFILE%\.config\opencode; it does not read %APPDATA%\opencode.
This is an instruction layer only. Enforcement lives in the same folder:
  opencode.jsonc                         (model, policies, agents, permissions, instructions, plugins)
  plugins/lock-default-model/index.ts    (catalog + session model allowlist, subagent model override)
Deploying a real file (not a symlink) is deliberate, see README.md.
-->

## Model policy (MUST follow)

Only these two models are permitted:

- `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214` (default)
- `deepinfra/Qwen/Qwen3.5-397B-A17B`

`deepinfra` is the only allowed provider. Do not select, suggest, or request any other model or
provider, and do not try to work around the allowlist.

If you observe that the policy is not being enforced — for example the model picker or any tool
lists a model outside the two above, either allowed model is missing, an agent runs on another
model, or the catalog grew again — stop and report it to the user instead of continuing. Say that
the allowlist/config appears to have drifted after an OpenCode update, and point the user to
`opencode.jsonc` and `plugins/lock-default-model/index.ts` in the OpenCode config folder
(`~/.config/opencode` on Windows, or `%XDG_CONFIG_HOME%\opencode` when XDG_CONFIG_HOME is set).

## Subagents

Subagents may run on either allowed model. When launching a subagent, leave the model unset
(inherit) or choose one of the two allowed models. Spawning a subagent requires user approval;
never attempt to bypass or pre-approve that prompt.

## When the user asks about this setup

Explain that enforcement is layered:

1. `policies` (`provider.use`) limit the provider to `deepinfra`.
2. `agents` pin the built-in agents to DeepSeek.
3. `plugins/lock-default-model/index.ts` trims the catalog to the two models, pins disallowed session
   models back to DeepSeek, and constrains `subagent` model overrides.

This `AGENTS.md` is a guardrail that asks you to notice and report drift; it does not enforce
anything by itself.

## Upgrading OpenCode on Windows

OpenCode for Windows is installed from the standalone CLI or desktop download (package managers are
not supported on Windows). After any update, run this in Windows PowerShell from the checkout:

```powershell
powershell.exe -ExecutionPolicy Bypass -File opencode\windows\Test-OpenCodePolicy.ps1
```

It reports drift in the model allowlist, agent pins, plugin loading, the running service, and the
config folder itself, and exits non-zero on drift.
