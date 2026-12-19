# OpenCode v2.4.4 Subagent & Model Lockdown (Source-Verified)

Verified against OpenCode **v2.4.4** source (`~/repos/opencode`) and live `opencode` CLI (`v2.4.4`) on 2026-12-05.
Model pin updated to `DeepSeek-V4.1-Flash-1214` on 2026-12-19; allowlist re-verified on OpenCode v2.6.3 with `check-model-policy.sh`.

---

## 1. Why `moonshotai/Kimi-K3.1-Pro` Was Still Billed

Your previous `opencode.jsonc` had:
- `"policies"` allowing `deepinfra` (and denying all other providers)
- `"providers": { "opencode": { "models": { "Kimi-K3": { "disabled": true }, ... } } }`

However, `opencode models` on v2.4.4 showed **40+ models available under `deepinfra`**, including `deepinfra/moonshotai/Kimi-K3.1-Pro` and `deepinfra/anthropic/claude-fable-5`:
1. **`provider.use` only gates providers, not models inside an allowed provider.** Allowing `deepinfra` enabled every model in DeepInfra's `models.dev` catalog (`packages/core/src/plugin/models-dev.ts:63-70`, `packages/core/src/config/plugin/policy.ts:55-73`).
2. **Your `providers.opencode.models` disable list targeted the wrong provider and wrong model ID.** `Kimi-K3` under `opencode` had no effect on `deepinfra/moonshotai/Kimi-K3.1-Pro`.
3. **No `subagent` permission rule, no hidden maintenance agent locks (`title`, `summary`, `compaction`), and no runtime model-override/catalog lock were active.**

---

## 2. Verification of `~/opencode-v2-subagent-lockdown-guide.md` Against v2.4.4 Source

| Guide Claim / Config | Status in v2.4.4 Source | Exact Source Evidence & Gaps Found |
|---|---|---|
| `"model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214"` | **Accurate** | `ConfigModel.Selection` (`packages/schema/src/config/model.ts:18-38`) splits at the first `/`: `providerID = "deepinfra"`, `model = "deepseek-ai/DeepSeek-V4.1-Flash-1214"`. Applied via `ConfigProviderPlugin` (`packages/core/src/config/plugin/provider.ts:93,100-101`). |
| `"policies"` with `provider.use` `* -> deny`, `deepinfra -> allow` | **Accurate for provider-level, insufficient for model-level** | `ManagedPolicy.match` uses `findLast` (`packages/core/src/managed-policy.ts:30-43`), and `ConfigPolicyPlugin` removes denied providers (`packages/core/src/config/plugin/policy.ts:55-73`). **Gap:** every model inside `deepinfra` (including `moonshotai/Kimi-K3.1-Pro`) remains enabled unless removed/disabled. |
| `"permissions": [{ "action": "subagent", "resource": "*", "effect": "ask" }]` | **Accurate with 2 subtle gaps** | Checked by both `SubagentTool` (`packages/core/src/tool/plugin/subagent.ts:102-109`) and Code Mode `agent()`/`agent.start()` (`packages/core/src/tool/plugin/codemode-agents.ts:211-216`). **Gap A:** `ConfigAgentPlugin` appends global `permissions` *after* built-in agents (`packages/core/src/config/plugin/agent.ts:70-72`), which overwrites `general`/`explore`'s built-in `subagent: deny` (`packages/core/src/plugin/agent.ts:70,91`) with `ask` unless re-denied per agent. **Gap B:** Clicking **"Allow always"** saves `(project_id, "subagent", "<agent>")` in SQLite `permission` (`packages/core/src/permission.ts:244-245,414-420`), turning `ask` into `allow` unless blocked by `experimental.permission.save` policy. |
| Lock `build`, `plan`, `general`, `explore`, `title`, `summary`, `compaction` in `"agents"` | **Accurate** | All 7 are the exact built-in agents in `packages/core/src/plugin/agent.ts:56-116` and `packages/core/src/plugin/plan.ts:28`. `SessionContext.selectTitle` (`packages/core/src/session/context.ts:123-141`) falls back to `Model.small()` (`gpt-luna`, `gemini-flash-lite`, `gemini-flash`, `claude-haiku`) if `agents.title.model` is unset; `SessionCompaction.selectModel` (`packages/core/src/session/compaction.ts:283-304`) checks `agents.compaction.model`. |
| Local plugin at `~/.config/opencode/plugins/strip-subagent-model.ts` importing `Plugin` from `"@opencode/plugin"` | **Valid API, but misses Code Mode & catalog models** | Directory auto-discovery in `PluginSourceDirectory.discover` (`packages/core/src/plugin/source-directory.ts:7-32`) loads `.ts`/`.js` files and symlinks in `~/.config/opencode/plugins/`. `ensurePluginRuntime()` (`packages/plugin/src/runtime.ts:12-38`) maps `@opencode/plugin` to `packages/plugin/src/promise/index.ts`. `adaptToolHook["execute.before"]` (`packages/plugin/src/promise/adapter.ts:272-285`) copies `event.input` back before execution (`packages/core/src/tool.ts:242-245,430-462`). **Note:** Do *not* list a `.ts` file path in `opencode.jsonc`'s `"plugins"` array (`ConfigPluginSource` rejects files with `"configured plugin path must be a directory"`, `packages/core/src/config/plugin/source.ts:155-158`). **Gap:** `execute.before` on `subagent` does *not* intercept Code Mode `agent({ model })` or `llm({ model })` (`packages/core/src/tool/plugin/codemode-agents.ts:218,553`), nor manual/plugin `session.create()` calls. |

