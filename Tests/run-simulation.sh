#!/bin/bash
# 編譯並執行同步引擎的模擬測試（需要 macOS＋Xcode；CI 會自動跑）。幾組情境同時跑，大約 1 分鐘。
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
  App/WidgetSync.swift App/WidgetPolicy.swift App/CarAudio.swift App/TripStats.swift App/PlaybackCommand.swift \
  Shared/SharedStore.swift Shared/WidgetSchedule.swift Shared/DrawProbe.swift \
  Shared/DiagLog.swift Shared/LyricsActivityAttributes.swift \
  Tests/Simulation/Fakes.swift Tests/Simulation/Simulation.swift

# 各組用自己的家目錄，快取與設定才不會互相影響
FAILED=0
run() {
  mkdir -p "$OUT/home-$1/Library/Caches"
  CFFIXED_USER_HOME="$OUT/home-$1" "$OUT/simulation" "$1" > "$OUT/$1.log" 2>&1
}
GROUPS_=(lyrics offline sleep widget buttons audio noaudio audiooff)
PIDS=()
for g in "${GROUPS_[@]}"; do run "$g" & PIDS+=($!); done
for p in "${PIDS[@]}"; do wait "$p" || FAILED=1; done
for g in "${GROUPS_[@]}"; do echo "== $g"; cat "$OUT/$g.log"; done
exit $FAILED
