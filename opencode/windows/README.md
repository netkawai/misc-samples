# OpenCode model lockdown on Windows (v2 desktop + CLI)

Same policy as the Linux setup two folders up: **only DeepInfra, only two models**, subagents never
silently switch models. This folder is the Windows version.

```
opencode/windows/
├── opencode.jsonc                         server config: model, policies, agents, permissions, plugins
├── AGENTS.md                              global instructions (no symlink needed)
├── cli.json                               pipe/TUI settings
├── plugins/lock-default-model/index.ts    model allowlist plugin (directory form)
├── Setup-OpenCodeLockdown.ps1             installer (Windows PowerShell 5.1 or PowerShell 7)
├── Test-OpenCodePolicy.ps1                drift check, Windows port of check-model-policy.sh
├── INSTALL-WINDOWS.md                     one-page "which file goes where"
└── README.md
```

---

## TL;DR: what to run

```powershell
# Once, normal (not elevated) PowerShell in this folder:
powershell.exe -ExecutionPolicy Bypass -File .\Setup-OpenCodeLockdown.ps1

# Prove it (exits 0 = intact, 1 = drift, 2 = setup error):
powershell.exe -ExecutionPolicy Bypass -File .\Test-OpenCodePolicy.ps1
```

Then start **either** client: `opencode` in Windows Terminal, or the OpenCode Desktop app. Both
read the identical files. A one-page file-by-file copy table is in `INSTALL-WINDOWS.md`.

---

## The "symlink" question: what Windows should use instead

The Linux setup is three symlinks (`~/.config/opencode/opencode.jsonc`, `AGENTS.md`,
`plugins/lock-default-model.ts`) into this repo. Windows cannot copy that:

| Windows mechanism | Works for files? | Needs admin / Developer Mode? | Verdict |
| --- | --- | --- | --- |
| `mklink` symbolic link | yes | **yes** (`SeCreateSymbolicLinkPrivilege`) | no, unless Developer Mode is on |
| directory **junction** | no (directories only) | **no** | **yes, for folders** |
| hard link | yes | no | fragile: breaks when the repo file is replaced; no reflink story |
| copy files | yes | no | always works, but drift-prone |

Recommendation, and the order the installer applies:

1. **Junction the *folder*, not the files.** `%USERPROFILE%\.config\opencode` is a junction to
   `…\misc-samples\opencode\windows`, and its `plugins` folder too. A junction is
   created by a non-elevated process, Windows Explorer shows it as an ordinary folder, and
   OpenCode/editors resolve it transparently. That gives you the "edit once in the repo, both
   clients see it" property of symlinks without the privilege problem.
2. **If the folder already exists with content** (an earlier copy install), the script leaves it
   alone, copies the files, and tells you how to convert. Copy mode is supported permanently: the
   installer never silently deletes anything.
3. **Never a symlink.** `opencode.jsonc` inside the config folder must be its own real file (junction
   targets must be directories), so single files are always copies or reached through the
   junctioned folder.

## Which folder the server reads

OpenCode 2.6.4 for Windows reads `%XDG_CONFIG_HOME%\opencode` when `XDG_CONFIG_HOME` is set, and
`%USERPROFILE%\.config\opencode` otherwise. It **does not read `%APPDATA%\opencode`** even though
Windows sets `APPDATA`. An install left in `%APPDATA%\opencode` loads no config and no plugin, so
the full model catalog stays visible and nothing is enforced.

`Setup-OpenCodeLockdown.ps1` asks the installed server for its folder
(`opencode --standalone api get /api/config`) and refuses to install into `%APPDATA%\opencode` on
v2. `Test-OpenCodePolicy.ps1` checks the same thing first, then the live state of the running
service. The scripts find the CLI at `opencode` on PATH, else
`%LOCALAPPDATA%\Programs\ai.opencode.desktop\opencode-cli.exe`.

Why this is enough — with junctions or copies, nothing depends on "link support" at all, because
the config directory holds **real files**:

