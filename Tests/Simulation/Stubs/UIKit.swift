// 模擬測試用的假 UIKit：只有 SyncEngine、EnergyMonitor 用到的部分
@_exported import Foundation

@MainActor
public final class UIApplication {
    public enum State { case active, inactive, background }
    public static let shared = UIApplication()
    public var applicationState: State = .background
    public var isProtectedDataAvailable = true
}

@MainActor
public final class UIDevice {
    public enum BatteryState { case unknown, unplugged, charging, full }
    public static let current = UIDevice()
    public var isBatteryMonitoringEnabled = false
    public var batteryLevel: Float = 0.8
    public var batteryState: BatteryState = .unplugged
}
