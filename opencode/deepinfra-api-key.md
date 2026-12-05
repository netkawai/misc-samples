# DeepInfra API key: why `providers.settings.apiKey` does not work

## You can't pass it via `providers.settings.apiKey`

In OpenCode v2 there is no config field that holds a native provider's API key. Two facts from the v2 source:

1. `providers.<id>.settings` is handed straight to the provider SDK as request options. A credential
   string there is rejected by the SDK (that's the "No provider" path), and the JSON-Schema is
   genuinely `additionalProperties: true` — so it accepts any key and passes it downstream, which is
   why Google's suggestion "looks valid" but fails at runtime.
2. Credentials live in the credential store (SQLite), not in config and not in `auth.json` anymore.
   `auth.json` is only a legacy file imported once on first DB open — hand-editing it on a machine
   that already has a DB does nothing.

So there's no API-key line to add to config. The supported non-interactive ways to provide a key are:

## Option A (recommended): environment variable

The native DeepInfra adapter reads `DEEPINFRA_API_KEY` on its own; no `providers` block is needed
(verified: `opencode --standalone models` lists the same two models with no `providers` block, with
one, and even with the variable unset — the key is only needed to make actual requests).

Make sure the variable is exported in the shell that launches OpenCode:

```sh
echo 'export DEEPINFRA_API_KEY="sk-di-..."' >> ~/.zshrc && exec zsh -l
opencode --standalone models
```

For a GUI-launched app that ignores `~/.zshrc`, set it in the launch environment or use Option B.

## Option B: `auth import` (no interactive `auth login`)

v2 ships `auth export` / `auth import`; `import` takes a file or stdin and never prompts. The entry
format is the `auth export` shape:

```json
[
  {
    "id": "cred_deepinfra_manual",
    "integrationID": "deepinfra",
    "label": "API key",
    "active": true,
    "value": { "type": "key", "key": "sk-di-PASTE-YOUR-KEY-HERE" }
  }
]
```

```sh
opencode auth import /path/to/auth.json     # or: opencode auth import < /path/to/auth.json
opencode --standalone models
```

`auth import` skips entries whose `id` already exists, so use a fresh id when re-importing.

## Verify

```sh
opencode --standalone models        # expect exactly the two deepinfra/* models
opencode --standalone debug agents  # all 7 agents on deepseek-ai/DeepSeek-V4.1-Flash-1017
opencode/check-model-policy.sh      # exit 0 = allowlist intact
```
