#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
swiftc -swift-version 5 Sources/Journal.swift Tests/JournalTests.swift -o .build/JournalTests
.build/JournalTests
