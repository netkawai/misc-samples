# Windows: where each file goes (model lockdown)

Everything lives in **one folder**: the folder the installed OpenCode server actually reads.

On OpenCode 2.6.4 for Windows that is:

```
%USERPROFILE%\.config\opencode          (= C:\Users\<you>\.config\opencode)
%XDG_CONFIG_HOME%\opencode              (only when XDG_CONFIG_HOME is set)
```

`%APPDATA%\opencode` is **not** read by 2.6.4, even though Windows sets `APPDATA`. The installer
asks the installed server for its folder (`opencode --standalone api get /api/config`) and refuses
to install into `%APPDATA%\opencode` on v2.

OpenCode Desktop, the TUI (`opencode`), and the background server all read this same folder, so a
single copy covers every client. Create the subfolders exactly as shown:

```
C:\Users\<you>\.config\opencode\
├── opencode.jsonc                                 <-- from opencode\windows\opencode.jsonc
├── AGENTS.md                                      <-- from opencode\windows\AGENTS.md
├── cli.json                                       <-- from opencode\windows\cli.json
└── plugins\
    └── lock-default-model\
        └── index.ts                               <-- from opencode\windows\plugins\lock-default-model\index.ts
```

| # | Copy this file (in the repo) | To this exact place | Purpose | Required? |
|---|---|---|---|---|
| 1 | `opencode\windows\opencode.jsonc` | `~\.config\opencode\opencode.jsonc` | Default model, DeepInfra-only policy, agent pins, loads the plugin | **yes** |
| 2 | `opencode\windows\plugins\lock-default-model\index.ts` | `~\.config\opencode\plugins\lock-default-model\index.ts` | Trims model list to the 2 models; blocks other models | **yes** |
| 3 | `opencode\windows\AGENTS.md` | `~\.config\opencode\AGENTS.md` | Tells the model the policy (instruction layer) | strongly recommended |
| 4 | `opencode\windows\cli.json` | `~\.config\opencode\cli.json` | Terminal settings (theme, copy-on-select) | optional |

Rules that matter for the two required files:

- **The plugin must be a folder with a file named `index.ts`**, and the folder must be referenced
  in `opencode.jsonc` as `"./plugins/lock-default-model"`. Do not rename `index.ts`; a plugin folder
  without it is silently ignored.
- `opencode.jsonc` must stay valid JSON-with-comments. The `plugins` and `instructions` lines at the
  bottom point at paths *relative to that file* and at `AGENTS.md`.
- `DEEPINFRA_API_KEY` is a user environment variable, never a config field.

---

## Option A — the installer (recommended)

From the repo, normal PowerShell (no admin needed):

```powershell
cd <repo>\opencode\windows
powershell.exe -ExecutionPolicy Bypass -File .\Setup-OpenCodeLockdown.ps1
powershell.exe -ExecutionPolicy Bypass -File .\Test-OpenCodePolicy.ps1
```

The installer:

- finds the `opencode` executable (`opencode` on PATH, else
  `%LOCALAPPDATA%\Programs\ai.opencode.desktop\opencode-cli.exe`),
- asks the installed server which config folder it reads and installs there,
- links the target folder to this repo folder with a **junction** (works for non-admins) when the
  target is missing or empty, or copies the four files when it already has content,
- points the installed `opencode.jsonc` `instructions` entry at the real `AGENTS.md` path,
- writes `lockdown-manifest.json` (SHA-256 of the installed files), and
- validates with a private server: plugin loaded, catalog is exactly the two models, every agent
  on an allowed model. Exit code 1 if validation fails.

Re-run with `-Force` after pulling a model or policy change so the installed copy is overwritten.
A running server reloads config files automatically; after a plugin change run
`opencode service restart` (from the desktop app's `opencode-cli.exe` if `opencode` is not on PATH).

---

## Option B — copy by hand

1. Open Explorer and go to `%USERPROFILE%\.config\opencode` (create `.config\opencode` if missing).
2. Copy `opencode\windows\opencode.jsonc` into it.
3. Copy `opencode\windows\AGENTS.md` into it.
4. Copy `opencode\windows\cli.json` into it.
5. Create `plugins\lock-default-model\` there and copy
   `plugins\lock-default-model\index.ts` into it.
6. Edit the `instructions` entry in the installed `opencode.jsonc` to point at your real
   `C:\Users\<you>\.config\opencode\AGENTS.md`.

Same thing in PowerShell:

```powershell
$src = "<repo>\opencode\windows"
$dst = "$env:USERPROFILE\.config\opencode"
New-Item -ItemType Directory -Force "$dst\plugins\lock-default-model" | Out-Null
Copy-Item "$src\opencode.jsonc"                  "$dst\opencode.jsonc"
Copy-Item "$src\AGENTS.md"                        "$dst\AGENTS.md"
Copy-Item "$src\cli.json"                         "$dst\cli.json"
Copy-Item "$src\plugins\lock-default-model\index.ts" "$dst\plugins\lock-default-model\index.ts"
```

7. Set the key once (new terminals and the Desktop app pick it up):
   ```powershell
   [Environment]::SetEnvironmentVariable('DEEPINFRA_API_KEY', 'sk-di-...', 'User')
   ```

---

## Verify

```powershell
$cli = "$env:LOCALAPPDATA\Programs\ai.opencode.desktop\opencode-cli.exe"
& $cli --standalone models      # must print exactly two lines, both deepinfra/...
powershell.exe -ExecutionPolicy Bypass -File <repo>\opencode\windows\Test-OpenCodePolicy.ps1
```

`Test-OpenCodePolicy.ps1` checks the folder the server reads, the two-model catalog, the agent
pins, the parsed policy keys, the plugin load log, the manifest hashes, and the running service.

If the catalog has more than two models, check in this order:

1. `~\.config\opencode\plugins\lock-default-model\index.ts` exists (exact name, exact folder).
2. `~\.config\opencode\opencode.jsonc` contains `"plugins": ["./plugins/lock-default-model"]`.
3. The server really reads that folder: `& $cli --standalone api get /api/config` lists a
   `document` at `...\.config\opencode\opencode.jsonc`. If it does not, `XDG_CONFIG_HOME` is set
   to another folder or the file was rejected as malformed JSONC.

---

## If you also want path-level locking (admin, optional)

Only if you want the per-user folder to be impossible to bypass, copy the same `opencode.jsonc`
(plus the `plugins` folder, as real files) into the machine-wide location, which outranks the
user folder:

```
C:\ProgramData\opencode\opencode.jsonc
C:\ProgramData\opencode\plugins\lock-default-model\index.ts
```

Tighten `C:\ProgramData\opencode` so normal users can only read it (the `icacls` steps are in
`README.md`). Do not use junctions under `ProgramData`.
