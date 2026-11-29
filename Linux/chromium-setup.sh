#!/bin/bash
# chromium-setup.sh - install the system-level (HoD) Chromium policy.
#
# Extracted from chromium-launch.sh. Handles only the host-level DoH policy:
# the managed policy file that Chromium reads from /etc/chromium/policies/managed.
# Launch flags / extensions are NOT touched here.
#
# Idempotent: re-running only rewrites the file if it is missing, incomplete,
# or if $ADGUARD_URL differs from the installed template.
#
# ADGUARD_URL: the DoH template. When set it takes precedence; when unset the
# previously installed template is reused, otherwise the built-in default.
# The effective template is persisted as DnsOverHttpsTemplates in the policy.

set -euo pipefail

SYS_POLICY_DIR="/etc/chromium/policies/managed"
SYS_POLICY_FILE="$SYS_POLICY_DIR/adguard_doh.json"

# Default DoH resolver. Overridden by $ADGUARD_URL when set.
DEFAULT_DOH_TEMPLATE="https://family.adguard-dns.com/dns-query"

policy_template() {
  sed -n 's/.*"DnsOverHttpsTemplates"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -1
}

policy_mode() {
  sed -n 's/.*"DnsOverHttpsMode"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -1
}

# Effective DoH template: $ADGUARD_URL wins, else the previously installed
# template already on disk, else the built-in default.
resolve_doh_template() {
  if [ -n "${ADGUARD_URL:-}" ]; then
    printf '%s' "$ADGUARD_URL"
  elif [ -f "$SYS_POLICY_FILE" ] && [ -n "$(policy_template "$SYS_POLICY_FILE")" ]; then
    policy_template "$SYS_POLICY_FILE"
  else
    printf '%s' "$DEFAULT_DOH_TEMPLATE"
  fi
}

do_check() {
  local rc=0
  echo "=== ADGUARD_URL env ==="
  echo "  value   : ${ADGUARD_URL:-<unset>}"
  echo "  effective: $(resolve_doh_template)"
  echo
  echo "=== System DoH policy ==="
  if [ -f "$SYS_POLICY_FILE" ]; then
    local mode tmpl
    mode="$(policy_mode "$SYS_POLICY_FILE")"
    tmpl="$(policy_template "$SYS_POLICY_FILE")"
    echo "  file    : $SYS_POLICY_FILE"
    echo "  mode    : ${mode:-<missing>}"
    echo "  template: ${tmpl:-<missing>}"
    if [ "$mode" != "secure" ] || [ -z "$tmpl" ]; then
      echo "  status  : INCOMPLETE"
      rc=1
    else
      echo "  status  : installed"
    fi
    if [ -n "${ADGUARD_URL:-}" ] && [ "$tmpl" != "$ADGUARD_URL" ]; then
      echo "  note    : installed template differs from ADGUARD_URL (run install to update)"
    fi
  else
    echo "  status  : NOT installed"
    rc=1
  fi
  return $rc
}

do_install() {
  local tmpl
  tmpl="$(resolve_doh_template)"

  if [ -f "$SYS_POLICY_FILE" ] &&
     [ "$(policy_mode "$SYS_POLICY_FILE")" = "secure" ] &&
     [ -n "$(policy_template "$SYS_POLICY_FILE")" ] &&
     [ "$(policy_template "$SYS_POLICY_FILE")" = "$tmpl" ]; then
    echo "[=] System DoH policy already installed and current: $SYS_POLICY_FILE"
    return 0
  fi

  if [ -z "${ADGUARD_URL:-}" ]; then
    # Persist the default so later runs / checks see a stable template.
    export ADGUARD_URL="$tmpl"
    echo "[+] ADGUARD_URL not set; using and persisting default: $ADGUARD_URL"
  fi

  echo "[!] System policy missing/outdated. Authorizing sudo to install strict AdGuard configuration..."
  sudo mkdir -p "$SYS_POLICY_DIR"
  sudo tee "$SYS_POLICY_FILE" >/dev/null <<EOF
{
  "BuiltInDnsClientEnabled": true,
  "DnsOverHttpsMode": "secure",
  "DnsOverHttpsTemplates": "$tmpl"
}
EOF
  echo "[+] System policy applied successfully (template: $tmpl)."
}

case "${1:-install}" in
  --check|check)         do_check ;;
  install|"")            do_install ;;
  -h|--help|help)
    echo "Usage: $(basename "$0") [--check | install]"
    echo "  install (default)  Install /etc/chromium/policies/managed/adguard_doh.json"
    echo "  --check            Verify it; change nothing."
    ;;
  *) echo "ERROR: unknown option '$1'" >&2; exit 1 ;;
esac
