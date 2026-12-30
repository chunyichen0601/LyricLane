import ActivityKit
import AppIntents
import SwiftUI

/// 設定頁：常用的放前面，技術細節收在「進階」裡
struct SettingsView: View {
    @EnvironmentObject private var auth: SpotifyAuth
    @EnvironmentObject private var engine: SyncEngine
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                timingSection
                carPlaySection
                EnergySection()
                siriSection
                accountSection
                Section {
                    NavigationLink("進階與診斷") { AdvancedView() }
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var timingSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("歌詞時間")
                    Spacer()
                    Text(offsetLabel).foregroundStyle(.secondary).monospacedDigit()
                }
                Slider(value: $settings.offsetMs, in: -1500...1500, step: 25) {
                    Text("歌詞時間")
                } minimumValueLabel: {
                    Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Image(systemName: "hare.fill").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("歌詞")
        } footer: {
            Text("歌詞比歌聲慢就往兔子調，比歌聲快就往烏龜調（CarPlay 小工具「歌詞＋快慢」上的 🐢／🐇 也是調這個）。無線 CarPlay 的聲音本身有延遲，通常要往烏龜調一點。歌詞一律顯示繁體中文。")
        }
    }

    private var offsetLabel: String {
        let v = Int(settings.offsetMs)
        if v == 0 { return "準時" }
        return v > 0 ? "提早 \(v) ms" : "延後 \(-v) ms"
    }

    @ViewBuilder
    private var carPlaySection: some View {
        Section {
            Toggle("顯示上一句", isOn: $settings.carShowPrev)
            if settings.carShowPrev {
                sizeSlider("上一句字級", value: $settings.carPrevFontSize, range: 10...30)
            }
            sizeSlider("本句字級", value: $settings.carFontSize, range: 18...40)
            Toggle("顯示下一句", isOn: $settings.carShowNext)
            if settings.carShowNext {
                sizeSlider("下一句字級", value: $settings.carNextFontSize, range: 10...32)
            }
            CarPreview()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
        } header: {
            Text("CarPlay 歌詞外觀")
        } footer: {
            Text("""
            同時套用到 CarPlay 上的即時動態（狀態欄）和 CarPlay 小工具，調完馬上生效。\
            字放不下時會自動縮小，空間先給本句；上一句、下一句太長才會用「…」省略。\
            預覽是近似大小，以實際車機為準。
            小工具有三種樣式：「歌詞」「歌詞＋歌曲」「歌詞＋快慢」，\
            到 iPhone 設定 › 一般 › CarPlay › 你的車 › 小工具 加入。
            """)
        }

        Section {
            Toggle(isOn: $settings.autoLiveActivity) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自動開啟即時動態")
                    Text("會同時出現在動態島、鎖定畫面與 CarPlay")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            LabeledContent("更頻繁更新") {
                if ActivityAuthorizationInfo().frequentPushesEnabled {
                    Text("已開啟").foregroundStyle(Theme.accent)
                } else {
                    Button("未開啟，去設定") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .foregroundStyle(.orange)
                }
            }
            Toggle(isOn: $settings.useLocationKeepAlive) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("用定位保持背景執行")
                    Text("定位權限：\(LocationKeepAlive.describe(LocationKeepAlive.shared.authorization))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: settings.useLocationKeepAlive) { _, on in
                on ? LocationKeepAlive.shared.start() : LocationKeepAlive.shared.stop()
            }
        } header: {
            Text("即時動態")
        } footer: {
            Text("""
            不想佔用動態島就關閉「自動開啟」，只用 CarPlay 小工具即可。
            「用定位保持背景執行」請保持開啟：iOS 不讓只在背景播音訊的 App 更新即時動態，\
            有定位才行（跟導航 App 一樣）。只用低精度定位、不開 GPS，位置不會儲存或上傳。\
            定位權限請選「永遠」：只有「使用 App 期間」的話，CarPlay 自動化在背景啟動時拿不到定位，歌詞會卡住。
            """)
        }
    }

    private func sizeSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue)) pt").foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: value, in: range, step: 1) {
                Text(title)
            } minimumValueLabel: {
                Image(systemName: "textformat.size.smaller")
            } maximumValueLabel: {
                Image(systemName: "textformat.size.larger")
            }
        }
    }

    private var siriSection: some View {
        Section {
            NavigationLink {
                CarPlayAutomationGuide()
            } label: {
                Label("CarPlay 自動開關", systemImage: "car.fill")
            }
            NavigationLink {
                AutoRefreshGuide()
            } label: {
                Label("每天自動續簽", systemImage: "arrow.triangle.2.circlepath")
            }
            SiriTipView(intent: CarPlayArriveIntent())
            ShortcutsLink()
        } header: {
            Text("Siri 與捷徑")
        } footer: {
            Text("設定一次，上車自動開歌詞與 Spotify，下車自動關閉 LyricLane。每天自動續簽，App 就不會 7 天後打不開。")
        }
    }

    private var accountSection: some View {
        Section {
            HStack {
                Label("Spotify", systemImage: "person.crop.circle.fill")
                Spacer()
                Text("已登入").foregroundStyle(.secondary)
            }
            Toggle("直連手機上的 Spotify（零延遲）", isOn: $settings.useAppRemote)
            if !auth.hasRemoteScope {
                Button("重新登入以啟用直連") { auth.login() }
            } else if !auth.hasControlScope {
                Button("重新登入以啟用小工具的暫停、下一首") { auth.login() }
            }
            Button("登出", role: .destructive) { auth.logout() }
        } header: {
            Text("帳號")
        }
    }
}

