#!/bin/bash
# Compiles the OpenAI engine and the ChatGPT sign-in with their checks and runs them. No network, no key, no browser.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="$(mktemp -d -t glossbeam-openai-check)"
trap 'rm -rf -- "$out"' EXIT
xcrun swiftc -D OPEN_EDITION -swift-version 5 -o "$out/check" \
  "$root/Mac/AI/Engine.swift" "$root/Mac/AI/OpenAIEngine.swift" "$root/Mac/AI/ChatGPTSignIn.swift" "$root/Mac/AI/ChatGPTAccount.swift" \
  "$root/Shared/Keychain.swift" "$root/Shared/Localization/Localize.swift" "$root/Scripts/qa-openai-engine/main.swift"
"$out/check"
