#!/bin/bash
# 把 CarPlay 上的版面畫成一張圖，並檢查每一行歌詞都有置中（需要 macOS＋Xcode）。CI 會自動畫，在 Actions 那次執行的 Artifacts「layout」下載。
# 用法：Tests/render-layout.sh [輸出.png]
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="$(mktemp -d)/render"
xcrun swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" -target "$(uname -m)-apple-macos15.0" -swift-version 5 \
  -parse-as-library -module-name Layout -o "$BIN" \
  Widget/CarLyricsWidget.swift Shared/CarLyricsText.swift Shared/LyricsWrap.swift \
  Shared/WidgetSchedule.swift Shared/SharedStore.swift Shared/DiagLog.swift \
  Tests/Layout/Render.swift Tests/Layout/CenterCheck.swift
"$BIN" "${1:-layout.png}"
