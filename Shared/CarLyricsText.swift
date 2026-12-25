import SwiftUI

/// 車上看的歌詞排版：上一句（小、淡）、本句（最大）、下一句（小、清楚），全部置中。
/// CarPlay 即時動態、CarPlay 小工具、設定頁的預覽共用這一份，看起來才會一樣。
///
/// - 本句固定在正中間：上下兩塊一樣高，上一句貼著本句的上緣、下一句貼著下緣，換句時本句不會上下跳
/// - 在哪裡換行、最多幾行由 LyricsWrap 決定，不會剩一個字自己一行
/// - 空間先給本句。放不下就縮小，最小約 8 pt，寧可小也不要切掉；剩下的空間夠的話，上一句／下一句會折成兩行
///
/// 不用 .blur：小工具的每個時間點都要預先算圖，模糊濾鏡很吃資源；改用透明度區分層次
struct CarLyricsText: View {
    let line: String
    let size: Double
    /// nil = 不顯示，空間讓給本句。空字串 = 剛好沒有上一句，保留位置
    var previous: String?
    var prevSize: Double = 14
    var next: String?
    var nextSize: Double = 16
    /// 提醒，佔用上一句的位置
    var notice: String?
    /// 提醒是壞消息（按鈕沒效果）：橘色驚嘆號
    var isWarning = false

    var body: some View {
        let wrap = LyricsWrap(line, size: size)
        VStack(spacing: 3) {
            above.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

            Text(wrap.text)
                .font(.system(size: wrap.size, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(wrap.lines)
                .minimumScaleFactor(min(0.4, 8 / wrap.size))
                .allowsTightening(true)
                .layoutPriority(1)

            below.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var above: some View {
        if let notice {
            Label(notice, systemImage: isWarning ? "exclamationmark.triangle.fill" : "arrow.clockwise")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(isWarning ? .orange : Color(red: 0.12, green: 0.84, blue: 0.38))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        } else if let previous {
            side(previous, size: prevSize, opacity: 0.45) // 已經唱過，只是給個上下文
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var below: some View {
        if let next {
            side(next, size: nextSize, opacity: 0.75) // 開車時可以先瞄到要唱什麼
        } else {
            Color.clear
        }
    }

    /// 由大到小挑第一個放得下的字級，最小 10 pt；兩行也放不下才會用「…」省略。
    /// 不要改回「高度不夠就讓系統縮小」：系統量的跟畫的不一樣寬，字會偏左（量過，七八行就有一行歪）
    private func side(_ text: String, size: Double, opacity: Double) -> some View {
        let glued = text.isEmpty ? " " : LyricsWrap.glue(text)
        let sizes = Array(sequence(first: max(size, 10)) { $0 > 11 ? $0 * 0.9 : nil })
        return ViewThatFits(in: .vertical) {
            ForEach(sizes, id: \.self) { size in
                sideText(glued, size: size, opacity: opacity)
                    .lineLimit(2)
                    .minimumScaleFactor(min(1, 10 / size)) // 太寬時的縮小沒有上面的問題
            }
            sideText(glued, size: 10, opacity: opacity).lineLimit(1)
        }
    }

    private func sideText(_ text: String, size: Double, opacity: Double) -> some View {
        Text(text)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(opacity))
    }
}
