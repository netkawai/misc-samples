# Global agent instructions

<!--
Source of truth: /home/kawai/repos/misc-samples/opencode/AGENTS.md
Symlinked at ~/.config/opencode/AGENTS.md, so every OpenCode project loads it.
This file is an instruction layer only. Enforcement lives in:
  - ~/.config/opencode/opencode.jsonc            (model, policies, agents, permissions)
  - ~/.config/opencode/plugins/lock-default-model.ts (catalog + session model allowlist)
-->

## Model policy (MUST follow)

Only these two models are permitted:

- `deepinfra/deepseek-ai/DeepSeek-V4.1-Flash-1017` (default)
- `deepinfra/Qwen/Qwen3.5-397B-A17B`

`deepinfra` is the only allowed provider. Do not select, suggest, or request any other model or
provider, and do not try to work around the allowlist.

If you observe that the policy is not being enforced — for example the model picker or any tool
lists a model outside the two above, either allowed model is missing, an agent runs on another
model, or the catalog grew again — stop and report it to the user instead of continuing. Say that
the allowlist/config appears to have drifted after an OpenCode update, and point the user to
`opencode.jsonc` and `plugins/lock-default-model.ts` in this repository.

## Subagents

Subagents may run on either allowed model. When launching a subagent, leave the model unset
(inherit) or choose one of the two allowed models. Spawning a subagent requires user approval;
never attempt to bypass or pre-approve that prompt.

## When the user asks about this setup

Explain that enforcement is layered:

1. `policies` (`provider.use`) limit the provider to `deepinfra`.
2. `agents` pin the built-in agents to DeepSeek.
3. `plugins/lock-default-model.ts` trims the catalog to the two models, pins disallowed session
   models back to DeepSeek, and constrains `subagent` model overrides.

This `AGENTS.md` is a guardrail that asks you to notice and report drift; it does not enforce
anything by itself.

## Upgrading OpenCode

OpenCode in this environment is upgraded through **pacman** or **npm**. There is no upgrade wrapper:
after upgrading, run `opencode/check-model-policy.sh` in this repository (or `opencode/check-model-policy.sh --quiet`).
It reports any drift in the model allowlist, agent pins, policy keys, or plugin loading, and exits
non-zero on drift.
