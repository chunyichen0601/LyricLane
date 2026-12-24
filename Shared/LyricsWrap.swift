import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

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

    init(_ line: String, size wanted: Double, words: Words = LyricsWrap.systemWords) {
        let parts = line.split(whereSeparator: \.isWhitespace)
        // 兩三段短的中文（「車燈照亮前方 我們慢慢走」）：一段一行，在空格換行
        let phrases = (2...3).contains(parts.count) && parts.allSatisfy { Self.isWide($0.first!) && Self.width(of: $0) <= 7 }
        text = Self.glue(line, whole: phrases, words: words)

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

    /// 在不該換行的字中間加記號：同一個詞、「的、了」這些字的前面，還有每段的頭三個字、尾三個字
    /// （最後一行才不會只剩一個字）。whole = 整段都不拆
    static func glue(_ line: String, whole: Bool = false, words: Words = LyricsWrap.systemWords) -> String {
        line.split(whereSeparator: \.isWhitespace).map { part in
            guard part.contains(where: isWide) else { return String(part) } // 英文本來就只在空格換行
            let c = Array(part), inWord = whole ? [] : insideWords(String(part), words)
            return c.indices.reduce(into: "") { out, i in
                out.append(c[i])
                guard i + 1 < c.count, isWide(c[i]), isWide(c[i + 1]) else { return }
                if whole || i < 2 || i + 3 >= c.count || inWord.contains(i) || trailing.contains(c[i + 1]) { out += "\u{2060}" }
            }
        }.joined(separator: " ")
    }

    /// 跟著前一個字、不放在行首的字
    private static let trailing: Set<Character> = Set("的了嗎呢吧啊呀喔哦著過地得們")

    /// 第幾個字跟它的下一個字是同一個詞
    private static func insideWords(_ text: String, _ words: Words) -> Set<Int> {
        words(text).reduce(into: []) { out, word in
            let start = text.distance(from: text.startIndex, to: word.lowerBound)
            let count = text.distance(from: word.lowerBound, to: word.upperBound)
            if (2...4).contains(count) { out.formUnion(start..<(start + count - 1)) }
        }
    }

    /// 斷詞：把一段字切成一個一個詞
    typealias Words = (String) -> [Range<String.Index>]

    /// iPhone 內建的斷詞（車燈|照亮|了|我們|回家|的|路）。只有測試會換成固定的詞；
    /// Linux 沒有這個功能，就只靠上面其他規則
    static func systemWords(_ text: String) -> [Range<String.Index>] {
        #if canImport(NaturalLanguage)
        let japanese = text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
        lock.lock()
        defer { lock.unlock() }
        let tokenizer = japanese ? Self.japanese : Self.chinese
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex)
        #else
        return []
        #endif
    }

    #if canImport(NaturalLanguage)
    // 一直用同一個：每次重新準備的話，小工具刷新一次（約 390 句）要 0.2 秒 CPU，共用不到 0.06 秒。
    // 同一個不能同時給兩個執行緒用，所以要鎖
    private static let lock = NSLock()
    nonisolated(unsafe) private static let chinese = tokenizer(.traditionalChinese)
    nonisolated(unsafe) private static let japanese = tokenizer(.japanese)

    private static func tokenizer(_ language: NLLanguage) -> NLTokenizer {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(language)
        return tokenizer
    }
    #endif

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
