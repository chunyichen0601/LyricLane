import Foundation

/// 歌詞怎麼斷行（純計算，Tests/Rules 有測）。
/// 系統只會把一行塞滿再換下一行：置中之後很容易剩一個字自己一行，或把詞、英文單字從中間拆開。
struct LyricsWrap {
    /// 加了「這裡不能換行」記號（U+2060，看不見也不佔寬度）的歌詞
    let text: String
    /// 最多幾行
    let lines: Int
    /// 字級。有放不進一行的長單字、長句時，比設定的小
    let size: Double

    /// 小工具扣掉邊距大約這麼寬（pt）。即時動態比較寬，實際放不放得下由系統再調整
    private static let width = 134.0

    init(_ line: String, size wanted: Double) {
        let parts = line.split(whereSeparator: \.isWhitespace)
        // 兩三段短的中文（「車燈照亮前方 我們慢慢走」）：一段一行，在空格換行
        let phrases = (2...3).contains(parts.count) && parts.allSatisfy { Self.isWide($0.first!) && Self.width(of: $0) <= 7 }
        text = Self.glue(line, whole: phrases)

        if phrases {
            lines = parts.count
        } else {
            // 縮小一點就能少一行的話就少一行；特別長的才用到四行，字才不會跟上下句一樣小
            let total = Self.width(of: line)
            let perLine = (Self.width / min(wanted, 30) * 1.2).rounded(.down)
            lines = max(1, min(Int((total / perLine).rounded(.up)), total > 24 ? 4 : 3))
        }

        // 不能拆的（一整段、一個英文單字）要放得進一行，不然系統會從中間斷開
        let solid = phrases ? parts : line.split { !($0.isASCII && ($0.isLetter || $0 == "'")) }
        size = min(wanted, Self.width / max(1, solid.map { Self.width(of: $0) }.max() ?? 1))
    }

    /// 每段中文的頭三個字、尾三個字不拆開，最後一行才不會只剩一個字。whole = 整段都不拆
    static func glue(_ line: String, whole: Bool = false) -> String {
        line.split(whereSeparator: \.isWhitespace).map { part in
            let c = Array(part)
            return c.indices.reduce(into: "") { out, i in
                out.append(c[i])
                guard i + 1 < c.count, isWide(c[i]), isWide(c[i + 1]) else { return }
                if whole || i < 2 || i + 3 >= c.count { out += "\u{2060}" }
            }
        }.joined(separator: " ")
    }

    /// 大約幾個中文字寬（英文照 SF Rounded 粗體實際畫出來的寬度估）
    private static func width(of text: some StringProtocol) -> Double {
        text.reduce(0) { sum, c in
            if isWide(c) { return sum + 1 }
            switch c {
            case "i", "j", "l", "I", "'", ".", ",", "!", " ": return sum + 0.22
            case "f", "r", "t": return sum + 0.32
            case "m", "w", "M", "W": return sum + 0.7
            default: return sum + (c.isUppercase ? 0.56 : 0.46)
            }
        }
    }

    /// 中日韓文字
    private static func isWide(_ c: Character) -> Bool {
        !c.isWhitespace && c.unicodeScalars.first!.value >= 0x2E80
    }
}
