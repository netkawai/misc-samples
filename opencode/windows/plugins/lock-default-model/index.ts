import { Model, Plugin, Provider } from "@opencode/plugin"

const ALLOWED_PROVIDER = "deepinfra"
const ALLOWED_MODELS = new Set([
  "deepseek-ai/DeepSeek-V4.1-Flash-1017",
  "Qwen/Qwen3.5-397B-A17B",
])
const DEFAULT_MODEL = "deepseek-ai/DeepSeek-V4.1-Flash-1017"

/**
 * Windows build of the model allowlist plugin.
 *
 * Same behaviour as ../plugins/lock-default-model.ts, packaged as a directory
 * (`plugins/lock-default-model/index.ts`) instead of a standalone `.ts` file so it can be
 * referenced with a plain relative path from opencode.jsonc. That avoids relying on symlinks or
 * junctions, which Windows only supports with special privileges, and on copying plugin files
 * into %APPDATA% by hand.
 *
 * Locks OpenCode to deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017 (default) plus
 * deepinfra/Qwen/Qwen3.5-397B-A17B, and blocks every other model:
 * 1. Removes every model from the active catalog except the two allowed ones (blocking
 *    `subagent` overrides, Code Mode `agent()`/`llm()`, and other DeepInfra models).
 * 2. Defaults to DeepSeek-V4.1-Flash-1017 and pins any disallowed session model back to it.
 * 3. Constrains `subagent` tool calls: a requested model may be either allowed model, but
 *    anything else (or no model) falls back to the default model. Model IDs are matched
 *    case-sensitively on purpose.
 */
const isAllowed = (providerID: string, id: string) =>
  providerID === ALLOWED_PROVIDER && ALLOWED_MODELS.has(id)

export default Plugin.define({
  id: "local.lock-default-model",
  async setup(ctx) {
    // 1. Whitelist only the allowed models in the runtime catalog.
    await ctx.model.transform((editor) => {
      for (const model of editor.list()) {
        if (!isAllowed(model.providerID, model.id)) {
          editor.remove(model.providerID, model.id)
        }
      }
      editor.default.set(ALLOWED_PROVIDER, DEFAULT_MODEL)
    })

    // 2. Pin any session model resolution outside the allowlist back to the default model.
    await ctx.session.hook("experimental.model.resolve", (event) => {
      if (isAllowed(event.model.providerID, event.model.id)) return
      event.model = Model.Ref.make({
        providerID: Provider.ID.make(ALLOWED_PROVIDER),
        id: Model.ID.make(DEFAULT_MODEL),
      })
    })

    // 3. Let a subagent run on either allowed model; constrain anything else to the default.
    await ctx.tool.hook("execute.before", (event) => {
      if (event.tool !== "subagent") return
      if (typeof event.input !== "object" || event.input === null) return

      const input = event.input as Record<string, unknown>
      const model = input.model
      if (typeof model === "string") {
        const parsed = Model.Ref.parse(model)
        if (isAllowed(parsed.providerID, parsed.id)) return
      }
      if (typeof model === "object" && model !== null) {
        const ref = model as { providerID?: unknown; id?: unknown }
        if (typeof ref.providerID === "string" && typeof ref.id === "string" && isAllowed(ref.providerID, ref.id))
          return
      }

      event.input = { ...input, model: `${ALLOWED_PROVIDER}/${DEFAULT_MODEL}` }
    })
  },
})
