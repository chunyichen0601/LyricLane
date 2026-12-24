import AppIntents

/// 在小工具上點歌詞：馬上更新成現在這句；即時動態不見了就順便重開。
///
/// iOS 會限制 App 要求小工具刷新的次數，但「使用者按了小工具上的按鈕」保證會重算、不計次數；
/// 宣告成 LiveActivityIntent，App 在背景也可以開新的即時動態。這兩件事 App 自己都做不到。
struct RefreshLyricsIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "更新歌詞"
    static var description = IntentDescription("更新小工具上的歌詞；即時動態不見了就重開。")
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await AppModel.shared.engine.refreshFromWidget()
        #endif
        return .result()
    }
}
