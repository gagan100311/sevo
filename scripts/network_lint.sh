#!/usr/bin/env bash
# Only OpNetwork may open network connections (PRD: network activity log covers all app traffic).
# Tools/ is covered too: eval and benchmark tools run local models and must stay offline.
set -euo pipefail
cd "$(dirname "$0")/.."
pattern='(^\s*import\s+(Network|FoundationNetworking)\b)|URLSession|NWConnection|NWListener|CFStreamCreatePairWithSocket|\bsocket\(|URLRequest\('
hits=$(grep -rEn "$pattern" Sources Apps Providers Tools --include='*.swift' --exclude-dir=.build --exclude-dir=.build-xcode --exclude-dir=DerivedData 2>/dev/null | grep -v '^Sources/OpNetwork/' || true)
if [[ -n "$hits" ]]; then
  echo "Network access outside OpNetwork is not allowed:"
  echo "$hits"
  exit 1
fi
echo "network lint: ok"
