# OpenCode Configuration and Session Management

## Current Live Configuration (OpenCode v2.4.4)

This repo holds the active global config, symlinked into OpenCode:

| Path | Symlink |
| --- | --- |
| `opencode/opencode.jsonc` | `~/.config/opencode/opencode.jsonc` |
| `opencode/plugins/lock-default-model.ts` | `~/.config/opencode/plugins/lock-default-model.ts` |

**Model policy:**
- Only provider: `deepinfra` (`provider.use` deny-all, then allow `deepinfra`).
- Only models: `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017` (**default**) and `deepinfra/Qwen/Qwen3.5-397B-A17B`. Every other model is removed from the catalog by the plugin.
- Built-in agents (`build`, `plan`, `general`, `explore`, `title`, `summary`, `compaction`) are pinned to `deepseek-ai/DeepSeek-V4.1-Flash-1017`.
- Primary agents can be switched by hand to Qwen; subagents may request **either** allowed model. A `subagent` call with any other model (or none) is rewritten to `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017`.
- Spawning any subagent still prompts (`permissions: subagent * -> ask`), with "allow always" disabled by policy. Code Mode `agent()`/`llm()` are disabled (`experimental.codemode_agents: false`).

**Upgrade-drift check (run after every OpenCode upgrade):**

OpenCode here is upgraded via **pacman** or **npm**, not `opencode upgrade`. After upgrading, run
the check script in this repo:

```bash
opencode/check-model-policy.sh   # exit 0 = intact, 1 = drift
```

`check-model-policy.sh` verifies each item below against a fresh `--standalone` server and exits
non-zero on drift, so it can gate CI or be called from a shell alias.


- [ ] `opencode models` lists **only** the two models. Missing Qwen ⇒ DeepInfra/model catalog drift, plugin/adapter drift. V1-era config keys (`permission`, `enabled_providers`) are re-accepted silently instead of denied.
- [ ] `opencode debug agents` shows all 7 agents (incl. `title`, `summary`, `compaction`) on DeepSeek. An agent on another model ⇒ the `agents` override stopped applying.
- [ ] `opencode debug config` includes `policies` and the `experimental.*` policy actions, with no warnings.
- [ ] `opencode --standalone --print-logs --log-level info models` logs `loading plugin ... lock-default-model.ts` and no plugin error.
- [ ] `opencode --standalone models | wc -l` is exactly `2`. Anything else ⇒ allowlist not enforced.

**Plugin (`plugins/lock-default-model.ts`) behaviour:**
1. `ctx.model.transform` — catalog reduced to the two allowed models; default set to DeepSeek.
2. `ctx.session.hook("experimental.model.resolve")` — any resolved model outside the allowlist is pinned back to DeepSeek.
3. `ctx.tool.hook("execute.before")` — `subagent` calls may specify either allowed model (string or `{ providerID, id }`); anything else is rewritten to the default.

