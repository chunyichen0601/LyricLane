import AppIntents

// 小工具上控制 Spotify 的按鈕。
// 宣告成 LiveActivityIntent，系統會交給「主 App」執行（在背景也可以，App 沒開著會先叫起來）。
// 執行完 iOS 保證馬上重算一次小工具，所以主 App 會等新的狀態存好才返回。

struct PlayPauseIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "播放或暫停"
    static var description = IntentDescription("播放或暫停 Spotify。")
    static var isDiscoverable = false

    /// 按鈕上畫的是 ▶（true）還是 ⏸（false）
    @Parameter(title: "播放")
    var play: Bool

    init() {}

    init(play: Bool) {
        self.play = play
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await AppModel.shared.engine.playPauseFromWidget(play: play)
        #endif
        return .result()
    }
}

struct NextTrackIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "下一首"
    static var description = IntentDescription("Spotify 跳到下一首。")
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await AppModel.shared.engine.nextFromWidget()
        #endif
        return .result()
    }
}
