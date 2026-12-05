import { Model, Plugin, Provider } from "@opencode/plugin"

const ALLOWED_PROVIDER = "deepinfra"
const ALLOWED_MODEL = "deepseek-ai/DeepSeek-V4.1-Flash-1017"

/**
 * Strictly locks OpenCode v2.4.4 to deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017:
 * 1. Strips dynamic `model` overrides from `subagent` tool calls.
 * 2. Removes every other model from the active catalog (blocking `subagent` overrides,
 *    Code Mode `agent()`/`llm()`, `title` small-model fallback, and other DeepInfra models
 *    such as `moonshotai/Kimi-K3.1-Pro`).
 * 3. Pins `experimental.model.resolve` to the allowed default model.
 */
export default Plugin.define({
  id: "local.lock-default-model",
  async setup(ctx) {
    // 1. Strip any dynamic `model` override passed to the `subagent` tool before execution.
    await ctx.tool.hook("execute.before", (event) => {
      if (event.tool !== "subagent") return
      if (typeof event.input !== "object" || event.input === null || !("model" in event.input)) return

      const { model: _ignored, ...rest } = event.input as Record<string, unknown>
      event.input = rest
    })

    // 2. Whitelist only the single allowed model in the runtime catalog.
    await ctx.model.transform((editor) => {
      for (const model of editor.list()) {
        if (model.providerID !== ALLOWED_PROVIDER || model.id !== ALLOWED_MODEL) {
          editor.remove(model.providerID, model.id)
        }
      }
      editor.default.set(ALLOWED_PROVIDER, ALLOWED_MODEL)
    })

    // 3. Force every session model resolution (primary, compaction, title, generate) to the allowed model.
    await ctx.session.hook("experimental.model.resolve", (event) => {
      if (event.model.providerID !== ALLOWED_PROVIDER || event.model.id !== ALLOWED_MODEL) {
        event.model = Model.Ref.make({
          providerID: Provider.ID.make(ALLOWED_PROVIDER),
          id: Model.ID.make(ALLOWED_MODEL),
        })
      }
    })
  },
})
