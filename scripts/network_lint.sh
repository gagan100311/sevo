#!/usr/bin/env bash
# Only OpNetwork may open network connections (PRD: network activity log covers all app traffic).
set -euo pipefail
cd "$(dirname "$0")/.."
pattern='(^\s*import\s+(Network|FoundationNetworking)\b)|URLSession|NWConnection|NWListener|CFStreamCreatePairWithSocket|\bsocket\(|URLRequest\('
hits=$(grep -rEn "$pattern" Sources Apps Providers --include='*.swift' 2>/dev/null | grep -v '^Sources/OpNetwork/' || true)
if [[ -n "$hits" ]]; then
  echo "Network access outside OpNetwork is not allowed:"
  echo "$hits"
  exit 1
fi
echo "network lint: ok"
