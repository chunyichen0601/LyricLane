import AppIntents
import SwiftUI
import WidgetKit

// CarPlay 小工具頁（iOS 26）與 iPhone 主畫面的小工具。
// iOS 的 CarPlay 只支援 systemSmall 尺寸，所以這裡把一格空間盡量給歌詞用。
//
// App 把「這首＋接下來幾首」的時間表寫進共用空間，這裡把每一句排成一個 timeline entry，
// 由系統在每句的時間點自動切換，唱完自動接下一首，不需要 App 一直更新。
//
// iOS 會限制 App 要求刷新的次數；使用者按小工具上的按鈕則保證馬上重算，
// 所以在 CarPlay 上點歌詞就會立刻更新（RefreshLyricsIntent）。
//
// 三種樣式各是一個獨立的小工具，在「設定 › CarPlay › 小工具」裡挑：
//   LyricLane 歌詞        純歌詞（上一句／本句／下一句）
//   LyricLane 歌詞＋歌曲  底部顯示歌名、歌手，還有暫停／播放、下一首按鈕
//   LyricLane 歌詞＋快慢  底部有 🐢／🐇 微調按鈕

enum CarLyricsStyle {
    case pure, info, adjust
}

private func makeConfiguration(kind: String, style: CarLyricsStyle,
                               name: LocalizedStringKey, description: LocalizedStringKey) -> some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: CarLyricsProvider(kind: kind)) { entry in
        CarLyricsView(entry: entry, style: style)
            .containerBackground(for: .widget) { Color.black }
    }
    .configurationDisplayName(name)
    .description(description)
    .supportedFamilies([.systemSmall])
    .contentMarginsDisabled()
}

struct CarLyricsWidget: Widget {
    var body: some WidgetConfiguration {
        makeConfiguration(kind: SharedStore.widgetKind, style: .pure,
                          name: "LyricLane 歌詞",
                          description: "純歌詞：上一句、本句、下一句。在 CarPlay 上點歌詞會立刻更新。")
    }
}

struct CarLyricsInfoWidget: Widget {
    var body: some WidgetConfiguration {
        makeConfiguration(kind: SharedStore.widgetKindInfo, style: .info,
                          name: "LyricLane 歌詞＋歌曲",
                          description: "歌詞，底部顯示歌名、歌手，還有暫停和下一首按鈕。")
    }
}

struct CarLyricsAdjustWidget: Widget {
    var body: some WidgetConfiguration {
        makeConfiguration(kind: SharedStore.widgetKindAdjust, style: .adjust,
                          name: "LyricLane 歌詞＋快慢",
                          description: "歌詞，底部有 🐢／🐇 按鈕可以微調歌詞快慢。")
    }
}

// MARK: - Timeline

struct CarLyricsEntry: TimelineEntry {
    var date: Date
    var previous = ""
    var line: String
    var next = ""
    var title = ""
    var artist = ""
    var fontSize: Double
    var prevSize: Double = 14
    var nextSize: Double = 16
    var showPrev = true
    var showNext = true
    var offsetMs = 0
    var isPlaying = true
    /// 即時動態不見了：提醒使用者點一下重開
    var asksToReopen = false
    /// 按了按鈕卻沒效果的原因
    var notice: String?

    init(date: Date, previous: String = "", line: String, next: String = "", title: String = "", artist: String = "",
         fontSize: Double) {
        self.date = date
        self.previous = previous
        self.line = line
        self.next = next
        self.title = title
        self.artist = artist
        self.fontSize = fontSize
    }

    init(_ slot: WidgetSchedule.Slot, _ np: NowPlaying) {
        self.init(date: slot.date, previous: slot.previous, line: slot.line, next: slot.next,
                  title: slot.title, artist: slot.artist, fontSize: np.carFontSize * (slot.isNote ? 0.8 : 1))
        prevSize = np.carPrevFontSize ?? max(11, np.carFontSize * 0.5)
        nextSize = np.carNextFontSize ?? max(12, np.carFontSize * 0.6)
        showPrev = np.carShowPrev ?? true
        showNext = np.carShowNext
        offsetMs = Int((np.offset * 1000).rounded())
        isPlaying = np.isPlaying
        asksToReopen = np.activityLost ?? false
        notice = slot.notice
    }
}

struct CarLyricsProvider: TimelineProvider {
    let kind: String

    func placeholder(in context: Context) -> CarLyricsEntry {
        CarLyricsEntry(date: Date(), previous: "上一句歌詞", line: "♪ LyricLane", next: "下一句歌詞",
                       title: "歌名", artist: "歌手", fontSize: 26)
    }