/// 溫度與省電
struct EnergySection: View {
    @EnvironmentObject private var engine: SyncEngine
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var energy = EnergyMonitor.shared

    var body: some View {
        Section {
            LabeledContent("手機溫度") {
                Text(EnergyMonitor.describe(energy.thermal))
                    .foregroundStyle(energy.thermal == .serious || energy.thermal == .critical ? .orange : .secondary)
            }
            LabeledContent("目前", value: EnergyMonitor.describe(energy.level))
            Toggle(isOn: $settings.preferEnergySaving) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("省電優先")
                    Text("不管燙不燙，一律用省電模式")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $settings.carAudio) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("車上讓小工具更快換歌")
                    Text(carAudioNote)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: settings.carAudio) { engine.carAudioSettingChanged() }
            if settings.carAudio, engine.carAudioVerdict == .useless {
                Button("再試一次") { engine.carAudioSettingChanged() }
            }
        } header: {
            Text("省電與發熱")
        } footer: {
            Text("""
            手機偏燙或開低耗電模式時會自動切到省電模式：歌詞照常逐句顯示，但更少連網路、不預抓下一首、\
            鎖定畫面不顯示進度條。歌唱到一半才跳歌時，歌詞最多約 30 秒才會換（一般模式約 15 秒）。
            手機過熱時歌詞會先暫停，降溫後自動恢復。
            「車上讓小工具更快換歌」會在接著 CarPlay、有在播歌時多播一段聽不到的聲音，讓 iOS 不限制小工具刷新的次數，\
            比較耗電。手機偏燙、或試了沒有比較快，就會自己關掉。\
            已經打開 iPhone 的「WidgetKit 開發者模式」的話，不需要開這個。
            停止播放超過 5 分鐘（在車上 15 分鐘）會自動休眠；打開 App、再連一次 CarPlay，或在車上點一下小工具就會恢復。
            """)
        }
    }

    private var carAudioNote: String {
        switch engine.carAudioVerdict {
        case .testing: "會自己試試看有沒有用"
        case .works: "試過有用：換歌後約 4 秒就更新"
        case .useless: "試過沒有比較快，已自動停用"
        }
    }
}

