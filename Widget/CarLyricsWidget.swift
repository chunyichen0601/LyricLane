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
//   LyricLane 歌詞＋歌曲  底部顯示歌名與歌手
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
                          description: "歌詞，底部顯示歌名、歌手和 ↻ 重新同步按鈕。")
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
    /// 即時動態不見了：提醒使用者點一下重開
    var asksToReopen = false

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
        asksToReopen = np.activityLost ?? false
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
        VStack(alignment: .leading, spacing: 3) {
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// 字級與顯示與否都跟即時動態共用 App ⚙️ 的「CarPlay 歌詞」設定
    private var lyrics: some View {
        VStack(alignment: .leading, spacing: 3) {
            if entry.asksToReopen {
                // 佔用上一句的位置，本句不會變小
                Label("點一下重開即時動態", systemImage: "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 0.12, green: 0.84, blue: 0.38))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else if entry.showPrev {
                // 上一句：小、淡（已經唱過，只是給個上下文）
                side(entry.previous, size: entry.prevSize, opacity: 0.45)
            }

            // 本句：清晰、最大；放不下就自動縮小，不截斷
            Text(entry.line)
                .font(.system(size: entry.fontSize, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(3)
                .minimumScaleFactor(0.4)
                .allowsTightening(true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .layoutPriority(1)
                .invalidatableContent() // 按了按鈕、還沒更新完之前會變淡，知道有按到

            // 下一句：比本句小，但清晰好讀（開車時可以先瞄到要唱什麼）
            if entry.showNext {
                side(entry.next, size: entry.nextSize, opacity: 0.75)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // 不用 .blur：小工具的每個時間點都要預先算圖，模糊濾鏡很吃資源，
    // CarPlay 上容易讓系統來不及換句；改用透明度區分層次。
    @ViewBuilder
    private func side(_ text: String, size: Double, opacity: Double) -> some View {
        // 沒有上一句／下一句時也保留位置，本句才不會上下跳動
        Text(text.isEmpty ? " " : text)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(opacity))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var infoBar: some View {
        HStack(spacing: 4) {
            Image(systemName: "music.note")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color(red: 0.12, green: 0.84, blue: 0.38))
            Text(entry.artist.isEmpty ? entry.title : "\(entry.title) · \(entry.artist)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
            // ↻ 重新同步（交給主 App 執行）
            Button(intent: ResyncIntent()) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 24)
                    .background(.white.opacity(0.15), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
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
