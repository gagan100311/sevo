#!/usr/bin/env bash
# Core packages must not import Apple-only frameworks (they are reused on Windows).
set -euo pipefail
cd "$(dirname "$0")/.."
core="Sources/OpCore Sources/OpSafety Sources/OpSkills Sources/OpStorage Sources/OpCompute Sources/OpJournal Sources/OpTools Sources/OpKnowledge Sources/OpRecovery Sources/OpVoice"
pattern='^\s*import\s+(AppKit|UIKit|SwiftUI|Combine|CryptoKit|Network|CoreData|SwiftData|FoundationModels|MLX[A-Za-z]*|EventKit|ApplicationServices|Carbon|os)\b'
hits=$(grep -rEn "$pattern" $core --include='*.swift' || true)
if [[ -n "$hits" ]]; then
  echo "Apple-only import in a core package:"
  echo "$hits"
  exit 1
fi
echo "core portability lint: ok"
