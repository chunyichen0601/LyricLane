#!/bin/bash
# 編譯並執行純計算規則的測試。macOS、Linux 都可以（只需要 swiftc），幾秒鐘
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
swiftc -swift-version 5 \
  App/EnergyPolicy.swift App/SilentAudio.swift App/WidgetPolicy.swift App/CarAudio.swift App/TripStats.swift App/PlaybackCommand.swift \
  Shared/WidgetSchedule.swift Shared/LyricsWrap.swift \
  Tests/Rules/main.swift -o "$OUT/rules"
"$OUT/rules"
