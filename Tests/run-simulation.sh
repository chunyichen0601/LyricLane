#!/bin/bash
# 編譯並執行同步引擎的模擬測試（需要 macOS＋Xcode；CI 會自動跑）。大約 2 分鐘。
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
SDK=$(xcrun --sdk macosx --show-sdk-path)
FLAGS=(-sdk "$SDK" -target "$(uname -m)-apple-macos15.0" -swift-version 5 -I "$OUT" -L "$OUT")

for m in UIKit WidgetKit ActivityKit; do
  xcrun swiftc "${FLAGS[@]}" -parse-as-library -emit-module -emit-library -static \
    -module-name "$m" -emit-module-path "$OUT/$m.swiftmodule" -o "$OUT/lib${m}Stub.a" "Tests/Simulation/Stubs/$m.swift"
done

xcrun swiftc "${FLAGS[@]}" -parse-as-library -module-name Simulation -o "$OUT/simulation" \
  -Xlinker "$OUT/libUIKitStub.a" -Xlinker "$OUT/libWidgetKitStub.a" -Xlinker "$OUT/libActivityKitStub.a" \
  App/SyncEngine.swift App/LiveActivityManager.swift App/LyricsProvider.swift App/LyricsMatcher.swift \
  App/EnergyPolicy.swift App/EnergyMonitor.swift App/AppSettings.swift \
  Shared/SharedStore.swift Shared/DiagLog.swift Shared/LyricsActivityAttributes.swift \
  Tests/Simulation/Fakes.swift Tests/Simulation/Simulation.swift
"$OUT/simulation"