Verification: `opencode --standalone models` lists exactly the two models, and `opencode --standalone debug config` parses cleanly. See [subagent-lockdown-verified.md](file:///home/kawai/repos/misc-samples/opencode/subagent-lockdown-verified.md) for source-level detail.

> Note: the sections below describe the V1 config layout (`opencode.json`, V1 source paths). The current setup uses `opencode.jsonc` with V2 keys (`permissions`, `policies`, `agents`) as shown above.

---

## Will future OpenCode updates break `opencode.jsonc` / `lock-default-model.ts`?

Short answer: the files will keep loading, but **nothing makes them warn**. V2 keeps deprecated keys loadable and silently drops unknown/invalid plugin registrations (they are logged, not surfaced). So a future release can quietly fall back to "all DeepInfra models allowed" with no in-product warning.

### What V2 guarantees (v2.4.4 source)

| Guarantee | Where | Consequence for this setup |
| --- | --- | --- |
| Config parsing uses `onExcessProperty: "ignore"`; V1 fields stay accepted and deprecated | `packages/core/src/config.ts:30`, `https://opencode.ai/config.json` `deprecated` markers | Unknown keys are **ignored silently**; V1 `permission` could be re-read instead of `permissions` |
| Plugin transforms that throw are "logged and leave the previous definition intact" | `build/plugins/server` doc + `packages/core/src/plugin/*` | A failing model transform = unfiltered catalog, not a hard error |
| Shipped plugin/SDK moves keep deprecated aliases "until the next minor" | `~/repos/opencode/AGENTS.md` rule | `experimental.*` names are **not** covered; `experimental.model.resolve` can move without an alias |
| Plugins load asynchronously; server never waits | `~/repos/opencode/AGENTS.md`, v2.2.8 changelog | Early CLI calls may see a partial catalog — plugin may not have applied yet |

### What `AGENTS.md` can and cannot do

`AGENTS.md` (`~/.config/opencode/AGENTS.md` or a project `AGENTS.md`, picked up via `packages/core/src/config/plugin/instruction.ts`) is only a **system-prompt instruction**. It cannot deny a model, change config, or block a provider. It is useful as a *strong instruction* ("never switch model; if the catalog shows more than the two allowed models, stop and tell the user the allowlist plugin failed") — good for making the agent *notice and report* drift, but not enforcement.

Recommended structure:

1. **Enforcement** stays in `opencode.jsonc` + `lock-default-model.ts` (this file).
2. **Notice + report** goes in `~/.config/opencode/AGENTS.md` (loaded globally in every project).
3. **Detection** stays in this checklist — run after each upgrade.

Example `~/.config/opencode/AGENTS.md` addition:

```markdown
## Model policy (MUST follow)
Only `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017` and `deepinfra/Qwen/Qwen3.5-397B-A17B` are permitted.
If the model picker or a tool exposes any other model, or if either allowed model is missing, do not
continue: tell the user that the allowlist plugin or config appears to have drifted after an OpenCode
update, and point them to opencode.jsonc and plugins/lock-default-model.ts.
```

### Why there is no built-in warning

Nothing in V2 emits an "your plugin no longer applies" event. `opencode debug config` lists sources, the server log records `loading plugin` (or an error), and `opencode models` / `opencode debug agents` show the effective result — those are the only observable signals.

## Configuration Files (`opencode.jsonc`)

OpenCode loads configuration from multiple locations in this order:

### Search Order
1. **Environment variable** (`OPENCODE_CONFIG_CONTENT`): Inline JSON config
2. **Custom file** (`OPENCODE_CONFIG` env): Specific file path
3. **Custom directory** (`OPENCODE_CONFIG_DIR` env): Directory containing config files
4. **Project config** (walking up):
   - `opencode.json` or `opencode.jsonc` files
   - `.opencode/` directories
   - Starts from current directory → parent directories → worktree root
5. **Home directory**: `$XDG_CONFIG_HOME/opencode/opencode.json` (typically `~/.config/opencode/`)
6. **Well-known remote config**: From authenticated providers
7. **Global config**: `~/.config/opencode/opencode.json`

### Path Locations
- **Global config**: `~/.config/opencode/opencode.json`
- **Local/project config**: `./opencode.json`, `./opencode.jsonc`, or `./.opencode/opencode.json` in your project
- **Custom directory**: `$OPENCODE_CONFIG_DIR/opencode.json`

### Example Setup
```bash
# Global settings (~/.config/opencode/opencode.jsonc)
{
  "$schema": "https://opencode.ai/config.json",
  "model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017",
  "policies": [
    { "action": "provider.use", "resource": "*", "effect": "deny" },
    { "action": "provider.use", "resource": "deepinfra", "effect": "allow" }
  ]
}

# Project settings (./opencode.json)
{
  "$schema": "https://opencode.ai/config.json",
  "model": "openai/gpt-4o",
  "skills": {
    "paths": [".opencode/skills"]
  }
}
```

## Default Model Selection

OpenCode determines the default AI model using:

1. **Configured model** from `opencode.jsonc`: `"model": "provider/model-id"`
2. **Agent model** configured under `agents.<id>.model`
3. **Fallback to "opencode" provider's** first available model
4. **Latest available model** sorted by release date
5. **Configured model** (if valid but provider disabled)

Key code locations:
- `packages/opencode/src/acp/service.ts:789-813`: `defaultModelFromConfig()`
- `packages/core/src/catalog.ts:252-267`: Catalog's default model selection

## Session Storage

### Database Files
Sessions are stored in SQLite databases:

| Database File | Used When |
|---------------|-----------|
| `opencode-dev.db` | Development/local builds (default) |
| `opencode.db` | Production releases ("latest", "beta", "prod" channels) |
| `opencode-{channel}.db` | Channel-specific (e.g., `opencode-beta.db`) |

**Default location**: `~/.local/share/opencode/`

**Override**: Set `OPENCODE_DB=/path/to/custom.db` environment variable

### Database Schema
Key tables (`packages/core/src/session/sql.ts`):
- `session`: Metadata (ID, title, directory, model, timestamps, archived flag)
- `session_message`: Messages within sessions
- `session_input`: Prompts and inputs
- `session_context_epoch`: Context snapshots
- `todo`: Task lists

## Listing Sessions

### CLI Basic Listing
```bash
# List active sessions (default)
opencode session list

# List with JSON output
opencode session list --format=json

# Limit to N most recent sessions
opencode session list --max-count=10
```

### Include Archived Sessions (Via API)
The CLI doesn't support `--archived` flag directly. Use these methods:

#### 1. HTTP API (if server running)
```bash
# Get all sessions including archived
curl "http://localhost:3000/api/session?archived=true" | jq

# Or using experimental endpoint
curl "http://localhost:3000/experimental/session?archived=true" | jq
```

#### 2. Direct Database Query
```bash
# Find your database
ls ~/.local/share/opencode/opencode*.db

# Query all sessions with SQLite
sqlite3 ~/.local/share/opencode/opencode-dev.db <<EOF
SELECT 
  id, 
  title, 
  datetime(time_created/1000, 'unixepoch') as created,
  datetime(time_updated/1000, 'unixepoch') as updated,
  datetime(time_archived/1000, 'unixepoch') as archived,
  CASE WHEN time_archived IS NULL THEN 'active' ELSE 'archived' END as status
FROM session 
ORDER BY time_updated DESC;
EOF
```

#### 3. Programmatic SDK Usage
```typescript
// list-sessions.ts
import { OpencodeClient } from "@opencode-ai/core";

async function listAllSessions() {
  const sdk = OpencodeClient.create({ baseURL: "http://localhost:3000" });
  
  // Active sessions only
  const active = await sdk.session.list({ archived: false });
  console.log("Active:", active.data?.length || 0);
  
  // Archived sessions only
  const archived = await sdk.session.list({ archived: true });
  console.log("Archived:", archived.data?.length || 0);
}

listAllSessions().catch(console.error);
```

### Archive Status Field
Sessions have a `time_archived` timestamp field:
- `null` or `undefined`: Active session
- Set to timestamp: Archived session
- Archived sessions excluded by default from listings

## Key Source Files

| File | Purpose |
|------|---------|
| `packages/opencode/src/config/config.ts` | Configuration loading logic |
| `packages/opencode/src/config/paths.ts` | Config file search paths |
| `packages/core/src/global.ts` | Path definitions (`~/.config/opencode/`, `~/.local/share/opencode/`) |
| `packages/core/src/database/database.ts` | Database path resolution |
| `packages/core/src/session.ts` | Session listing implementation |
| `packages/core/src/session/sql.ts` | Database schema |
| `packages/opencode/src/cli/cmd/session.ts` | CLI `session list` command |
| `packages/opencode/src/acp/service.ts:789-813` | Default model selection |
| `packages/core/src/catalog.ts:252-267` | Catalog default model logic |

## Tips
1. Multiple `opencode.json`/`opencode.jsonc` files merge with project overriding global
2. Model format: `"provider/model-id"` (e.g., `"deepinfra/Qwen/Qwen3.5-397B-A17B"`)
3. Database persists across restarts - sessions remain until explicitly deleted
4. Archived sessions are hidden from default listings but still in database
5. Use `OPENCODE_DB` env var to specify custom database location
6. Development builds use `opencode-dev.db` by default