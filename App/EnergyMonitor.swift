import Foundation
import UIKit

/// 盯著手機溫度與低耗電模式，決定現在的省電等級；順便統計 LyricLane 自己用了多少資源。
///
/// 為什麼要統計：無線 CarPlay、無線充電、導航、串流本身都會發熱，光看「手機很燙」分不出是誰造成的。
/// 每分鐘把溫度狀態、LyricLane 的 CPU 用量、網路與更新次數記在同一行，
/// 事後就能對照：燙的時候 LyricLane 到底在不在忙。
@MainActor
final class EnergyMonitor: ObservableObject {
    static let shared = EnergyMonitor()

    @Published private(set) var level: EnergyLevel = .normal
    @Published private(set) var thermal: ProcessInfo.ThermalState = .nominal
    @Published private(set) var lowPowerMode = false

    /// 省電等級改變時通知（SyncEngine 用來立刻停掉或恢復換句）
    var onLevelChange: ((EnergyLevel) -> Void)?

    /// 讀溫度的方法；模擬測試會換掉，才能測「過熱」
    static var readThermalState: () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }

    // 這段期間的次數，每次 summary() 之後歸零
    var networkRequests = 0
    var activityUpdates = 0
    var widgetReloads = 0

    private var lastCriticalAt = Date.distantPast
    private var lastSummaryAt = Date()
    private var lastCPU = EnergyMonitor.cpuSeconds()
    private var observers: [NSObjectProtocol] = []

    private init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let nc = NotificationCenter.default
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    /// 通知來的時候、以及每輪同步都會叫（過熱冷卻時間到了要自己恢復，系統不會再通知一次）
    func refresh() {
        let state = Self.readThermalState()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if state == .critical { lastCriticalAt = Date() }

        if state != thermal {
            DiagLog.log("🌡️ 手機溫度：\(Self.describe(thermal)) → \(Self.describe(state))")
            thermal = state
        }
        if lowPower != lowPowerMode {
            DiagLog.log("低耗電模式：\(lowPower ? "開啟" : "關閉")")
            lowPowerMode = lowPower
        }

        let next = EnergyLevel.evaluate(
            isCritical: state == .critical,
            isSerious: state == .serious,
            lowPowerMode: lowPower,
            userPrefersSaving: AppSettings.shared.preferEnergySaving,
            secondsSinceCritical: Date().timeIntervalSince(lastCriticalAt)
        )
        guard next != level else { return }
        DiagLog.log("省電等級：\(Self.describe(level)) → \(Self.describe(next))")
        level = next
        onLevelChange?(next)
    }

    /// 這段期間的耗電摘要（每分鐘記一次）
    func summary() -> String {
        let now = Date()
        let cpu = Self.cpuSeconds()
        let seconds = max(1, now.timeIntervalSince(lastSummaryAt))
        let percent = (cpu - lastCPU) / seconds * 100
        defer {
            lastSummaryAt = now
            lastCPU = cpu
            networkRequests = 0
            activityUpdates = 0
            widgetReloads = 0
        }
        let device = UIDevice.current
        let charging = device.batteryState == .charging || device.batteryState == .full
        let battery = device.batteryLevel < 0 ? "未知" : "\(Int((device.batteryLevel * 100).rounded()))%"
        return "耗電：溫度\(Self.describe(thermal))，\(Self.describe(level))，"
            + String(format: "LyricLane CPU %.1f%%，", percent)
            + "\(Int(seconds)) 秒內網路 \(networkRequests) 次、即時動態 \(activityUpdates) 次、小工具 \(widgetReloads) 次，"
            + "電量 \(battery)\(charging ? "（充電中）" : "")"
    }

    /// App 啟動到現在總共用掉的 CPU 時間（不含小工具擴充功能，那是另一個程式）
    nonisolated private static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    static func describe(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: "正常"
        case .fair: "微溫"
        case .serious: "偏燙"
        case .critical: "過熱"
        @unknown default: "未知"
        }
    }

    static func describe(_ l: EnergyLevel) -> String {
        switch l {
        case .normal: "一般模式"
        case .saving: "省電模式"
        case .paused: "過熱暫停"
        }
    }
}
