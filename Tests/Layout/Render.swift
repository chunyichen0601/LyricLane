// 把 CarPlay 上的版面畫成一張圖：真正的小工具（三種樣式）和即時動態的歌詞區，配上長短不同的句子。
// 沒有 Mac 也不能每次都開車看，改版面時先看這張圖。執行方式見 Tests/render-layout.sh（需要 macOS）
import AppIntents
import AppKit
import SwiftUI
import WidgetKit

// 真正的按鈕動作只有 iOS 有；畫圖時不會執行，有名字就好
struct RefreshLyricsIntent: AppIntent {
    static var title: LocalizedStringResource = "更新歌詞"
    func perform() async throws -> some IntentResult { .result() }
}
struct ResyncIntent: AppIntent {
    static var title: LocalizedStringResource = "重新同步"
    func perform() async throws -> some IntentResult { .result() }
}
struct PlayPauseIntent: AppIntent {
    static var title: LocalizedStringResource = "播放或暫停"
    var play = false
    init() {}
    init(play: Bool) { self.play = play }
    func perform() async throws -> some IntentResult { .result() }
}
struct NextTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "下一首"
    func perform() async throws -> some IntentResult { .result() }
}
struct AdjustOffsetIntent: AppIntent {
    static var title: LocalizedStringResource = "微調"
    var delta = 0
    init() {}
    init(delta: Int) { self.delta = delta }
    func perform() async throws -> some IntentResult { .result() }
}

struct Sample: Identifiable {
    let id: String
    var previous, line, next: String
    var title = "回家的路", artist = "示範歌手"

    static let all = [
        Sample(id: "一般", previous: "車窗外的燈一盞一盞往後退", line: "這條路再長也會到家", next: "收音機還在輕輕地唱"),
        Sample(id: "很短", previous: "嘿", line: "回家吧", next: "嘿"),
        Sample(id: "六個字", previous: "雨停了", line: "我們慢慢回家", next: "一點也不急"),
        Sample(id: "十一個字", previous: "天還沒有亮", line: "車燈照亮了我們回家的路", next: "剛好照到你的側臉上"),
        Sample(id: "兩段", previous: "街燈一盞一盞 亮了又暗", line: "車燈照亮前方 我們慢慢走", next: "風吹過來 有點涼"),
        Sample(id: "很長", previous: "這一句的上一句也非常非常長，長到兩行都不一定放得下才對",
               line: "這是一句故意寫得很長很長的歌詞，用來看看放不下的時候會不會破圖或是被切掉", next: "下一句同樣也很長，看看會不會把本句擠歪或是跑出框外去"),
        Sample(id: "英文", previous: "Street lights are fading, one by one now", line: "The road is long but I know the way",
               next: "Headlights humming all night long", title: "The Long Way Home", artist: "Sample Band"),
        Sample(id: "長單字", previous: "Hold on a little longer", line: "Unforgettable", next: "Everything along the riverside",
               title: "The Long Way Home", artist: "Sample Band"),
        Sample(id: "很長英文", previous: "We packed the whole night into the trunk and left the map behind",
               line: "And every mile of highway sings a little softer when you fall asleep beside me",
               next: "Tell me when we cross the river", title: "The Long Way Home", artist: "Sample Band"),
        Sample(id: "前奏", previous: "", line: "♪ 回家的路", next: "車窗外的燈一盞一盞往後退"),
    ]

    func entry(_ size: Double = 26, _ prev: Double = 14, _ next: Double = 16, showPrev: Bool = true, lost: Bool = false,
               playing: Bool = true, notice: String? = nil) -> CarLyricsEntry {
        var e = CarLyricsEntry(date: Date(), previous: previous, line: line, next: self.next, title: title, artist: artist, fontSize: size)
        e.prevSize = prev
        e.nextSize = next
        e.showPrev = showPrev
        e.asksToReopen = lost
        e.isPlaying = playing
        e.notice = notice
        return e
    }
}

/// 一列一種句子，一欄一種畫面
struct Sheet: View {
    private static let columns: [(name: String, width: Double)] = [
        ("歌詞", 158), ("歌詞＋歌曲", 158), ("歌詞＋快慢", 158), ("即時動態不見了", 158), ("暫停中、按了沒效果", 158),
        ("不顯示上一句", 158), ("字級 32/18/20", 158), ("字級最大 40/30/32", 158),
        // Apple 設計指南列的 CarPlay 即時動態大小
        ("即時動態 170×78", 170), ("即時動態 240×78", 240), ("即時動態 240×100", 240),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Color.clear.frame(width: 56, height: 1)
                ForEach(Self.columns, id: \.name) { Text($0.name).frame(width: $0.width) }
            }
            ForEach(Sample.all) { s in
                HStack(spacing: 12) {
                    Text(s.id).frame(width: 56, alignment: .leading)
                    CarLyricsView(entry: s.entry(), style: .pure).modifier(Tile())
                    CarLyricsView(entry: s.entry(), style: .info).modifier(Tile())
                    CarLyricsView(entry: s.entry(), style: .adjust).modifier(Tile())
                    CarLyricsView(entry: s.entry(lost: true), style: .info).modifier(Tile())
                    CarLyricsView(entry: s.entry(playing: false, notice: "先到 Spotify 按播放"), style: .info).modifier(Tile())
                    CarLyricsView(entry: s.entry(showPrev: false), style: .pure).modifier(Tile())
                    CarLyricsView(entry: s.entry(32, 18, 20), style: .pure).modifier(Tile())
                    CarLyricsView(entry: s.entry(40, 30, 32), style: .pure).modifier(Tile())
                    activity(s, 170, 78)
                    activity(s, 240, 78)
                    activity(s, 240, 100)
                }
            }
        }
        .font(.system(size: 13, weight: .bold))
        .foregroundStyle(.white)
        .padding(20)
        .background(Color(white: 0.25))
        .environment(\.colorScheme, .dark)
    }

    /// 即時動態的程式只能在 iOS 上編譯，這裡放一樣的排版和邊距（LyricsLiveActivity 的 smallView）
    private func activity(_ s: Sample, _ width: Double, _ height: Double) -> some View {
        CarLyricsText(line: s.line, size: 26, previous: s.previous, next: s.next)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .modifier(Tile(width: width, height: height))
    }
}

/// 一格畫面
struct Tile: ViewModifier {
    var width: Double = 158
    var height: Double = 158

    func body(content: Content) -> some View {
        content
            .frame(width: width, height: height)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

@main
@MainActor
struct Render {
    static func main() throws {
        let renderer = ImageRenderer(content: Sheet())
        renderer.scale = 1.5
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("✗ 畫不出來")
            exit(1)
        }
        let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "layout.png")
        try png.write(to: out)
        print("✓ 畫好了：\(out.path)（\(image.width)×\(image.height)）")
        guard CenterCheck.run() else { exit(1) }
    }
}
