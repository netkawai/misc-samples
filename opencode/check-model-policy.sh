#!/usr/bin/env bash
# Drift check for the OpenCode model allowlist.
#
# Run this after every `opencode upgrade` (or any OpenCode plugin/config change).
# It verifies that the two-model allowlist is still enforced by opencode.jsonc and
# plugins/lock-default-model.ts. Exit codes: 0 = OK, 1 = drift detected, 2 = setup error.
#
# Usage: ./check-model-policy.sh [--quiet] [--json]
set -uo pipefail

ALLOWED_PROVIDER="deepinfra"
DEFAULT_MODEL="deepseek-ai/DeepSeek-V4.1-Flash-1017"
FALLBACK_MODEL="Qwen/Qwen3.5-397B-A17B"
ALLOWED="${ALLOWED_PROVIDER}/${DEFAULT_MODEL}
${ALLOWED_PROVIDER}/${FALLBACK_MODEL}"
REQUIRED_AGENTS=(build compaction explore general plan summary title)

QUIET=0
JSON=0
for arg in "$@"; do
  case "$arg" in
    --quiet) QUIET=1 ;;
    --json) JSON=1 ;;
    -h | --help)
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

fail=0
checks=()
note() { checks+=("$1"); [ "$JSON" -eq 1 ] || [ "$QUIET" -eq 1 ] || printf '%s\n' "$1"; }
bad() {
  fail=1
  note "FAIL  $1"
  [ -n "${2:-}" ] && [ "$JSON" -eq 0 ] && printf '%s\n' "$2" >&2
  return 0
}

if ! command -v opencode >/dev/null 2>&1; then
  echo "opencode not found in PATH" >&2
  exit 2
fi
VERSION="$(opencode --version 2>/dev/null | awk '{print $NF}' || true)"
[ -n "$VERSION" ] || VERSION="unknown"

# Use a private server so the check sees a fresh, complete plugin load rather than a
# long-running shared server that may predate the upgrade.
OC=(opencode --standalone)

# 1. Catalog must contain exactly the two allowed models.
models="$("${OC[@]}" models 2>/dev/null | sed '/^[[:space:]]*$/d' | LC_ALL=C sort -u)"
if [ "$models" = "$(printf '%s\n' "$ALLOWED" | LC_ALL=C sort -u)" ]; then
  note "ok    catalog lists exactly ${ALLOWED_PROVIDER}/{${DEFAULT_MODEL},${FALLBACK_MODEL}}"
else
  bad "catalog drifted from the two-model allowlist" "$(printf '%s\n' "$ALLOWED" | sed 's/^/      expected: /')
$(printf '%s\n' "${models:-<empty>}" | sed 's/^/         got: /')
      -> plugin/model.transform not applied, or models.dev/provider catalog changed."
fi

# 2. Every built-in agent must resolve to the default model on the allowed provider.
agents_json="$("${OC[@]}" debug agents 2>/dev/null)"
agent_drift="$(
  AGENTS_JSON="$agents_json" python3 - "${REQUIRED_AGENTS[@]}" "$ALLOWED_PROVIDER/$DEFAULT_MODEL" <<'PY'
import json, os, sys
names, expected = sys.argv[1:-1], sys.argv[-1]
try:
    data = json.loads(os.environ.get("AGENTS_JSON", ""))
except Exception:
    print("        <could not parse `opencode debug agents` output>")
    sys.exit(0)
by_id = {a.get("id"): a for a in data if isinstance(a, dict)}
for name in names:
    agent = by_id.get(name)
    if agent is None:
        print(f"        {name}: <missing agent>")
        continue
    model = agent.get("model") or {}
    actual = f"{model.get('providerID')}/{model.get('id')}"
    if actual != expected:
        print(f"        {name}: {actual} (expected {expected})")
PY
)"
if [ -z "$agent_drift" ]; then
  note "ok    all ${#REQUIRED_AGENTS[@]} built-in agents resolve to ${ALLOWED_PROVIDER}/${DEFAULT_MODEL}"
else
  bad "agent model pins drifted" "$agent_drift
      -> config.agents override or agent IDs changed."
fi

# 3. Policies (and the experimental actions they use) must still be present.
config_json="$("${OC[@]}" debug config 2>/dev/null)"
policy_issues=""
for needle in '"provider.use"' '"experimental.permission.save"' '"experimental.tool.auto"'; do
  printf '%s' "$config_json" | grep -qF "$needle" || policy_issues+="        missing ${needle}
"
done
printf '%s' "$config_json" | grep -qF '"codemode_agents": false' || policy_issues+="        missing \"codemode_agents\": false
"
if [ -z "$policy_issues" ]; then
  note "ok    policies and experimental.codemode_agents are still parsed"
else
  bad "config keys stopped being applied (V1 fallback? renamed?)" "$policy_issues      -> check opencode.jsonc against the current schema."
fi

# 4. Plugin must load cleanly (it is logged on stderr, so capture stderr).
log="$("${OC[@]}" --print-logs --log-level info models 2>&1 >/dev/null)"
if printf '%s' "$log" | grep -q "loading plugin.*lock-default-model.ts"; then
  if printf '%s' "$log" | grep -qiE "level=(ERROR|FATAL)|plugin.*(error|failed|invalid)"; then
    bad "lock-default-model.ts loaded but logged an error" \
      "$(printf '%s' "$log" | grep -iE 'level=(ERROR|FATAL)|error|failed|invalid' | head -5 | sed 's/^/        /')"
  else
    note "ok    plugin lock-default-model.ts loads with no errors"
  fi
else
  bad "plugin lock-default-model.ts was not loaded" \
    "not logged by 'opencode --standalone models'; check the symlink in ~/.config/opencode/plugins/."
fi

# 5. JSON output / summary.
if [ "$JSON" -eq 1 ]; then
  python3 - "$VERSION" "$fail" <<'PY'
import json, sys
version, fail = sys.argv[1], sys.argv[2] == "1"
print(json.dumps({"version": version, "drift": fail}, indent=2))
PY
elif [ "$fail" -eq 0 ]; then
  [ "$QUIET" -eq 1 ] || printf '\nOK: model allowlist intact (opencode %s)\n' "$VERSION"
else
  printf '\nDRIFT DETECTED (opencode %s). Re-check opencode.jsonc and plugins/lock-default-model.ts:\n' "$VERSION" >&2
  printf '  - plugin API / hooks rename (e.g. experimental.model.resolve)\n' >&2
  printf '  - config keys renamed or accepted as deprecated V1 fields\n' >&2
  printf '  - model ids removed/renamed in the provider catalog\n' >&2
fi
exit "$fail"
