// 模擬測試用的假 WidgetKit
@MainActor
public final class WidgetCenter {
    public static let shared = WidgetCenter()
    public var reloads = 0
    public func reloadAllTimelines() { reloads += 1 }
}
