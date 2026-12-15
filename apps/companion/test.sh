#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
swiftc -swift-version 5 Sources/Journal.swift Sources/Transcript.swift Sources/AudioParts.swift Sources/VoiceImport.swift Sources/LocalSpeech.swift Sources/AudioJournal.swift Tests/*.swift -o .build/JournalTests
.build/JournalTests "$@"
