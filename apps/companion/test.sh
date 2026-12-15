#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
swiftc -swift-version 5 Sources/Journal.swift Sources/DayTrace.swift Sources/MemoryQuestion.swift Sources/ActivitySession.swift Sources/WeeklyReview.swift Sources/MacActivity.swift Sources/Nearby.swift Sources/Recall.swift Sources/Delivery.swift Sources/TransferBatch.swift Sources/LongReview.swift Sources/EveningReview.swift Sources/DayReview.swift Sources/HealthReview.swift Sources/WatchInbox.swift Sources/WatchPacket.swift Sources/Transcript.swift Sources/AudioParts.swift Sources/VoiceImport.swift Sources/LocalSpeech.swift Sources/AudioJournal.swift Tests/*.swift -o .build/JournalTests
.build/JournalTests "$@"
