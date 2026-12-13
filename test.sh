#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$ROOT/build"

xcrun swiftc -O -assert-config Debug -parse-as-library \
  "$ROOT/PoolBarCore.swift" \
  "$ROOT/LocalUsageScanner.swift" \
  "$ROOT/ProviderStatusMonitor.swift" \
  "$ROOT/DirectAuthService.swift" \
  "$ROOT/GatewayUsage.swift" \
  "$ROOT/GatewaySources.swift" \
  "$ROOT/SourceClients.swift" \
  "$ROOT/AgentSkills.swift" \
  "$ROOT/PoolBarStore.swift" \
  "$ROOT/PoolBarCLI.swift" \
  "$ROOT/PoolBarTests.swift" \
  -framework AppKit -framework SwiftUI -framework Security -framework CryptoKit -lsqlite3 \
  -o "$ROOT/build/poolbar-tests"

"$ROOT/build/poolbar-tests"

# Credential store cross-process checks run against a throwaway home, never the real one.
CRED_HOME="$(mktemp -d "${TMPDIR:-/tmp}/poolbar-cred-test.XXXXXX")"
trap 'rm -rf "$CRED_HOME"' EXIT
CFFIXED_USER_HOME="$CRED_HOME" POOLBAR_TEST_CREDENTIAL_HOME="$CRED_HOME" "$ROOT/build/poolbar-tests" --credential-store
CFFIXED_USER_HOME="$CRED_HOME" POOLBAR_TEST_CACHE_HOME="$CRED_HOME" "$ROOT/build/poolbar-tests" --runtime-cache