/// 帶使用者建立兩個 CarPlay 自動化（iOS 不允許 App 自己建立自動化，只能引導）
struct CarPlayAutomationGuide: View {
    var body: some View {
        List {
            Section {
                Text("LyricLane 已經把「上車」和「下車」兩個動作放進捷徑 App 了。你只要建立兩個自動化，大約 1 分鐘。")
                    .font(.subheadline)
            }

            Section {
                GuideStep(1, "打開「捷徑」App，點下方「自動化」")
                GuideStep(2, "點右上角 ＋，選「CarPlay」")
                GuideStep(3, "勾「連線時」，選「立即執行」，點「下一步」")
                GuideStep(4, "搜尋 LyricLane，選「上車：開始歌詞＋打開 Spotify」")
            } header: {
                Label("上車：自動開歌詞＋Spotify", systemImage: "car.fill")
            }

            Section {
                GuideStep(1, "再點一次 ＋，選「CarPlay」")
                GuideStep(2, "這次勾「中斷連線時」，選「立即執行」")
                GuideStep(3, "搜尋 LyricLane，選「下車：關閉 LyricLane」")
            } header: {
                Label("下車：自動關閉 LyricLane", systemImage: "parkingsign.circle.fill")
            } footer: {
                Text("下車只會關閉 LyricLane 的歌詞、即時動態和背景同步，Spotify 不會被關掉。")
            }

            Section {
                Button {
                    if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
                } label: {
                    Label("打開捷徑 App", systemImage: "arrow.up.forward.app")
                }
            }
        }
        .navigationTitle("CarPlay 自動開關")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// CarPlay 上看起來的樣子（同一份排版）
struct CarPreview: View {
    @EnvironmentObject private var engine: SyncEngine
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let i = engine.currentIndex
        let prev = text(i - 1, "上一句歌詞")
        let line = text(i, "這是一句比較長的歌詞範例，看看會不會破圖")
        let next = text(i + 1, "下一句歌詞")
        CarLyricsText(line: line, size: settings.carFontSize,
                      previous: settings.carShowPrev ? prev : nil, prevSize: settings.carPrevFontSize,
                      next: settings.carShowNext ? next : nil, nextSize: settings.carNextFontSize)
            .padding(10)
            .frame(width: 170, height: 170) // CarPlay 小工具是正方形
            .background(Color.black, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.15)))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
    }

    private func text(_ k: Int, _ fallback: String) -> String {
        let lines = engine.lines
        guard k >= 0, k < lines.count else { return fallback }
        return lines[k].text.isEmpty ? "♪" : lines[k].text
    }
}

/// 技術細節：給除錯或第一次設定用
struct AdvancedView: View {
    @EnvironmentObject private var auth: SpotifyAuth
    @EnvironmentObject private var engine: SyncEngine
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("同步狀態") {
                LabeledContent("來源", value: engine.syncSource)
                if !engine.remoteDetail.isEmpty {
                    Text(engine.remoteDetail).font(.footnote).foregroundStyle(.orange)
                }
                LabeledContent("上次對時誤差", value: "\(engine.lastDriftMs) ms")
                LabeledContent("來回時間", value: "\(engine.latencyMs) ms")
                LabeledContent("狀態", value: engine.status)
                Button(engine.isRunning ? "停止背景同步" : "開始背景同步") {
                    engine.isRunning ? engine.stop() : engine.start()
                }
            }

