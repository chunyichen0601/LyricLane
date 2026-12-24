import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DynLyricsWidgetBundle: WidgetBundle {
    var body: some Widget {
        LyricsLiveActivity()
        CarLyricsWidget()
        CarLyricsInfoWidget()
        CarLyricsAdjustWidget()
    }
}

struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            // 鎖定畫面、通知中心、CarPlay（.small）、Apple Watch 都走這裡
            LyricsActivityView(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.isPlaying ? "music.note" : "pause.fill")
                        .foregroundStyle(.green)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.artist).font(.caption2).lineLimit(1)
                        .foregroundStyle(.white.opacity(0.7))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        Text(context.state.line).font(.headline).lineLimit(2)
                            .contentTransition(.identity)
                        if !context.state.nextLine.isEmpty {
                            Text(context.state.nextLine).font(.caption)
                                .foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                }
            } compactLeading: {
                Image(systemName: context.state.isPlaying ? "music.note" : "pause.fill")
                    .foregroundStyle(.green)
            } compactTrailing: {
                Text(context.isStale ? "已停止" : context.state.line)
                    .font(.caption2).lineLimit(1).frame(maxWidth: 110)
                    .contentTransition(.identity)
            } minimal: {
                Image(systemName: "music.note").foregroundStyle(.green)
            }
        }
        // .small = CarPlay（iOS 26）與 Apple Watch 智慧型堆疊
        .supplementalActivityFamilies([.small, .medium])
    }
}

struct LyricsActivityView: View {
    @Environment(\.activityFamily) private var family
    let state: LyricsActivityAttributes.ContentState
    var isStale = false

    var body: some View {
        // 診斷：記下 iOS 真的叫我們畫了哪一次更新（App 的診斷紀錄會比對）
        let _ = DrawProbe.record(seq: state.seq, at: family == .small ? .carPlay : .other)
        content
            // CarPlay 在換句動畫進行中可能把新舊兩句疊在一起畫（Apple 論壇 thread 804483），
            // 所以完全不要動畫，直接換字
            .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private var content: some View {
        if isStale {
            // App 已經沒在更新（被系統關閉等），不要顯示過期的歌詞
            Label("LyricLane 已停止", systemImage: "pause.circle")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(8)
        } else if family == .small {
            smallView
        } else {
            mediumView
        }
    }

    /// CarPlay 版：跟小工具用同一份排版，三個字級都在 App 的 ⚙️ 調
    private var smallView: some View {
        CarLyricsText(line: state.line, size: state.carFontSize,
                      previous: state.carShowPrev ? state.prevLine : nil, prevSize: state.carPrevFontSize,
                      next: state.carShowNext ? state.nextLine : nil, nextSize: state.carNextFontSize)
            .contentTransition(.identity)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
    }

    private var mediumView: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: state.isPlaying ? "music.note" : "pause.fill").foregroundStyle(.green)
                Text(state.artist.isEmpty ? state.title : "\(state.title) · \(state.artist)").lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.7))

            Text(state.line)
                .font(.title3.bold())
                .lineLimit(2)
                .minimumScaleFactor(0.7)

            if !state.nextLine.isEmpty {
                Text(state.nextLine)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            if state.showProgress { progress }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding()
    }

    @ViewBuilder
    private var progress: some View {
        if state.isPlaying && state.trackStart < state.trackEnd {
            // 系統自己會讓進度條前進，不需要 App 每秒更新
            ProgressView(timerInterval: state.trackStart...state.trackEnd, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .tint(.green)
        } else {
            ProgressView(value: state.pausedProgress).tint(.green)
        }
    }
}