    func getSnapshot(in context: Context, completion: @escaping (CarLyricsEntry) -> Void) {
        guard let np = SharedStore.load(), let slot = WidgetSchedule(np, now: Date(), limit: 1).slots.first else {
            completion(context.isPreview ? placeholder(in: context) : noData)
            return
        }
        completion(CarLyricsEntry(slot, np))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CarLyricsEntry>) -> Void) {
        let timeline = SharedStore.makeTimeline(kind: kind, note: "\(kind) \(context.family)")
        let entries = timeline.map { t in t.schedule.slots.map { CarLyricsEntry($0, t.data) } } ?? [noData]
        // .never：什麼時候該重算由 App 決定（WidgetPolicy）。以前設「歌結束後重算」，
        // 紀錄裡 83 次只有 1 次準時執行，而且那一刻 App 通常還不知道下一首是什麼
        completion(Timeline(entries: entries, policy: .never))
    }

    private var noData: CarLyricsEntry {
        CarLyricsEntry(date: Date(), line: SharedStore.isAvailable ? "打開 LyricLane" : "請用 SideStore 重新安裝 LyricLane",
                       fontSize: 22)
    }
}

// MARK: - 畫面

struct CarLyricsView: View {
    /// CarPlay 與待機模式會拿掉小工具的背景；手機主畫面上是 true
    @Environment(\.showsWidgetContainerBackground) private var onHomeScreen
    let entry: CarLyricsEntry
    let style: CarLyricsStyle

    var body: some View {
        VStack(spacing: 3) {
            // CarPlay 上點歌詞 = 立刻更新（沒有按鈕的話，點了也不會有反應：LyricLane 沒有 CarPlay 畫面可以開）。
            // 手機主畫面維持「點一下打開 App」，除非即時動態不見了
            if entry.asksToReopen || !onHomeScreen {
                Button(intent: RefreshLyricsIntent()) { lyrics.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            } else {
                lyrics
            }

            switch style {
            case .pure:
                EmptyView()
            case .info:
                infoBar
            case .adjust:
                adjustBar
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 字級與顯示與否都跟即時動態共用 App ⚙️ 的「CarPlay 歌詞」設定
    private var lyrics: some View {
        CarLyricsText(line: entry.line, size: entry.fontSize,
                      previous: entry.showPrev ? entry.previous : nil, prevSize: entry.prevSize,
                      next: entry.showNext ? entry.next : nil, nextSize: entry.nextSize,
                      notice: entry.notice ?? (entry.asksToReopen ? "點一下重開即時動態" : nil), isWarning: entry.notice != nil)
            .invalidatableContent() // 按了按鈕、還沒更新完之前會變淡，知道有按到
    }

    private var infoBar: some View {
        HStack(spacing: 5) {
            // 歌名、歌手各一行：跟右邊的按鈕差不多高，幾乎不佔歌詞的空間
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                if !entry.artist.isEmpty {
                    Text(entry.artist)
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
            control(entry.isPlaying ? "pause.fill" : "play.fill", entry.isPlaying ? "暫停" : "播放",
                    PlayPauseIntent(play: !entry.isPlaying))
            control("forward.end.fill", "下一首", NextTrackIntent(), trailing: 10)
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
        .invalidatableContent() // 等 Spotify 回應的這一兩秒會變淡，知道有按到
    }

    /// 車子會晃，要好按：看起來是 32×28，按得到的範圍往外長到歌詞下緣、隔壁按鈕和小工具的邊緣（版面不變）
    private func control(_ icon: String, _ name: String, _ intent: some AppIntent, trailing: Double = 2.5) -> some View {
        let (top, leading, bottom) = (5.0, 2.5, 10.0)
        return Button(intent: intent) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 28)
                .background(.white.opacity(0.15), in: Capsule())
                .padding(EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .padding(EdgeInsets(top: -top, leading: -leading, bottom: -bottom, trailing: -trailing))
    }

    /// 🐢 延後 / 目前值 / 🐇 提早（按鈕交給主 App 執行，立刻生效）
    private var adjustBar: some View {
        HStack(spacing: 6) {
            Button(intent: AdjustOffsetIntent(delta: -100)) {
                Image(systemName: "tortoise.fill")
                    .frame(maxWidth: .infinity, minHeight: 26)
            }
            Text(entry.offsetMs > 0 ? "+\(entry.offsetMs)" : "\(entry.offsetMs)")
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .fixedSize()
            Button(intent: AdjustOffsetIntent(delta: 100)) {
                Image(systemName: "hare.fill")
                    .frame(maxWidth: .infinity, minHeight: 26)
            }
            Button(intent: ResyncIntent()) {
                Image(systemName: "arrow.clockwise")
                    .frame(maxWidth: .infinity, minHeight: 26)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .padding(.vertical, 2)
        .background(.white.opacity(0.12), in: Capsule())
    }
}
