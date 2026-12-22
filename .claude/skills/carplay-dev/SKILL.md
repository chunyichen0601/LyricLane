---
name: carplay-dev
description: LyricLane 的 CarPlay／動態島／即時動態（Live Activity）與 CarPlay 小工具（WidgetKit）開發流程與規則。只要改到 Widget/、LiveActivityManager、KeepAlive、LocationKeepAlive、SyncEngine 裡跟即時動態或小工具有關的部分，或在處理「CarPlay 歌詞卡住、不更新、跟不上、疊字、消失」這類問題，就先讀這份。
---

# CarPlay 開發模式（LyricLane）

## 先搞懂：歌詞是怎麼上 CarPlay 的

LyricLane **沒有 CarPlay App 畫面**（那要 Apple 核准的 `com.apple.developer.carplay-audio`，免費 Apple ID／SideStore 拿不到）。CarPlay 上的歌詞只有兩條路：

| 路徑 | 檔案 | 怎麼換句 | 可靠度 |
|---|---|---|---|
| 即時動態（Live Activity，iOS 26 會投射到 CarPlay） | `App/LiveActivityManager.swift`、`Widget/LyricsLiveActivity.swift` | App 在背景每句呼叫 `activity.update` | **主力**，前提是 App 在背景活著且 iOS 允許更新 |
| CarPlay 小工具（WidgetKit `.systemSmall`） | `Widget/CarLyricsWidget.swift`、`Shared/SharedStore.swift` | App 每首歌交一次整首時間表，一句一個 timeline entry，系統自己切 | 盡力而為：Apple 設計上 entry 要隔約 5 分鐘，CarPlay 切換又會晚 |

## 鐵則（違反就會「播兩句就卡住」）

1. **背景不能只靠音訊。** iOS 會擋「背景只在播音訊」的 App 更新即時動態（liveactivitiesd：`Process is only playing background media so is forbidden to update activity`）。靠的是 `LocationKeepAlive`（3 km 低精度、`pausesLocationUpdatesAutomatically = false`、`.automotiveNavigation`），`UIBackgroundModes` 必須有 `location`。**定位確定在跑時不要再開無聲音訊**（`SyncEngine.updateKeepAlive()` 二選一）：兩個一起開只會多耗電、手機發燙。「確定在跑」= `LocationKeepAlive.isConfirmed`（開始後收到第一筆位置），**不是**「有呼叫 startUpdatingLocation」：權限只有「使用 App 期間」、又被 CarPlay 自動化從背景叫起來時，iOS 會默默不給定位（1.0.28 因此關掉音訊後 App 被暫停、歌詞卡住）。沒確認前一律用無聲音訊撐著；App 回到前景時會重開定位。主畫面的 `LocationAlwaysBanner` 提醒使用者改「永遠」，不要拿掉。背景音訊重啟有 10 秒節流，避免裝置變更通知造成重啟循環。
2. **使用者要開「更頻繁更新」**（設定 › LyricLane › 即時動態）。沒開背景約 30 秒就停。`ActivityAuthorizationInfo().frequentPushesEnabled` 檢查，主畫面有 `FrequentUpdatesBanner` 提醒，不要拿掉。
3. **App 在背景時不能開新的即時動態**（`Activity.request` 會失敗；只有 `LiveActivityIntent` 的 `perform()` 例外）。所以：整趟只用同一個 activity，換歌只 update；重新同步用 `forceRefresh`，**絕對不要 end 再 request**。
4. **即時動態不要動畫。** CarPlay 換句動畫中會把新舊兩句疊著畫（Apple 論壇 thread 804483）。保持 `.contentTransition(.identity)` 和 `.transaction { $0.animation = nil }`。
5. **換句要提早送，但不要提早過頭。** `activity.update` 回傳 ≠ 已顯示。`SyncEngine.activityLead = 0.2` 秒（我們沒有換句動畫，不需要 DriveVerse 的 0.5 秒）；小工具 `carWidgetLead = 0.5` 秒；使用者的「歌詞時間」預設 0（以前 +150 ms 跟提早量重複算，CarPlay 上歌詞偏快）。要調 `activityLead` 先看診斷摘要的「送出→畫出 X ms」，以及「音訊輸出：…系統回報輸出延遲」（無線 CarPlay 的聲音本身會晚）。
6. **更新管線不能被一次卡住拖死。** `LiveActivityManager` 是「只送最新」的序列迴圈，加 1.5 秒逾時與 generation 計數。不要改回單純的 `sending` 旗標。
7. **ContentState 要小（上限 4 KB，含 attributes）。** 不要塞整首歌詞或大圖；長字串截斷。
8. **staleDate** = 下一句時間 + 10 秒（`staleDateForCurrentLine()`），暫停時 nil。App 死掉時畫面會很快顯示「已停止」。
9. **CarPlay 版面走 `.small` family**：`.supplementalActivityFamilies([.small, .medium])` + `@Environment(\.activityFamily)`。CarPlay 上按鈕不能按，只放最重要的資訊；字放不下用 `minimumScaleFactor`，不要截斷本句。版面是三行：上一句（`prevLine`）／本句／下一句，字級 `carPrevFontSize`／`carFontSize`／`carNextFontSize` 與開關 `carShowPrev`／`carShowNext` 在 App ⚙️「CarPlay 歌詞外觀」，**同時套用到小工具**（`SharedStore.NowPlaying` 的同名 optional 欄位，舊資料用預設值）。上一句／下一句沒內容時放空白佔位，本句才不會上下跳。
10. **小工具：** 不要用 `.blur` 等昂貴效果（每個 entry 都要預先算圖）；同首歌的 reload 有 10 秒節流；換歌、暫停、拖進度才 reload。App 有音訊／導航工作階段時 reload 不算預算，但仍不要狂刷。
11. **省電：每次即時動態更新，鎖定畫面、動態島、CarPlay 全部重畫。** 內容沒變就不要送：`makeState()` 的 `trackStart` 取整秒外再加 1.5 秒遲滯（直連每 10 秒對時不會讓它來回跳）；即時動態畫面裡的 `SharedStore.recordDraw` 只記在記憶體、最多 10 秒寫一次檔。不要在 widget 的 body 裡做檔案 I/O 或網路。

