// 暫時的實驗：縮小的文字為什麼會偏左、中文能不能照詞換行。找到答案就刪掉
import AppKit
import NaturalLanguage
import SwiftUI

@MainActor
enum Lab {
    typealias Line = (offset: Double, width: Double)

    /// 畫出來，量每一行離正中間多遠、多寬（pt）
    static func ink(_ view: some View, _ w: Double, _ h: Double) -> [Line] {
        let renderer = ImageRenderer(content: view.frame(width: w, height: h).background(Color.black))
        renderer.scale = 2
        guard let image = renderer.cgImage else { return [] }
        let W = image.width, H = image.height
        var px = [UInt8](repeating: 0, count: W * H)
        px.withUnsafeMutableBytes { p in
            let c = CGContext(data: p.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            c?.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
        }
        var out: [Line] = [], lo = W, hi = -1, rows = 0
        for y in 0...H {
            var a = W, b = -1
            if y < H { for x in 0..<W where px[y * W + x] > 70 { a = min(a, x); b = max(b, x) } }
            if b >= 0 { lo = min(lo, a); hi = max(hi, b); rows += 1; continue }
            if rows >= 8 { out.append((offset: (Double(lo + hi) / 2 - Double(W - 1) / 2) / 2, width: Double(hi - lo + 1) / 2)) }
            lo = W; hi = -1; rows = 0
        }
        return out
    }

    static func side(_ kind: String, _ text: String, _ size: Double) -> AnyView {
        func t(_ s: Double) -> Text { Text(text).font(.system(size: s, weight: .semibold, design: .rounded)).foregroundStyle(.white) }
        let floor = min(0.7, 10 / size)
        switch kind {
        case "現在": return AnyView(t(size).lineLimit(2).minimumScaleFactor(floor).multilineTextAlignment(.center))
        case "可壓字距": return AnyView(t(size).lineLimit(2).minimumScaleFactor(floor).allowsTightening(true).multilineTextAlignment(.center))
        case "只准一行": return AnyView(t(size).lineLimit(1).minimumScaleFactor(floor).multilineTextAlignment(.center))
        case "一行可壓字距": return AnyView(t(size).lineLimit(1).minimumScaleFactor(floor).allowsTightening(true).multilineTextAlignment(.center))
        case "下限低一點": return AnyView(t(size).lineLimit(2).minimumScaleFactor(floor * 0.8).multilineTextAlignment(.center))
        default: // 挑字級：不縮小，由大到小挑第一個放得下的
            let sizes = Array(sequence(first: size) { $0 * 0.9 > 10 ? $0 * 0.9 : nil }) + [10]
            return AnyView(ViewThatFits(in: .vertical) {
                ForEach(sizes, id: \.self) { t($0).lineLimit(2) }
                t(10).lineLimit(1)
            }.multilineTextAlignment(.center))
        }
    }

    static func report(_ name: String, _ all: [(what: String, lines: [Line])]) {
        let off = all.flatMap { r in r.lines.map { (r.what, $0.offset) } }.sorted { abs($0.1) > abs($1.1) }
        let bad = all.filter { $0.lines.contains { abs($0.offset) > 1 } }.count
        let width = all.map { $0.lines.map(\.width).reduce(0, +) }.reduce(0, +) / Double(max(all.count, 1))
        print("LAB \(name)：\(all.count) 種，偏超過 1pt 的 \(bad) 種，最多 \(off.first.map { String(format: "%+.1f（%@）", $0.1, $0.0) } ?? "-")，平均字寬 \(String(format: "%.1f", width))")
    }

    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Double(info.phys_footprint) / 1_048_576
    }

    static func words(_ line: String, _ tokenizer: NLTokenizer) -> [String] {
        tokenizer.string = line
        return tokenizer.tokens(for: line.startIndex..<line.endIndex).map { String(line[$0]) }
    }

    static func run() {
        let chinese = ["車燈照亮了我們回家的路", "我們慢慢回家", "昨天晚上下了一場很大的雨", "你說過的話我一直都記得", "收音機還在輕輕地唱", "窗外的月亮今天特別圓", "如果明天不用上班該有多好"]

        // 1. 斷詞：準不準、多快、佔多少記憶體
        let before = footprint(), start = Date()
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.traditionalChinese)
        let first = words(chinese[0], tokenizer), firstMs = Date().timeIntervalSince(start) * 1000
        print("LAB 斷詞：" + ([first] + chinese.dropFirst().map { words($0, tokenizer) }).map { $0.joined(separator: "|") }.joined(separator: "　"))
        let again = Date()
        for i in 0..<390 { _ = words(chinese[i % chinese.count] + String(i), tokenizer) }
        print(String(format: "LAB 斷詞：第一句 %.1f ms，之後 390 句 %.1f ms，記憶體 +%.1f MB", firstMs, Date().timeIntervalSince(again) * 1000, footprint() - before))

        // 2. 系統會不會自己照詞換行：每行幾個字
        func shape(_ v: some View, _ size: Double) -> String {
            ink(v.multilineTextAlignment(.center), 138, 140).map { String(Int(($0.width / size).rounded())) }.joined(separator: "+")
        }
        for size in [23.0, 26.0] {
            for line in chinese {
                let t = Text(line).font(.system(size: size, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                let plain = shape(t, size)
                let typeset = shape(t.typesettingLanguage(Locale.Language(identifier: "zh-Hant")), size)
                let locale = shape(t.environment(\.locale, Locale(identifier: "zh-Hant-TW")), size)
                print("LAB 換行 \(Int(size))pt \(line)：一般 \(plain)，指定繁中排版 \(typeset)，語系繁中 \(locale)")
            }
        }

        // 3. 縮小的文字有沒有置中
        let sides = ["收音機還在輕輕地唱", "車窗外的燈一盞一盞往後退", "天還沒有亮", "剛好照到你的側臉上", "Everything along the riverside", "Tell me when we cross the river", "Hold on a little longer", "Headlights humming all night long"]
        for kind in ["現在", "可壓字距", "只准一行", "一行可壓字距", "下限低一點", "挑字級"] {
            var all: [(what: String, lines: [Line])] = []
            for text in sides { for size in [14.0, 16, 20, 30] { for w in [138.0, 158, 228] { for h in stride(from: 14.0, through: 40, by: 2) {
                all.append((what: "\(text) \(Int(size))pt \(Int(w))×\(Int(h))", lines: ink(side(kind, text, size), w, h)))
            } } } }
            report("上下句 \(kind)", all)
        }
        let mains = ["這條路再長也會到家", "我們慢慢回家", "車燈照亮了我們回家的路", "車燈照亮前方 我們慢慢走", "The road is long but I know the way", "Unforgettable", "And every mile of highway sings a little softer when you fall asleep beside me"]
        for tight in [true, false] {
            var all: [(what: String, lines: [Line])] = []
            for text in mains { for size in [26.0, 40] { for w in [138.0, 158, 228] { for h in stride(from: 32.0, through: 107, by: 5) {
                let wrap = LyricsWrap(text, size: size)
                let v = Text(wrap.text).font(.system(size: wrap.size, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                    .lineLimit(wrap.lines).minimumScaleFactor(min(0.4, 8 / wrap.size)).allowsTightening(tight).multilineTextAlignment(.center)
                all.append((what: "\(text) \(Int(size))pt \(Int(w))×\(Int(h))", lines: ink(v, w, h)))
            } } } }
            report("本句 \(tight ? "可壓字距（現在）" : "不壓字距")", all)
        }
    }
}
