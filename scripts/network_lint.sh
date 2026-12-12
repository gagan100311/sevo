#!/usr/bin/env bash
# Only OpNetwork may open network connections (PRD: network activity log covers all app traffic).
# Tools/ is covered too: eval and benchmark tools run local models; op-eval's --runtime openai reaches a
# private-address model server only through OpNetwork's gate.
set -euo pipefail
cd "$(dirname "$0")/.."
pattern='(^\s*import\s+(Network|FoundationNetworking)\b)|URLSession|NWConnection|NWListener|CFStreamCreatePairWithSocket|\bsocket\(|URLRequest\('
hits=$(grep -rEn "$pattern" Sources Apps Providers Tools --include='*.swift' --exclude-dir=.build --exclude-dir=.build-xcode --exclude-dir=DerivedData 2>/dev/null | grep -v '^Sources/OpNetwork/' || true)
if [[ -n "$hits" ]]; then
  echo "Network access outside OpNetwork is not allowed:"
  echo "$hits"
  exit 1
fi
# The Windows shell (C#) is UI only: networking goes through the Swift core's OpNetwork.
cs_hits=$(grep -rEn 'HttpClient|WebClient|WebRequest|System\.Net\.Sockets|ClientWebSocket|TcpClient|UdpClient' Apps/OpWin --include='*.cs' --exclude-dir=bin --exclude-dir=obj 2>/dev/null || true)
if [[ -n "$cs_hits" ]]; then
  echo "Network access in the Windows shell is not allowed (use OpNetwork through the bridge):"
  echo "$cs_hits"
  exit 1
fi
# The one Windows exception: WinSparkle (the updater), loaded only by Shell/Updater.cs, which asks the
# core's gate before every check and logs what it did (docs/network-boundary.md).
sparkle_hits=$(grep -rln 'WinSparkle\.dll\|win_sparkle_' Apps/OpWin --include='*.cs' --exclude-dir=bin --exclude-dir=obj 2>/dev/null \
  | grep -v -e '^Apps/OpWin/Shell/Updater\.cs$' -e '^Apps/OpWin/Shell/SelfTest\.cs$' || true)
if [[ -n "$sparkle_hits" ]]; then
  echo "WinSparkle may be used only from Apps/OpWin/Shell/Updater.cs:"
  echo "$sparkle_hits"
  exit 1
fi
echo "network lint: ok"
