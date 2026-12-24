import SwiftUI

/// 車上看的歌詞排版：上一句（小、淡）、本句（最大）、下一句（小、清楚），全部置中。
/// CarPlay 即時動態、CarPlay 小工具、設定頁的預覽共用這一份，看起來才會一樣。
///
/// - 本句固定在正中間：上下兩塊一樣高，上一句貼著本句的上緣、下一句貼著下緣，換句時本句不會上下跳
/// - 空間先給本句。放不下就縮小，最小約 10 pt，寧可小也不要切掉；剩下的空間夠的話，上一句／下一句會折成兩行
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

    var body: some View {
        VStack(spacing: 3) {
            above.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

            Text(line)
                .font(.system(size: size, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(isLong ? 4 : 3)
                .minimumScaleFactor(min(0.4, 10 / size))
                .allowsTightening(true)
                .layoutPriority(1)

            below.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 特別長的句子多給一行，字才不會縮得跟上下句一樣小。寬度用「幾個中文字」估，英文字母約半個
    private var isLong: Bool {
        line.reduce(0.0) { $0 + ($1.isASCII ? 0.55 : 1) } > 30
    }

    @ViewBuilder
    private var above: some View {
        if let notice {
            Label(notice, systemImage: "arrow.clockwise")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(red: 0.12, green: 0.84, blue: 0.38))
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

    private func side(_ text: String, size: Double, opacity: Double) -> some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(opacity))
            .lineLimit(2)
            .minimumScaleFactor(min(0.7, 10 / size))
    }
}
