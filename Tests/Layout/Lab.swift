// 暫時的實驗：上下句縮小時為什麼會偏左、哪一種寫法不會。找到答案就刪掉
import AppKit
import SwiftUI

/// 跟 CarLyricsText 一樣的排版，上下句換不同寫法
struct Trial: View {
    let texts: (String, String, String)
    let sizes: (Double, Double, Double)
    let mode: Int

    var body: some View {
        if mode == 9 {
            CarLyricsText(line: texts.1, size: sizes.0, previous: texts.0, prevSize: sizes.1, next: texts.2, nextSize: sizes.2)
        } else {
            let wrap = LyricsWrap(texts.1, size: sizes.0)
            let main = Text(wrap.text).font(.system(size: wrap.size, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                .lineLimit(wrap.lines).minimumScaleFactor(min(0.4, 8 / wrap.size)).allowsTightening(true)
            VStack(spacing: 3) {
                side(texts.0, sizes.1, 0.45).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                if mode == 5 { Rounded(step: 1) { main }.layoutPriority(1) } else { main.layoutPriority(1) }
                side(texts.2, sizes.2, 0.75).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func side(_ text: String, _ size: Double, _ opacity: Double) -> some View {
        let t = { (s: Double) in
            Text(LyricsWrap.glue(text)).font(.system(size: s, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(opacity))
        }
        let shrink = t(size).lineLimit(2).minimumScaleFactor(min(0.7, 10 / size))
        switch mode {
        case 0: shrink
        case 1, 5: Rounded(step: 1) { shrink }
        case 2: Rounded(step: 0.5) { shrink }
        case 3:
            let steps = Array(sequence(first: size) { $0 * 0.9 > 10 ? $0 * 0.9 : nil }) + [10]
            ViewThatFits(in: .vertical) {
                ForEach(steps, id: \.self) { t($0).lineLimit(2) }
                t(10).lineLimit(1)
            }
        default: Slack { shrink } // 4：量的時候少給 1pt，畫的時候多給 1pt
        }
    }
}

struct Rounded: Layout {
    let step: Double
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { subviews[0].sizeThatFits(whole(proposal)) }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { subviews[0].place(at: b.origin, proposal: whole(proposal)) }
    private func whole(_ p: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: p.width, height: p.height.map { $0.isFinite ? ($0 / step).rounded(.down) * step : $0 })
    }
}

struct Slack: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { subviews[0].sizeThatFits(less(proposal)) }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = subviews[0].sizeThatFits(less(proposal))
        subviews[0].place(at: b.origin, proposal: ProposedViewSize(width: size.width, height: size.height + 1))
    }
    private func less(_ p: ProposedViewSize) -> ProposedViewSize { ProposedViewSize(width: p.width, height: p.height.map { $0.isFinite ? max(0, $0 - 1) : $0 }) }
}

@MainActor
enum Lab {
    /// 一行字：離正中間多遠、多寬、多高（pt）、最亮的地方（分得出是哪一句）
    typealias Line = (offset: Double, width: Double, height: Double, peak: UInt8)

    static func ink(_ view: some View, _ w: Double, _ h: Double, _ scale: Double) -> [Line] {
        let renderer = ImageRenderer(content: view.frame(width: w, height: h).background(Color.black))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return [] }
        let W = image.width, H = image.height
        var px = [UInt8](repeating: 0, count: W * H)
        px.withUnsafeMutableBytes { p in
            let c = CGContext(data: p.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            c?.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
        }
        var out: [Line] = [], lo = W, hi = -1, rows = 0, peak: UInt8 = 0
        for y in 0...H {
            var a = W, b = -1
            if y < H { for x in 0..<W { let v = px[y * W + x]; if v > 50 { a = min(a, x); b = max(b, x); peak = max(peak, v) } } }
            if b >= 0 { lo = min(lo, a); hi = max(hi, b); rows += 1; continue }
            if Double(rows) >= 5 * scale { out.append((offset: (Double(lo + hi) / 2 - Double(W - 1) / 2) / scale, width: Double(hi - lo + 1) / scale, height: Double(rows) / scale, peak: peak)) }
            lo = W; hi = -1; rows = 0; peak = 0
        }
        return out
    }

    static func run() {
        print("LAB \(ProcessInfo.processInfo.operatingSystemVersionString)")
        // 斷詞：每次都重新準備要多久
        let start = Date()
        _ = LyricsWrap.glue("車燈照亮了我們回家的路")
        let first = Date().timeIntervalSince(start) * 1000, again = Date()
        for i in 0..<390 { _ = LyricsWrap.glue("昨天晚上下了第\(i)場很大的雨 你說過的話") }
        print(String(format: "LAB 斷詞：第一句 %.1f ms，之後 390 句（一次刷新）%.1f ms", first, Date().timeIntervalSince(again) * 1000))

        let texts = [
            ("車窗外的燈一盞一盞往後退", "這條路再長也會到家", "收音機還在輕輕地唱"), ("雨停了", "我們慢慢回家", "一點也不急"),
            ("天還沒有亮", "車燈照亮了我們回家的路", "剛好照到你的側臉上"), ("街燈一盞一盞 亮了又暗", "車燈照亮前方 我們慢慢走", "風吹過來 有點涼"),
            ("Street lights are fading, one by one now", "The road is long but I know the way", "Headlights humming all night long"),
            ("Hold on a little longer", "Unforgettable", "Everything along the riverside"),
            ("這一句的上一句也非常非常長長到兩行都不一定放得下才對", "回家吧", "下一句同樣也很長看看會不會把本句擠歪或是跑出框外去"),
            ("We packed the whole night into the trunk", "And every mile of highway sings a little softer when you fall asleep beside me", "Tell me when we cross the river"),
        ]
        let fonts: [(Double, Double, Double)] = [(26, 14, 16), (32, 18, 20), (40, 30, 32)]
        let names = [0: "原本", 1: "整數高度", 2: "半點高度", 3: "挑字級", 4: "量少畫多", 5: "整數高度＋本句也是", 9: "正式程式"]
        for mode in [0, 1, 3, 9] {
            let began = Date()
            var side: [(String, Line)] = [], main: [(String, Line)] = [], n = 0
            for t in texts { for s in fonts { for w in [138.0, 158, 228] {
                for h in stride(from: 58.0, through: 146, by: 4.3) { for scale in (n % 2 == 0 ? [2.0] : [3.0]) {
                    n += 1
                    for l in ink(Trial(texts: t, sizes: s, mode: mode), w, h, scale) {
                        let what = "\(l.peak > 215 ? t.1 : l.peak > 150 ? t.2 : t.0) \(Int(s.0))pt \(Int(w))×\(String(format: "%.1f", h)) @\(Int(scale))x"
                        if l.peak > 215 { main.append((what, l)) } else { side.append((what, l)) }
                    }
                } }
            } } }
            for (name, all) in [("上下句", side), ("本句", main)] {
                let worst = all.max { abs($0.1.offset) < abs($1.1.offset) }
                let mean = { (v: [Double]) in v.reduce(0, +) / Double(max(v.count, 1)) }
                print(String(format: "LAB %@ %@：%d 行，偏 >1.5pt %d 行、>2.5pt %d 行，最多 %+.1f，平均寬 %.1f 高 %.2f",
                             names[mode]!, name, all.count, all.filter { abs($0.1.offset) > 1.5 }.count, all.filter { abs($0.1.offset) > 2.5 }.count,
                             worst?.1.offset ?? 0, mean(all.map(\.1.width)), mean(all.map(\.1.height))) + "（\(worst?.0 ?? "-")）")
            }
            print(String(format: "LAB   %d 張，%.0f 秒", n, Date().timeIntervalSince(began)))
        }
    }
}
