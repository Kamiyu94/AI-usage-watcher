#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/account-tests
swiftc -parse-as-library -target "$(uname -m)-apple-macosx13.0" \
    Sources/AIUsageWatcher/{Models,Services,Views,Windowing}/*.swift \
    Tests/Accounts.swift -o .build/account-tests/Accounts
.build/account-tests/Accounts "$@"
