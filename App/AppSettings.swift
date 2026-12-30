import Foundation

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// Spotify Developer Dashboard 的 Client ID
    @Published var clientID: String {
        didSet { UserDefaults.standard.set(clientID, forKey: "clientID") }
    }
    /// 正值 = 歌詞提早出現（毫秒）。預設 0：即時動態、小工具的傳遞延遲已經由
    /// SyncEngine.activityLead／carWidgetLead 補償，這裡再加會變成歌詞偏快。
    @Published var offsetMs: Double {
        didSet { UserDefaults.standard.set(offsetMs, forKey: "offsetMs") }
    }
    /// 已不使用（歌詞一律轉繁體），保留避免舊設定讀取出錯
    @Published var toTraditional: Bool {
        didSet { UserDefaults.standard.set(toTraditional, forKey: "toTraditional") }
    }

    /// CarPlay（即時動態＋小工具）本句字級
    @Published var carFontSize: Double {
        didSet { UserDefaults.standard.set(carFontSize, forKey: "carFontSize") }
    }
    /// CarPlay 上一句字級
    @Published var carPrevFontSize: Double {
        didSet { UserDefaults.standard.set(carPrevFontSize, forKey: "carPrevFontSize") }
    }
    /// CarPlay 下一句字級
    @Published var carNextFontSize: Double {
        didSet { UserDefaults.standard.set(carNextFontSize, forKey: "carNextFontSize") }
    }
    @Published var carShowPrev: Bool {
        didSet { UserDefaults.standard.set(carShowPrev, forKey: "carShowPrev") }
    }
    @Published var carShowNext: Bool {
        didSet { UserDefaults.standard.set(carShowNext, forKey: "carShowNext") }
    }

    /// 優先用 App Remote 直連手機上的 Spotify（最準）
    @Published var useAppRemote: Bool {
        didSet { UserDefaults.standard.set(useAppRemote, forKey: "useAppRemote") }
    }

    /// 打開 App／連上 CarPlay 時是否自動開啟即時動態（動態島、鎖定畫面、CarPlay 即時動態）。
    /// 預設關閉：只用 CarPlay 小工具，不會佔用動態島。
    @Published var autoLiveActivity: Bool {
        didSet { UserDefaults.standard.set(autoLiveActivity, forKey: "autoLiveActivity") }
    }

    /// 省電優先：不管手機燙不燙都用省電模式
    @Published var preferEnergySaving: Bool {
        didSet { UserDefaults.standard.set(preferEnergySaving, forKey: "preferEnergySaving") }
    }

    /// 用低精度定位讓 App 在背景持續執行（即時動態在背景要能更新，必須開著）
    @Published var useLocationKeepAlive: Bool {
        didSet { UserDefaults.standard.set(useLocationKeepAlive, forKey: "useLocationKeepAlive") }
    }

    /// 在車上播放時也開著無聲音訊，換取小工具刷新不計額度（規則見 CarAudioPolicy）
    @Published var carAudio: Bool {
        didSet { UserDefaults.standard.set(carAudio, forKey: "carAudio") }
    }

    private init() {
        let d = UserDefaults.standard
        carAudio = d.object(forKey: "carAudio") as? Bool ?? true
        preferEnergySaving = d.bool(forKey: "preferEnergySaving")
        useLocationKeepAlive = d.object(forKey: "useLocationKeepAlive") as? Bool ?? true
        autoLiveActivity = d.object(forKey: "autoLiveActivity") as? Bool ?? false
        useAppRemote = d.object(forKey: "useAppRemote") as? Bool ?? true
        clientID = d.string(forKey: "clientID") ?? ""
        offsetMs = d.object(forKey: "offsetMs") as? Double ?? 0
        toTraditional = d.object(forKey: "toTraditional") as? Bool ?? true
        carFontSize = d.object(forKey: "carFontSize") as? Double ?? 26
        carPrevFontSize = d.object(forKey: "carPrevFontSize") as? Double ?? 14
        carNextFontSize = d.object(forKey: "carNextFontSize") as? Double ?? 16
        carShowPrev = d.object(forKey: "carShowPrev") as? Bool ?? true
        carShowNext = d.object(forKey: "carShowNext") as? Bool ?? true
    }
}

enum Keychain {
    private static func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dynlyrics",
         kSecAttrAccount as String: key]
    }

    static func set(_ value: String?, for key: String) {
        SecItemDelete(base(key) as CFDictionary)
        guard let value else { return }
        var add = base(key)
        add[kSecValueData as String] = Data(value.utf8)
        // 車上手機常是鎖定狀態，背景也要讀得到
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        var q = base(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