## 省電與發熱（規則在 `App/EnergyPolicy.swift`，改之前先讀）

手機在車上本來就熱（無線 CarPlay＋充電＋導航），LyricLane 的原則是「沒必要就不要醒」：

- **三個等級**（`EnergyMonitor.level`）：`normal`；`saving`（thermalState serious、低耗電模式、或使用者開「省電優先」）少連網路、不預抓、背景不試直連、鎖定畫面沒有進度條、小工具同一首最多 60 秒刷一次；`paused`（critical）停止換句、即時動態顯示「手機過熱，歌詞先暫停」，降溫自動恢復（critical → serious 要等 60 秒，避免來回切換）。
- **自動休眠**：沒在播放超過 5 分鐘（車上 15 分鐘）且 App 不在前景 → `goToSleep()` 關掉定位、音訊、輪詢、即時動態。恢復點：`appBecameActive`、`startFromIntent`、`resync`。**新增任何會在背景持續跑的東西，都要在 `stop()` 裡關掉。**
- **背景不更新 App 畫面**：`reschedule()` 只在前景改 `currentIndex`；沒開即時動態時背景完全沒有換句計時器。設 `@Published` 一律用 `publish(_:_:)`，值沒變就不發佈。
- **無聲音訊用 `AVAudioPlayer`**，不要改回 `AVAudioEngine`（引擎的算圖執行緒在我們的程式裡，每幾十毫秒就醒一次）。
- **不要監看 `contentUpdates`**：每句都要多一次來回與解碼；摘要直接讀 `activity.content`。
- 自己關即時動態前先 `stopWatching()`，所以紀錄裡的「狀態變成 dismissed/ended」一定是使用者滑掉或系統收掉的。
- 每句的紀錄用 `DiagLog.quiet`（累積 20 筆才寫檔），重要事件才用 `DiagLog.log`。

## 開發流程（沒有 Mac）

1. **改程式** → 開分支（不要直接推 main）。
2. **推分支開 PR**（會先跑 `Tests/`：省電規則＋真正的 SyncEngine 接假 Spotify 的模擬，改到同步或保活時要一起更新）→ GitHub Actions（`.github/workflows/build.yml`，macOS runner + Xcode）會對 PR 編譯，但**不會發佈**。這就是「Xcode 檢查」。等它綠燈：
   ```bash
   gh run list -R chunyichen0601/LyricLane -b <分支> -L 1
   ```
   （這個環境 gh 的 GraphQL 不能用，PR／合併都用 `gh api repos/...` REST。）
