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
        Sample(id: "中文", previous: "車窗外的燈一盞一盞往後退", line: "這條路再長也會到家", next: "收音機還在輕輕地唱"),
        Sample(id: "短句", previous: "嘿", line: "回家吧", next: "嘿"),
        Sample(id: "英文", previous: "Street lights are fading, one by one now", line: "The road is long but I know the way",
               next: "Headlights humming all night long", title: "The Long Way Home", artist: "Sample Band"),
        Sample(id: "很長", previous: "這一句的上一句也非常非常長，長到兩行都不一定放得下才對",
               line: "這是一句故意寫得很長很長的歌詞，用來看看放不下的時候會不會破圖或是被切掉", next: "下一句同樣也很長，看看會不會把本句擠歪或是跑出框外去"),
        Sample(id: "很長的英文", previous: "We packed the whole night into the trunk and left the map behind",
               line: "And every mile of highway sings a little softer when you fall asleep beside me",
               next: "Tell me when we cross the river", title: "The Long Way Home", artist: "Sample Band"),
        Sample(id: "前奏", previous: "", line: "♪ 回家的路", next: "車窗外的燈一盞一盞往後退"),
    ]

    func entry(size: Double = 26, prev: Double = 14, next nextSize: Double = 16, showPrev: Bool = true, lost: Bool = false) -> CarLyricsEntry {
        var e = CarLyricsEntry(date: Date(), previous: previous, line: line, next: next, title: title, artist: artist, fontSize: size)
        e.prevSize = prev
        e.nextSize = nextSize
        e.showPrev = showPrev
        e.asksToReopen = lost
        return e
    }
}

struct Sheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("歌詞") { CarLyricsView(entry: $0.entry(), style: .pure).modifier(Tile()) }
            row("歌詞＋歌曲") { CarLyricsView(entry: $0.entry(), style: .info).modifier(Tile()) }
            row("歌詞＋快慢") { CarLyricsView(entry: $0.entry(), style: .adjust).modifier(Tile()) }
            row("即時動態不見了") { CarLyricsView(entry: $0.entry(lost: true), style: .info).modifier(Tile()) }
            row("不顯示上一句") { CarLyricsView(entry: $0.entry(showPrev: false), style: .pure).modifier(Tile()) }
            row("字級拉到最大") { CarLyricsView(entry: $0.entry(size: 40, prev: 30, next: 32), style: .pure).modifier(Tile()) }
            row("即時動態") {
                CarLyricsText(line: $0.line, size: 26, previous: $0.previous, next: $0.next)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .modifier(Tile(height: 84))
            }
        }
        .padding(20)
        .background(Color(white: 0.25))
        .environment(\.colorScheme, .dark)
    }

    private func row(_ name: String, @ViewBuilder cell: @escaping (Sample) -> some View) -> some View {
        HStack(spacing: 14) {
            Text(name).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).frame(width: 60, alignment: .leading)
            ForEach(Sample.all) { cell($0) }
        }
    }
}

/// 一格小工具的大小
struct Tile: ViewModifier {
    var height: Double = 158

    func body(content: Content) -> some View {
        content
            .frame(width: 158, height: height)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

@main
@MainActor
struct Render {
    static func main() throws {
        let renderer = ImageRenderer(content: Sheet())
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("✗ 畫不出來")
            exit(1)
        }
        let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "layout.png")
        try png.write(to: out)
        print("✓ 畫好了：\(out.path)（\(image.width)×\(image.height)）")
    }
}
