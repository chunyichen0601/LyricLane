// 模擬測試用的假 ActivityKit：把每次更新記下來，測試再檢查內容與時間
import Foundation

public protocol ActivityAttributes: Codable {
    associatedtype ContentState: Codable, Hashable
}

public enum ActivityState { case active, ended, dismissed, stale, pending }

public struct ActivityContent<State> {
    public var state: State
    public var staleDate: Date?
    public init(state: State, staleDate: Date?) { self.state = state; self.staleDate = staleDate }
}

public struct ActivityUIDismissalPolicy {
    public static let immediate = ActivityUIDismissalPolicy()
}

public struct PushType {}

public struct ActivityAuthorizationInfo {
    public init() {}
    public var areActivitiesEnabled: Bool { true }
    public var frequentPushesEnabled: Bool { true }
}

private var registry: [AnyObject] = []

public final class Activity<Attributes: ActivityAttributes>: @unchecked Sendable {
    public let id = UUID().uuidString
    public private(set) var activityState: ActivityState = .active
    public private(set) var content: ActivityContent<Attributes.ContentState>
    /// 測試用：每次更新的時間與內容
    public private(set) var history: [(at: Date, state: Attributes.ContentState)] = []
    public let activityStateUpdates: AsyncStream<ActivityState>
    private let states: AsyncStream<ActivityState>.Continuation

    private init(_ content: ActivityContent<Attributes.ContentState>) {
        self.content = content
        (activityStateUpdates, states) = AsyncStream.makeStream()
        history.append((Date(), content.state))
        states.yield(.active)
    }

    public static var activities: [Activity<Attributes>] {
        registry.compactMap { $0 as? Activity<Attributes> }.filter { $0.activityState == .active || $0.activityState == .stale }
    }

    public static func request(attributes: Attributes, content: ActivityContent<Attributes.ContentState>,
                               pushType: PushType?) throws -> Activity<Attributes> {
        let a = Activity(content)
        registry.append(a)
        return a
    }

    @MainActor
    public func update(_ content: ActivityContent<Attributes.ContentState>) async {
        self.content = content
        history.append((Date(), content.state))
    }

    /// 測試用：過了 staleDate，iOS 標成過期。文件沒說更新後會不會變回 active，這裡用最壞的情況：不會
    @MainActor
    public func becameStale() {
        activityState = .stale
        states.yield(.stale)
    }

    /// 測試用：使用者滑掉，或系統自己收掉
    @MainActor
    public func dismissedBySystem() {
        activityState = .dismissed
        states.yield(.dismissed)
        states.finish()
    }

    @MainActor
    public func end(_ content: ActivityContent<Attributes.ContentState>?, dismissalPolicy: ActivityUIDismissalPolicy) async {
        activityState = .ended
        states.yield(.ended)
        states.finish()
    }
}
