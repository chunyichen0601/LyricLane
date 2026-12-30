import SwiftUI

/// 教學裡的一個步驟：圓圈數字＋說明
struct GuideStep: View {
    let number: Int
    let text: String

    init(_ number: Int, _ text: String) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.bold())
                .frame(width: 22, height: 22)
                .background(Theme.accent, in: Circle())
                .foregroundStyle(.black)
            Text(text)
        }
    }
}

/// 帶使用者做「每天自動續簽」的捷徑。
///
/// 免費 Apple ID 簽的 App 7 天就失效，SideStore 的捷徑動作「Refresh All Apps」會把 SideStore 自己和 LyricLane 一起續簽。
/// 沒辦法一鍵裝好：iOS 規定自動化只能由使用者自己建立，捷徑也不能由 App 直接加入。
/// 能省的是找路：用 Apple 公開的捷徑網址直接開到「新增捷徑」、直接試跑。
struct AutoRefreshGuide: View {
    private static let name = "續簽 App"
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Text("免費 Apple ID 安裝的 App 7 天後會打不開。設定好之後，手機每天半夜會自動幫 SideStore 和 LyricLane 續簽。只要做一次，大約 3 分鐘。")
                    .font(.subheadline)
            }

            Section {
                GuideStep(1, "點下面的「新增捷徑」，把名稱改成「\(Self.name)」")
                GuideStep(2, "加入動作「設定 VPN」，選「連線」和「LocalDevVPN」")
                GuideStep(3, "加入動作「等待」，改成 10 秒")
                GuideStep(4, "搜尋 SideStore，加入「Refresh All Apps」，點開它，關掉「執行時顯示」")
                Button {
                    UIPasteboard.general.string = Self.name
                    copied = true
                } label: {
                    Label(copied ? "已複製" : "複製捷徑名稱", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                open("新增捷徑", "plus.app", "shortcuts://create-shortcut")
            } header: {
                Label("一、做一個捷徑", systemImage: "square.stack.3d.up.fill")
            } footer: {
                Text("等 10 秒是讓 VPN 先連好。LocalDevVPN 只在手機內部運作，流量不會出去。")
            }

            Section {
                GuideStep(1, "點下面的「執行捷徑」，跳出來的權限都按允許")
                GuideStep(2, "打開 SideStore 的 My Apps：SideStore 和 LyricLane 都顯示剩 7 天，就是成功了")
                open("執行捷徑", "play.fill", "shortcuts://run-shortcut?name=" + Self.encodedName)
                open("打開 SideStore", "arrow.up.forward.app", "sidestore://")
            } header: {
                Label("二、先試一次", systemImage: "checkmark.circle.fill")
            } footer: {
                Text("續簽時 LyricLane 可能會自己關掉，再打開就好。說找不到捷徑的話，檢查名稱是不是「\(Self.name)」（中間有一個空格）。")
            }

            Section {
                GuideStep(1, "打開「捷徑」App，點下方「自動化」，再點右上角 ＋")
                GuideStep(2, "選「特定時間」，時間設凌晨 3:00、每天")
                GuideStep(3, "選「立即執行」，關掉「執行時通知」，點「下一步」")
                GuideStep(4, "選「\(Self.name)」")
                open("打開捷徑 App", "arrow.up.forward.app", "shortcuts://")
            } header: {
                Label("三、設定每天自動執行", systemImage: "moon.fill")
            } footer: {
                Text("""
                選半夜是因為續簽會中斷歌詞，開車時不要做。睡前接上充電、連著 Wi-Fi 最穩。
                續簽不會更新版本：LyricLane 有新版時，還是到 SideStore 的 My Apps 按「更新」。
                """)
            }
        }
        .navigationTitle("每天自動續簽")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static let encodedName = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name

    private func open(_ title: String, _ icon: String, _ link: String) -> some View {
        Button {
            if let url = URL(string: link) { UIApplication.shared.open(url) }
        } label: {
            Label(title, systemImage: icon)
        }
    }
}