            Section {
                LabeledContent("共用空間") {
                    Text(SharedStore.isAvailable ? "正常" : "無法使用")
                        .foregroundStyle(SharedStore.isAvailable ? Theme.accent : .red)
                }
                LabeledContent("App 要求刷新", value: "\(engine.widgetReloads) 次")
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    widgetStatusRows
                }
            } header: {
                Text("CarPlay 小工具")
            } footer: {
                Text("iOS 會限制小工具刷新的次數（大約 5 分鐘一次）。如果顯示的歌不對，在 CarPlay 上點一下歌詞會立刻更新。")
            }

            Section {
                TimelineView(.periodic(from: .now, by: 5)) { _ in tripRows }
            } header: {
                Text("車上看不看得到對的歌詞")
            } footer: {
                Text("只算有歌在播的時間；小工具要歌和時間都對才算。改版前（1.0.28）大約是：小工具 43%、即時動態 19%、至少一個 52%。")
            }

            Section {
                if let url = DiagLog.fileURL {
                    ShareLink(item: url) {
                        Label("匯出診斷紀錄", systemImage: "square.and.arrow.up")
                    }
                }
                NavigationLink("查看最近紀錄") { DiagLogView() }
                Button("清除紀錄", role: .destructive) { DiagLog.clear() }
            } header: {
                Text("診斷紀錄")
            } footer: {
                Text("歌詞卡住時，記下大概的時間（或按一下 ↻ 重新同步，紀錄裡會留一筆當記號）。回家後按「匯出診斷紀錄」把檔案傳給 Claude。紀錄只存在手機裡，不含帳號資料。")
            }

            Section {
                TextField("Client ID", text: $settings.clientID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())
                copyRow("Redirect URI", SpotifyAuth.redirectURI)
                copyRow("Bundle ID", Bundle.main.bundleIdentifier ?? "—")
                if let err = auth.lastError {
                    Text(err).font(.footnote).foregroundStyle(.red)
                }
            } header: {
                Text("Spotify 開發者設定")
            } footer: {
                Text("如果直連失敗，到 Spotify 開發者後台勾選 iOS，並把上面的 Bundle ID 加進去。")
            }
        }
        .navigationTitle("進階與診斷")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { DiagLog.flush() } // 匯出的是檔案，先把還在記憶體裡的寫進去
    }

    /// 小工具自己記錄的「上次被系統叫起來重算」的時間，以及它現在照時間表顯示哪首歌
    @ViewBuilder
    private var widgetStatusRows: some View {
        if let s = SharedStore.loadWidgetStatuses().values.max(by: { $0.lastTimelineAt < $1.lastTimelineAt }) {
            let ago = Int(Date().timeIntervalSince(s.lastTimelineAt))
            let song = s.segment(at: Date())
            LabeledContent("最後重算", value: ago < 60 ? "\(ago) 秒前" : "\(ago / 60) 分鐘前")
            LabeledContent("小工具上的歌") {
                Text(song.map { $0.title.isEmpty ? "—" : $0.title } ?? "等待下一首")
                    .foregroundStyle(song != nil && song?.trackID == engine.track?.trackID ? Theme.accent : .orange)
                    .lineLimit(1)
            }
            LabeledContent("後面已經排好", value: "\(s.segments.filter { $0.from > Date() }.count) 首")
        } else {
            LabeledContent("最後重算", value: "還沒有紀錄（小工具尚未加入或尚未顯示過）")
        }
    }

    /// 這一趟（剛開始就先顯示上一趟）的統計
    @ViewBuilder
    private var tripRows: some View {
        let current = engine.trip.flatMap { $0.isWorthKeeping ? $0 : nil }
        if let t = current ?? engine.lastTrip {
            LabeledContent(current == nil ? "上一趟" : "這一趟",
                           value: "\(t.startedAt.formatted(date: .numeric, time: .shortened)) 起，播放 \(Int(t.playing / 60)) 分鐘")
            LabeledContent("小工具歌詞正確", value: "\(t.percent(t.widget))%")
            LabeledContent("即時動態還在", value: "\(t.percent(t.activity))%")
            LabeledContent("至少一個對", value: "\(t.percent(t.either))%")
        } else {
            LabeledContent("這一趟", value: "還沒有資料")
        }
    }

    private func copyRow(_ title: String, _ value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.footnote.monospaced()).textSelection(.enabled)
            }
            Spacer()
            Button { UIPasteboard.general.string = value } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
        }
    }
}

/// 在手機上直接看最近的診斷紀錄（最新的在最下面）
struct DiagLogView: View {
    @State private var text = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? "還沒有紀錄" : text)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                Color.clear.frame(height: 1).id("bottom")
            }
            .onAppear {
                text = DiagLog.tail(400)
                DispatchQueue.main.async { proxy.scrollTo("bottom") }
            }
            .refreshable { text = DiagLog.tail(400) }
        }
        .navigationTitle("最近紀錄")
        .navigationBarTitleDisplayMode(.inline)
    }
}