---

## 3. Applied Lockdown Configuration

### A. Configuration: `opencode.jsonc`

File: [opencode.jsonc](file:///home/kawai/repos/misc-samples/opencode/opencode.jsonc) (symlinked at `~/.config/opencode/opencode.jsonc`).

Allowed models: **only two** — `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214` (default) and `deepinfra/Qwen/Qwen3.5-397B-A17B`. Everything else is removed from the catalog by the plugin.

Additions beyond the basic guide:
1. **`experimental.permission.save` & `experimental.tool.auto` (`subagent:* -> deny`)** in `policies`:
   - `packages/core/src/managed-policy.ts:53-100` & `packages/core/src/permission.ts:242-266`: disables "Allow always", ignores any saved `subagent` approvals in SQLite, and forces an explicit prompt (`required: true`) every time.
2. **`experimental.codemode_agents: false`**:
   - `packages/schema/src/config/experimental.ts:20-27` & `packages/core/src/tool/plugin/codemode-agents.ts:40`: disables `agent()` and `llm()` inside Code Mode `execute` scripts (which could otherwise make single `llm({ model })` calls without triggering `subagent` permission checks).
3. **Per-agent `subagent: deny` preserved on `general` and `explore`**:
   - Prevents subagents from spawning nested subagents after global `permissions` are appended (`packages/core/src/permission/policy.ts:84-94` uses `findLast`).
4. **Removed redundant `providers.opencode` block**:
   - Denying all providers except `deepinfra` already removes `opencode`.

### B. Local Lockdown Plugin: `plugins/lock-default-model.ts`

File: [lock-default-model.ts](file:///home/kawai/repos/misc-samples/opencode/plugins/lock-default-model.ts) (symlinked at `~/.config/opencode/plugins/lock-default-model.ts`).

Implements three runtime layers using `@opencode/plugin`. The allowlist is the two models `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214` (default) and `deepinfra/Qwen/Qwen3.5-397B-A17B`:
1. **`ctx.model.transform`**: Removes every model from the active catalog except the two allowed models and sets `editor.default.set("deepinfra", "deepseek-ai/DeepSeek-V4.1-Flash-1214")`. Because `SubagentTool.resolveModelRef` (`subagent.ts:254`), `CodeModeAgentsPlugin` (`codemode-agents.ts:218,553`), `SessionContext.selectTitle` (`context.ts:135`), and `SessionRunnerModel.select` (`runner/model.ts:92-106`) all query `models.available()`, no other model (such as `moonshotai/Kimi-K3.1-Pro`) can be resolved or billed.
2. **`ctx.session.hook("experimental.model.resolve")`**: Pins every session model resolution (`primary`, `compaction`, `title`, `generate`) outside the allowlist back to `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214` (`packages/core/src/session/runner/model.ts:117-128`). Either allowed model is left as-is, so a primary agent or subagent can run on Qwen by choice.
3. **`ctx.tool.hook("execute.before")`**: Constrains `subagent` tool calls before `SubagentTool` resolves the override (`packages/core/src/tool/plugin/subagent.ts:126-143`). A requested model may be **either** allowed model (string `"provider/id"` or `{ providerID, id }` object) and is passed through; any other model, or no model, is replaced with `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214`.

---

## 4. Verification Results (OpenCode v2.4.4)

Verified after applying and reloading (`opencode reload` and `opencode --standalone`):

- **`opencode models` / `opencode --standalone models`**:
  - Outputs **only** the two allowed models: `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214` and `deepinfra/Qwen/Qwen3.5-397B-A17B` (down from 40+ DeepInfra models including `moonshotai/Kimi-K3.1-Pro`).
- **`opencode --standalone --print-logs --log-level info models`**:
  - Confirmed plugin loaded cleanly: `msg="loading plugin" id=/home/kawai/.config/opencode/plugins/lock-default-model.ts`. (Note: `opencode plugin list` only lists npm package plugins declared in `plugins`, not auto-discovered local `.ts` files in `~/.config/opencode/plugins/`.)
- **`opencode debug agents`**:
  - All 7 built-in agents (`build`, `compaction`, `explore`, `general`, `plan`, `summary`, `title`) resolve to `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214`.
  - `build` and `plan` end with `{ "action": "subagent", "resource": "*", "effect": "ask" }`.
  - `explore` and `general` end with `{ "action": "subagent", "resource": "*", "effect": "deny" }`.
- **Subagent model override**:
  - A `subagent` call requesting `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214` or `deepinfra/Qwen/Qwen3.5-397B-A17B` is honoured; any other model (or none) is rewritten to `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1214`.
- **`opencode --standalone debug config`**:
  - Confirmed `opencode.jsonc` parses cleanly with zero errors.