```
%USERPROFILE%\.config\opencode\        C:\Users\<you>\.config\opencode
├── opencode.jsonc
├── AGENTS.md
├── cli.json
├── lockdown-manifest.json             SHA-256 of the installed files (written by Setup)
└── plugins\
    └── lock-default-model\
        └── index.ts
```

Things that changed versus Linux because of that layout:

- **The plugin is a directory** (`plugins/lock-default-model/index.ts`) referenced from
  `opencode.jsonc` as `"./plugins/lock-default-model"`. On Linux it was a bare `.ts` file
  discovered on its own. The directory form is explicit, survives copy **and** junction mode, and
  is parsed identically by every client. (A directory without `index.ts` is silently dropped from
  the plugin list — that is why `Test-OpenCodePolicy.ps1` checks the entrypoint exists.)
- **`AGENTS.md` is an ordinary file**, not a symlink.
- **`instructions` lists the absolute `AGENTS.md` path** in addition to discovery. With folder
  redirection (OneDrive / enterprise home on another drive) OpenCode's global-instruction lookup can
  miss the file; the explicit path cannot. `Setup-OpenCodeLockdown.ps1` rewrites that entry in the
  installed `opencode.jsonc` to the real `AGENTS.md` in the detected folder (the repository copy
  keeps a `%USERNAME%` placeholder).

---

## Why desktop and CLI share this configuration

OpenCode's architecture is client/server: Desktop, the TUI, `opencode run` and editors all talk to
a background **server** that owns config, plugins, permissions and tool execution. On Windows:

- Global server config is `%USERPROFILE%\.config\opencode\opencode.jsonc` (or
  `%XDG_CONFIG_HOME%\opencode\opencode.jsonc` when `XDG_CONFIG_HOME` is set). The desktop app's
  own server, the shared background service, and `opencode --standalone` all discover that same
  directory. `%APPDATA%\opencode` is ignored by 2.6.4.
- `cli.json` (TUI look and feel) lives next to it; Desktop ignores it. That is why `cli.json` there
  only contains harmless terminal settings (`terminal.copy`, `session.permissions: prompt`).
- The desktop app also loads plugins from that folder's `plugins`, so the allowlist plugin runs
  in the app's server too.

So there is **no separate desktop configuration to maintain**. Desktop-only pitfalls to know:

- **Confirm the server.** Desktop can connect to a *remote* server. A remote server reads its own
  machine's config, so this lockdown does not apply to it. Use the local server (default) for
  locked work.
- **Plugin code runs in the server, not the GUI.** If a future release changes plugin hooks, both
  clients break at once — that is what `Test-OpenCodePolicy.ps1` is for.
- **Desktop is 64-bit Electron**; Windows-on-ARM runs it emulated but it works.

CLI-only notes:

- Package managers are not supported on Windows; install the standalone `opencode` binary and put
  it on `PATH`. The Desktop app also ships `opencode-cli.exe` in
  `%LOCALAPPDATA%\Programs\ai.opencode.desktop`; the scripts use it when `opencode` is not on PATH.
- Use **Windows Terminal** (`wt.exe`). The legacy conhost console does not render the TUI correctly.
- The server is a background process: after changing config *files*, no restart is needed
  (config is watched), but after a plugin **API** change, restart it once:
  `opencode service restart` (or `& "$env:LOCALAPPDATA\Programs\ai.opencode.desktop\opencode-cli.exe" service restart`).
- If the CLI was installed before this lockdown, its shared service may already be running with the
  old config. `Setup` and `Test` run a private `--standalone` server (fresh plugin load), and
  `Test` also queries the running service; run `opencode service restart` if the live check fails.
- `opencode models` without a terminal opens the TUI. The scripts capture `--standalone models`
  through a file redirect so it prints the two model ids and exits.

### API key

`DEEPINFRA_API_KEY` is read by the DeepInfra adapter. `Setup-OpenCodeLockdown.ps1` prompts once and
stores it as a **user** environment variable (never echoed, never written to disk by the script):

```powershell
[Environment]::SetEnvironmentVariable('DEEPINFRA_API_KEY', 'sk-di-...', 'User')
```