3. **合併到 main** → Actions 編譯並發 Release＋`source.json` → 使用者在 SideStore 的 My Apps 更新。
4. **實機驗證只能靠使用者開車測**。請他卡住時按一下 ↻（紀錄裡留記號），回家後 ⚙️ › 進階與診斷 › 匯出診斷紀錄。

## 看診斷紀錄（`Shared/DiagLog.swift`）

| 紀錄裡看到 | 代表 | 方向 |
|---|---|---|
| 「第 i/N 句」持續在記，但畫面沒動 | App 活著，iOS 沒顯示 | 看下一列的序號 |
| 每分鐘摘要：送出 #N 遠大於 iOS 套用 #M | iOS 拒絕／節流更新 | 檢查定位保活、更頻繁更新 |
| iOS 套用 #M 正常，CarPlay 畫出 #K 停住 | CarPlay 沒重畫（不在畫面上時本來就不畫） | 確認當時 CarPlay 有顯示即時動態 |
| 紀錄中間一大段空白、「換句計時器晚了 X 秒」 | App 被系統暫停 | 背景保活失效：看「背景音訊被打斷」「定位保活」紀錄 |
| 開車途中出現「===== App 啟動」 | App 被系統結束後重啟 | 記憶體、`記憶體不足警告` |
| 「即時動態：狀態變成 dismissed/ended」 | 被滑掉、系統收掉或到 8 小時上限（實測常在 CarPlay 自動化啟動後 10～60 秒發生） | 下次前景會自動重開；車上按小工具的 ↻（LiveActivityIntent）也會依 `wantsActivity` 重開 |
| 「定位保活：開啟」後沒有「已生效」，或「⚠️ 定位權限只有『使用 App 期間』又是從背景啟動」 | iOS 沒給定位，只靠無聲音訊 → 即時動態在背景會被擋 | 請使用者把定位改「永遠」 |
| 「耗電：溫度偏燙，…LyricLane CPU X%，網路 N 次…」（每分鐘一行） | 燙的時候 LyricLane 在不在忙。CPU 是 App 本身，不含小工具與系統畫面 | CPU 長期 < 2% 卻很燙 → 熱源多半是無線 CarPlay、充電、導航；CPU 高 → 找是什麼在跑 |
| 「🌡️ 手機溫度：」「省電等級：」 | 溫度與模式改變的時間點 | 跟歌詞變慢或暫停的時間對照 |
| 「💤 …自動休眠」 | 太久沒播放，正常 | 開車中出現 → 看之前是不是一直「沒有播放」 |
| 摘要裡「送出→畫出 X ms」 | 即時動態實際的顯示延遲 | `activityLead` 應接近這個值；歌詞偏快／偏慢先看這裡 |
| 「音訊輸出：…系統回報輸出延遲 X ms」 | 聲音從哪出去、晚多少 | 無線 CarPlay 延遲大 → 請使用者往 🐢 調 |

新增功能時，**關鍵事件一定要加 `DiagLog.log(...)`**（中文、一行、可讀），因為沒有 Xcode console。

## 做不到的事（不要再花時間）

- APNs／push-to-start／broadcast 推播更新：需要付費開發者帳號＋伺服器。
- CarPlay template App 畫面：需要 Apple 核准 entitlement。
- `_ClockHandRotationEffect` 之類私有 API 讓小工具自己動：iOS 26.1 SDK 起失效，CarPlay 上本來就停。
- 讀 Spotify 的 Now Playing（`MPNowPlayingInfoCenter`）：第三方 App 讀不到。

## 已知環境問題

- iOS 26.0.x：CarPlay 即時動態舊字不清掉、疊字 → 要求 26.1 以上。
- iOS 26.2 部分車機放三個小工具時，即時動態可能不顯示。
- SideStore 會改 App Group 名稱（寫在 Info.plist 的 `ALTAppGroups`），`SharedStore.groupID` 已處理；App 與小工具抓不到共用空間時，請使用者用 SideStore 重裝。

## 參考實作（開源，做法相同）

- DriveVerse／LyricsIsland：<https://github.com/baugette-coder/LyricsIsland-driveverse>（定位保活、提早送、更新節流）
- Lyrics Dash：<https://github.com/ispa21/car-lyrics>（序號追蹤送出／套用／畫出、CarPlay 小工具提早量、狀態頁）
- lyricar：<https://github.com/noluyorAbi/lyricar>（CarPlay template，需 entitlement）
