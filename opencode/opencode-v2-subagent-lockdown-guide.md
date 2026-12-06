# How to Strictly Lock OpenCode v2 Subagents and Prevent Unexpected Model Usage

In OpenCode v2, **there are two reasons a subagent still spawns or switches models behind your back**: the primary LLM can dynamically pass a `model` override parameter inside its `subagent` tool call (bypassing your `agents` config), and hidden maintenance agents (`title`, `summary`, `compaction`) are missing from your config.

To strictly stop OpenCode v2 from launching subagents without asking—or ever using a non-default model—apply these three fixes to your setup:

---

## 1. Force OpenCode to Ask Before Launching Any Subagent

Add a `permissions` array to your `~/.config/opencode/opencode.jsonc`. Setting the `subagent` action to `"ask"` forces OpenCode to pause and prompt you for approval before spawning `general`, `explore`, or any custom subagent.

You should also explicitly lock the three hidden background maintenance agents (`title`, `summary`, and `compaction`) so they cannot fall back to another model:

```jsonc
{
  "$schema": "https://opencode.ai/config.json",

  // 1. Default model for new sessions
  "model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017",

  // 2. Ask permission before launching ANY subagent (or change "ask" to "deny" to block completely)
  "permissions": [
    { "action": "subagent", "resource": "*", "effect": "ask" }
  ],

  // 3. Only DeepInfra may be used (all other providers are denied)
  "policies": [
    { "action": "provider.use", "resource": "*", "effect": "deny" },
    { "action": "provider.use", "resource": "deepinfra", "effect": "allow" }
  ],

  // 4. Lock ALL visible AND hidden maintenance agents to DeepSeek
  "agents": {
    "build": { "model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017" },
    "plan": { "model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017" },
    "general": { "model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017" },
    "explore": { "model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017" },
    "title": { "model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017" },
    "summary": { "model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017" },
    "compaction": { "model": "deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017" }
  }
}
```

*(Note: Because your `policies` block already denies every provider except `deepinfra`, the `"providers": { "opencode": ... }` block is redundant and can be removed—unless you want to also disable expensive models inside `deepinfra` itself.)*

---

## 2. Strip Dynamic Subagent Model Overrides (Local Plugin)

In OpenCode v2, a primary model can pass a `model` argument when calling the `subagent` tool, overriding the model pinned in `agents.<name>.model` without asking.

To completely strip that override at runtime, create a tiny local plugin at `~/.config/opencode/plugins/strip-subagent-model.ts` (and symlink it in your Git repo alongside `opencode.jsonc`):

```typescript
import { Plugin } from "@opencode/plugin"

export default Plugin.define({
  id: "local.strip-subagent-model",
  async setup(ctx) {
    await ctx.tool.hook("execute.before", (event) => {
      if (event.tool !== "subagent") return
      if (typeof event.input !== "object" || event.input === null || !("model" in event.input)) return

      const { model: _ignored, ...rest } = event.input as Record<string, unknown>
      event.input = rest
    })
  },
})
```

This intercepts every `subagent` tool call before execution and deletes any `model` parameter the AI tries to inject, forcing the child session to strictly use your configured default.

---

## 3. Check for Third-Party Plugins (e.g., `oh-my-opencode`)

If you use a community orchestration plugin (such as `oh-my-opencode`), those plugins often define their own custom subagent IDs (like `oracle`, `librarian`, or `frontend-ui-ux-engineer`) that bypass your `build`/`plan`/`general`/`explore` rules.

* Adding `{ "action": "subagent", "resource": "*", "effect": "ask" }` in Step 1 will catch and block custom plugin subagents too.
* Check `~/.config/opencode/` for any plugin JSON files (like `oh-my-opencode.json`) and override their agent models there if present.
