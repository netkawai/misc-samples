# Windows: where each file goes (model lockdown)

Everything lives in **one folder**: `%APPDATA%\opencode`
= `C:\Users\<you>\AppData\Roaming\opencode`

OpenCode Desktop, the TUI (`opencode`), and the background server all read this same folder,
so a single copy covers every client. Create the subfolders exactly as shown.

```
C:\Users\<you>\AppData\Roaming\opencode\          <-- %APPDATA%\opencode
├── opencode.jsonc                                 <-- from opencode\windows\opencode.jsonc
├── AGENTS.md                                      <-- from opencode\windows\AGENTS.md
├── cli.json                                       <-- from opencode\windows\cli.json
└── plugins\
    └── lock-default-model\
        └── index.ts                               <-- from opencode\windows\plugins\lock-default-model\index.ts
```

| # | Copy this file (in the repo) | To this exact place | Purpose | Required? |
|---|---|---|---|---|
| 1 | `opencode\windows\opencode.jsonc` | `%APPDATA%\opencode\opencode.jsonc` | Default model, DeepInfra-only policy, agent pins, loads the plugin | **yes** |
| 2 | `opencode\windows\plugins\lock-default-model\index.ts` | `%APPDATA%\opencode\plugins\lock-default-model\index.ts` | Trims model list to the 2 models; blocks other models | **yes** |
| 3 | `opencode\windows\AGENTS.md` | `%APPDATA%\opencode\AGENTS.md` | Tells the model the policy (instruction layer) | strongly recommended |
| 4 | `opencode\windows\cli.json` | `%APPDATA%\opencode\cli.json` | Terminal settings (theme, copy-on-select) | optional |

Rules that matter for the two required files:

- **The plugin must be a folder with a file named `index.ts`**, and the folder must be referenced
  in `opencode.jsonc` as `"./plugins/lock-default-model"`. Do not rename `index.ts`; a plugin folder
  without it is silently ignored.
- `opencode.jsonc` must stay valid JSON-with-comments. The `plugins` and `instructions` lines at the
  bottom point at paths *relative to that file* and at `AGENTS.md`.

---

## Option A — the installer (recommended)

From the repo, normal PowerShell (no admin needed):

```powershell
cd <repo>\opencode\windows
powershell.exe -ExecutionPolicy Bypass -File .\Setup-OpenCodeLockdown.ps1
powershell.exe -ExecutionPolicy Bypass -File .\Test-OpenCodePolicy.ps1
```

It links `%APPDATA%\opencode` to this repo folder with a **junction** (works for non-admins), or
copies the four files if the folder already has content. Either way it places the files exactly as
in the table above.

---

## Option B — copy by hand

1. Open Explorer and go to `%APPDATA%` (type it in the address bar). Create a folder `opencode`
   if it does not exist.
2. Copy `opencode\windows\opencode.jsonc` into `%APPDATA%\opencode\`.
3. Copy `opencode\windows\AGENTS.md` into `%APPDATA%\opencode\`.
4. Copy `opencode\windows\cli.json` into `%APPDATA%\opencode\`.
5. Create `%APPDATA%\opencode\plugins\lock-default-model\` and copy
   `plugins\lock-default-model\index.ts` into it.

Same thing in PowerShell:

```powershell
$src = "<repo>\opencode\windows"
$dst = "$env:APPDATA\opencode"
New-Item -ItemType Directory -Force "$dst\plugins\lock-default-model" | Out-Null
Copy-Item "$src\opencode.jsonc"                  "$dst\opencode.jsonc"
Copy-Item "$src\AGENTS.md"                        "$dst\AGENTS.md"
Copy-Item "$src\cli.json"                         "$dst\cli.json"
Copy-Item "$src\plugins\lock-default-model\index.ts" "$dst\plugins\lock-default-model\index.ts"
```

6. Set the key once (new terminals and the Desktop app pick it up):
   ```powershell
   [Environment]::SetEnvironmentVariable('DEEPINFRA_API_KEY', 'sk-di-...', 'User')
   ```

---

## Verify

```powershell
opencode --standalone models      # must print exactly two lines, both deepinfra/...
powershell.exe -ExecutionPolicy Bypass -File <repo>\opencode\windows\Test-OpenCodePolicy.ps1
```

If `models` prints more than two models, check in this order:

1. `%APPDATA%\opencode\plugins\lock-default-model\index.ts` exists (exact name, exact folder).
2. `%APPDATA%\opencode\opencode.jsonc` contains `"plugins": ["./plugins/lock-default-model"]`.
3. `XDG_CONFIG_HOME` is **not** set to some other folder (if it is, OpenCode reads `%XDG_CONFIG_HOME%\opencode` instead).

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
