import Foundation

/// 一段靜音的 WAV（8 kHz、單聲道、16-bit、10 秒 ≈ 160 KB），給 KeepAlive 循環播放。
/// 取樣率壓到最低、單聲道：內容全是 0，不需要音質，只要系統認定「有在播放」。
enum SilentAudio {
    static let wav: Data = make(seconds: 10, sampleRate: 8_000)

    static func make(seconds: Int, sampleRate: Int) -> Data {
        let bytesPerSample = 2
        let dataSize = seconds * sampleRate * bytesPerSample
        var d = Data(capacity: 44 + dataSize)

        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }

        d.append(contentsOf: Array("RIFF".utf8))
        u32(36 + dataSize)
        d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16)                             // fmt 區塊長度
        u16(1)                              // PCM
        u16(1)                              // 單聲道
        u32(sampleRate)
        u32(sampleRate * bytesPerSample)    // 每秒位元組
        u16(bytesPerSample)                 // 每個取樣的位元組
        u16(16)                             // 位元深度
        d.append(contentsOf: Array("data".utf8))
        u32(dataSize)
        d.append(Data(count: dataSize))
        return d
    }
}
