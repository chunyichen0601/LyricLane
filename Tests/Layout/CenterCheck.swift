// 檢查歌詞真的有置中：用各種大小畫出來，量每一行字離正中間多遠。
// 讓系統縮小文字時，上下句曾經偏左 3～7 pt（量的跟畫的不一樣寬），只看版面圖不容易發現
import AppKit
import SwiftUI

@MainActor
enum CenterCheck {
    static func run() -> Bool {
        var images = 0, lines = 0, worst = 0.0, place = ""
        // 「♪」和句尾的「，」字形本來就不對稱，不量
        for s in Sample.all where s.id != "前奏" && s.id != "很長" {
            for (size, prev, next) in [(26.0, 14.0, 16.0), (40.0, 30.0, 32.0)] {
                for width in [138.0, 158.0, 228.0] {
                    for height in stride(from: 58.0, through: 146.0, by: 14.7) {
                        let text = CarLyricsText(line: s.line, size: size, previous: s.previous, prevSize: prev, next: s.next, nextSize: next)
                        images += 1
                        for offset in offsets(text.frame(width: width, height: height)) {
                            lines += 1
                            if abs(offset) > abs(worst) { (worst, place) = (offset, "\(s.id) \(Int(size))pt \(Int(width))×\(height)") }
                        }
                    }
                }
            }
        }
        // 字形左右留白不一樣，差 1.5 pt 以內都正常。每張至少三句，太少代表沒畫出來
        let ok = abs(worst) < 2 && lines >= images * 3
        print(String(format: "\(ok ? "✓" : "✗") 置中：\(images) 張、\(lines) 行，最多偏 %+.1f pt（\(place)）", worst))
        return ok
    }

    /// 每一行字離正中間多遠（pt，負的是偏左）
    private static func offsets(_ view: some View) -> [Double] {
        let scale = 2.0
        let renderer = ImageRenderer(content: view.background(Color.black))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return [] }
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var out: [Double] = [], left = w, right = -1, rows = 0
        for y in 0...h {
            let lit = y < h ? (0..<w).filter { pixels[y * w + $0] > 50 } : []
            if let first = lit.first, let last = lit.last {
                left = min(left, first)
                right = max(right, last)
                rows += 1
            } else {
                // 空白的一列：上面那一行字結束了。太矮的是標點，不算
                if Double(rows) > 5 * scale { out.append(Double(left + right - (w - 1)) / 2 / scale) }
                (left, right, rows) = (w, -1, 0)
            }
        }
        return out
    }
}
