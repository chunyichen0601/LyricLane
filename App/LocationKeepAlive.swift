import CoreLocation
import UIKit

/// 用「低精度定位」讓 App 在背景持續執行，跟導航 App 一樣。
///
/// 為什麼不能只靠無聲音訊：iOS 會擋掉「背景只在播音訊」的 App 更新即時動態
/// （系統日誌：Process is only playing background media so is forbidden to update activity）。
/// 有定位工作階段的 App 才被允許在背景更新即時動態——導航 App 就是這樣做的。
///
/// - 精度設 3 公里：用基地台／Wi-Fi 就夠，不開 GPS，幾乎不耗電
/// - 位置資料直接丟掉，不儲存、不上傳；需要的只是「定位工作階段存在」這件事
/// - 做法參考開源專案 DriveVerse、Lyrics Dash（都是 CarPlay 歌詞 App）
/// - 這種用法上不了 App Store，SideStore 自己裝沒問題
///
/// 「有呼叫 startUpdatingLocation」不等於「定位真的在跑」：權限只有「使用 App 期間」、
/// 又是被 CarPlay 自動化從背景叫起來時，iOS 會默默不給定位。所以要等收到第一筆位置
/// （`isConfirmed`）才算數，在那之前 SyncEngine 會繼續用無聲音訊撐著。
@MainActor
final class LocationKeepAlive: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = LocationKeepAlive()

    private let manager = CLLocationManager()
    private var wanted = false
    /// 已呼叫 startUpdatingLocation（不代表 iOS 真的有給定位）
    private(set) var isUpdating = false
    /// 開始後真的收到過位置 = iOS 確實讓我們在背景跑定位，這時才可以關掉無聲音訊
    private(set) var isConfirmed = false
    private var begunAt = Date.distantPast
    private var startedInBackground = false
    private var warnedUnconfirmed = false

    /// 給設定頁、主畫面提醒用
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined

    override private init() {
        super.init()
        authorization = manager.authorizationStatus
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = 1_000
        // 一定要關：不然停紅燈、塞車時 iOS 會自動暫停定位，App 就跟著被暫停
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .automotiveNavigation
        manager.showsBackgroundLocationIndicator = true
    }

    func start() {
        guard AppSettings.shared.useLocationKeepAlive else { return }
        wanted = true
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization() // 允許後在 delegate 裡開始
        case .denied, .restricted:
            DiagLog.log("定位保活：沒有定位權限，只靠無聲音訊（即時動態在背景可能被系統擋掉）")
        default:
            begin()
        }
    }

    func stop() {
        wanted = false
        guard isUpdating else { return }
        isUpdating = false
        isConfirmed = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        DiagLog.log("定位保活：關閉")
    }

    /// 看門狗（每輪同步、每次回到前景都會叫）
    func ensureRunning() {
        guard wanted else { return }
        guard isUpdating else {
            start() // 應該開著卻沒開（例如權限剛被改回來）
            return
        }
        guard !isConfirmed else { return }
        // 從背景開的一直沒生效：App 到前景時重開一次，之後切到背景也會繼續
        if startedInBackground, UIApplication.shared.applicationState == .active {
            DiagLog.log("定位保活：之前從背景啟動沒有生效，App 在前景了，重新開啟")
            manager.stopUpdatingLocation()
            isUpdating = false
            begin()
            return
        }
        if !warnedUnconfirmed, Date().timeIntervalSince(begunAt) > 20 {
            warnedUnconfirmed = true
            DiagLog.log("⚠️ 定位保活：開了 20 秒還沒收到位置，繼續用無聲音訊撐著（權限 \(Self.describe(manager.authorizationStatus))）")
        }
    }

    private func begin() {
        guard wanted, !isUpdating else { return }
        isUpdating = true
        isConfirmed = false
        warnedUnconfirmed = false
        begunAt = Date()
        startedInBackground = UIApplication.shared.applicationState != .active
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        DiagLog.log("定位保活：開啟（權限 \(Self.describe(manager.authorizationStatus))\(startedInBackground ? "，從背景啟動" : "")）")
        guard manager.authorizationStatus == .authorizedWhenInUse else { return }
        if startedInBackground {
            DiagLog.log("⚠️ 定位權限只有「使用 App 期間」又是從背景啟動，iOS 不會給定位：先用無聲音訊撐著，即時動態可能被擋。請把定位改成「永遠」")
        } else {
            // 「使用 App 期間」只在 App 從前景開始時有效；
            // 「永遠」才能讓 CarPlay 自動化在背景直接啟動。（詢問視窗只能在前景跳）
            manager.requestAlwaysAuthorization()
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        DiagLog.log("定位權限：\(Self.describe(manager.authorizationStatus))")
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            begin()
        case .denied, .restricted:
            if isUpdating {
                isUpdating = false
                isConfirmed = false
                manager.stopUpdatingLocation()
            }
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 位置本身不需要，直接丟掉；只用來確認定位真的在跑
        guard isUpdating, !isConfirmed else { return }
        isConfirmed = true
        DiagLog.log("定位保活：已生效（\(Int(Date().timeIntervalSince(begunAt) * 1000)) ms 後收到第一筆位置）")
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // .locationUnknown 只是暫時沒訊號，不用管。
        // .denied：權限真的被關掉才停；「使用 App 期間」在背景被拒絕時維持現狀，等回到前景再重開
        guard (error as? CLError)?.code == .denied else { return }
        switch manager.authorizationStatus {
        case .denied, .restricted:
            DiagLog.log("定位保活：權限被拒絕")
            isUpdating = false
            isConfirmed = false
        default:
            if !warnedUnconfirmed {
                warnedUnconfirmed = true
                DiagLog.log("⚠️ 定位保活：iOS 拒絕在背景給定位（權限 \(Self.describe(manager.authorizationStatus))），先用無聲音訊撐著")
            }
        }
    }

    static func describe(_ s: CLAuthorizationStatus) -> String {
        switch s {
        case .authorizedAlways: "永遠"
        case .authorizedWhenInUse: "使用 App 期間"
        case .denied: "不允許"
        case .restricted: "受限制"
        case .notDetermined: "尚未詢問"
        @unknown default: "未知"
        }
    }
}