A GUI-launched Desktop app inherits the user environment, so this covers both clients. Do not put
the key in `opencode.jsonc`; it does not belong there and is not a supported field.

---

## What is enforced (same three layers as Linux)

1. `policies`: `provider.use` denied for everything except `deepinfra`.
2. `agents`: `build`, `plan`, `general`, `explore`, `title`, `summary`, `compaction` pinned to
   `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214`; root `model` sets the same default.
3. `plugins/lock-default-model`: trims the model catalog to the two allowed models, so any other
   model (including one requested on the command line or in a subagent) is rejected as unavailable.
   On 2.6.4 the catalog filter is the step that takes effect; the default model comes from the
   root `model` field and the agent pins from `agents`.

Windows additions (also fine to adopt on Linux):

- `build` denies `subagent` launches. A session started by clicking in Desktop uses `build`; it
  can no longer fan work out without an explicit switch to another agent.
- `Test-OpenCodePolicy.ps1` also verifies that config keys are *parsed by the server* (not just
  present in the file), which is what catches silent V1-fallback after an update.

---

## Optional: machine-wide (managed) config

If this machine is shared or you want the user account unable to change the policy, OpenCode
honours two higher-precedence sources on Windows:

1. `C:\ProgramData\opencode\opencode.jsonc` — system config, outranks user and project files.
2. `HKLM\SOFTWARE\Policies\opencode` → value `Config` (REG_SZ, JSON) — Group Policy / Intune.

Both need elevation. `Setup-OpenCodeLockdown.ps1 -MachineWide` currently only validates that you are
elevated and then stops; use these manual steps:

```powershell
# Elevated. Tighten ProgramData first, or a user can drop their own opencode.jsonc there.
rmdir /S /Q "C:\ProgramData\opencode"
mkdir "C:\ProgramData\opencode"
icacls "C:\ProgramData\opencode" /setowner "*S-1-5-32-544" /Q
icacls "C:\ProgramData\opencode" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)(F)" /grant:r "*S-1-5-32-544:(OI)(CI)(F)" /grant:r "*S-1-5-32-545:(OI)(CI)(RX)" /Q
Copy-Item .\opencode.jsonc "C:\ProgramData\opencode\opencode.jsonc"
# plugins are copied as real files as well (no junctions under ProgramData)
robocopy .\plugins "C:\ProgramData\opencode\plugins" /E
```

`opencode.jsonc` references the plugin by a path relative to itself, so
`C:\ProgramData\opencode\plugins\lock-default-model\index.ts` is found without edits.

Do not use `{env:...}` or `{file:...}` variables in managed config; users control the environment
those resolve to.

---

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `opencode` opens a GL screen full of garbage | Run it in Windows Terminal, not the legacy console |
| `models` lists more than two | Plugin not loaded or wrong config folder: run `Test-OpenCodePolicy.ps1`; check `plugins` entry and `index.ts` exist under `%USERPROFILE%\.config\opencode\plugins\lock-default-model` |
| Config changes seem ignored | The server reads `%USERPROFILE%\.config\opencode` (or `%XDG_CONFIG_HOME%\opencode`), not `%APPDATA%\opencode`; run `Test-OpenCodePolicy.ps1` |
| `opencode` not found after install | Open a new terminal (PATH is per-process) |
| Skills/commands rejected with `Restricted call: skills` | Install once without the lockdown (see `<repo>/opencode/` notes), or re-run `Setup` from an unrestricted shell |
| Key prompts every run | Set the user env var shown above, then start OpenCode from a new terminal |
| Policy lost right after an OpenCode update | Plugin hook or model ID renamed upstream: `Test-OpenCodePolicy.ps1` names the failing layer |

---

## After an OpenCode update

```powershell
cd <repo>\opencode\windows
powershell.exe -ExecutionPolicy Bypass -File .\Test-OpenCodePolicy.ps1
```

Exit code 0 means the two-model allowlist is still intact. Non-zero prints exactly which layer
drifted (catalog, agent pins, parsed config keys, plugin load) so you can compare against
`plugins/lock-default-model/index.ts` and the current plugin API.
