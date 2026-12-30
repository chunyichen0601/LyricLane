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
| CarPlay 小工具（WidgetKit `.systemSmall`） | `Widget/CarLyricsWidget.swift`、`Shared/WidgetSchedule.swift`（排時間表）、`App/WidgetSync.swift`＋`App/WidgetPolicy.swift`（什麼時候請 iOS 刷新） | App 一次交「這首＋接下來最多 3 首」的時間表，一句一個 timeline entry，系統自己切、唱完自己接下一首 | 即時動態不見時的備援。iOS 限制刷新次數（鐵則 10），CarPlay 切換又會晚一點 |

## 鐵則（違反就會「播兩句就卡住」）

1. **背景不能只靠音訊。** iOS 會擋「背景只在播音訊」的 App 更新即時動態（liveactivitiesd：`Process is only playing background media so is forbidden to update activity`）。靠的是 `LocationKeepAlive`（3 km 低精度、`pausesLocationUpdatesAutomatically = false`、`.automotiveNavigation`），`UIBackgroundModes` 必須有 `location`。**保活只需要其中一個**：定位確定在跑時，無聲音訊對保活沒有幫助，只會多耗電、手機發燙。唯一的例外是在車上換取小工具刷新不計額度（鐵則 13），由 `CarAudioPolicy` 決定，不要在別的地方自己開。「確定在跑」= `LocationKeepAlive.isConfirmed`（開始後收到第一筆位置），**不是**「有呼叫 startUpdatingLocation」：權限只有「使用 App 期間」、又被 CarPlay 自動化從背景叫起來時，iOS 會默默不給定位（1.0.28 因此關掉音訊後 App 被暫停、歌詞卡住）。沒確認前一律用無聲音訊撐著；App 回到前景時會重開定位。主畫面的 `LocationAlwaysBanner` 提醒使用者改「永遠」，不要拿掉。背景音訊重啟有 10 秒節流，避免裝置變更通知造成重啟循環。
2. **使用者要開「更頻繁更新」**（設定 › LyricLane › 即時動態）。沒開背景約 30 秒就停。`ActivityAuthorizationInfo().frequentPushesEnabled` 檢查，主畫面有 `FrequentUpdatesBanner` 提醒，不要拿掉。
3. **App 在背景時不能開新的即時動態**（`Activity.request` 會失敗；只有 `LiveActivityIntent` 的 `perform()` 例外）。所以：整趟只用同一個 activity，換歌只 update；重新同步用 `forceRefresh`，**絕對不要 end 再 request**。狀態 `stale`（App 被暫停太久、過了 staleDate）**還在畫面上、還能更新**，判斷「還在嗎」一律用 `LiveActivityManager.isShowing`；只看 `.active` 的話之後都不會更新，還會多開一個。
4. **即時動態不要動畫。** CarPlay 換句動畫中會把新舊兩句疊著畫（Apple 論壇 thread 804483）。保持 `.contentTransition(.identity)` 和 `.transaction { $0.animation = nil }`。
5. **換句要提早送，但不要提早過頭。** `activity.update` 回傳 ≠ 已顯示。`SyncEngine.activityLead = 0.2` 秒（我們沒有換句動畫，不需要 DriveVerse 的 0.5 秒）；小工具 `carWidgetLead = 0.5` 秒；使用者的「歌詞時間」預設 0（以前 +150 ms 跟提早量重複算，CarPlay 上歌詞偏快）。要調 `activityLead` 先看診斷摘要的「送出→畫出 X ms」，以及「音訊輸出：…系統回報輸出延遲」（無線 CarPlay 的聲音本身會晚）。
6. **更新管線不能被一次卡住拖死。** `LiveActivityManager` 是「只送最新」的序列迴圈，加 1.5 秒逾時與 generation 計數。不要改回單純的 `sending` 旗標。
7. **ContentState 要小（上限 4 KB，含 attributes）。** 不要塞整首歌詞或大圖；長字串截斷。
8. **staleDate** = 下一句時間 + 10 秒（`staleDateForCurrentLine()`），暫停時 nil。App 死掉時畫面會很快顯示「已停止」。
9. **CarPlay 版面走 `.small` family**：`.supplementalActivityFamilies([.small, .medium])` + `@Environment(\.activityFamily)`。CarPlay 上按鈕不能按，只放最重要的資訊；字放不下用 `minimumScaleFactor`，不要截斷本句。歌詞排版在 `Shared/CarLyricsText.swift`，**即時動態、小工具、設定頁的預覽共用**，改一次三邊都變：上一句／本句／下一句全部置中，上下兩塊一樣高，所以本句固定在正中間、換句時不會上下跳。上下句用 `ViewThatFits` 由大到小挑放得下的字級，不要靠 `minimumScaleFactor` 應付高度不夠（系統量的跟畫的不一樣寬，字會靠左）。在哪裡換行、最多幾行由 `Shared/LyricsWrap.swift` 決定（有空格就在空格換行、中文照詞換行〔iPhone 內建的 `NLTokenizer`〕、不會剩一個字自己一行、英文單字不從中間斷），改規則要跑 `Tests/run-rules.sh`。CarPlay 即時動態只有 170×78、240×78、240×100 pt（Apple 設計指南），高度很小；字級 `carPrevFontSize`／`carFontSize`／`carNextFontSize` 與開關 `carShowPrev`／`carShowNext` 在 App ⚙️「CarPlay 歌詞外觀」，**同時套用到小工具**（`NowPlaying` 的同名 optional 欄位，舊資料用預設值）。沒有上一句／下一句時傳空字串（保留位置），`nil` 才是使用者關掉不顯示。
10. **小工具的刷新次數最珍貴，不要浪費。** iOS 不是每次要求都照辦：1.0.28 的紀錄（451 次要求、約 115 次放行）像一個額度桶，最多存 2～3 次、約 5 分鐘補 1 次；沒額度時的要求會**排隊**，輪到才執行，讀的是**當下最新**的檔案。所以：
    - 資料一變就存檔（`WidgetSync.save`），但**小工具照它自己的時間表還是對的就不要求**。小工具每次重算會把「幾點顯示哪首」寫進 `widgetStatus-<kind>.json`，App 靠它推算畫面上是什麼。
    - 一次排好後面最多 3 首、最多 130 個時間點（一首平均 47 句，所以通常是後面 2 首左右）：每個都要預先算圖存檔，**整份超過 10 MiB 時 iOS 全部拒收、小工具變空白，App 不會知道**（別人量的：中型小工具一個約 40 KB）。加圖片、漸層或把上限調高之前先想到這個。真正換歌後停滿 8 秒、暫停滿 8 秒才要求；還沒播歌、停著的時候不要求。8 秒不要改短（除非已經證實不計額度，見鐵則 13）：重播 1.0.28 的聽歌順序，3 秒會從 84% 掉到 72%（連續跳歌時把額度用光，真正停下來的那首反而要排隊 5 分鐘）；15～30 秒也沒有更好。反過來只做「停 8 秒」、不做前兩點，幾乎沒效果。
    - timeline 的 policy 一律 `.never`：`.after` 的自動重算 iOS 幾乎不理（83 次只有 1 次準時）。
    - 使用者按小工具上的按鈕，iOS 保證重算、不計額度，但它只等到 `perform()` 返回 → **資料要先存好再返回**（`SyncEngine.saveForButton`，每一種按鈕最後都要經過它）。
    - 不要用 `.blur` 等昂貴效果。
11. **省電：每次即時動態更新，鎖定畫面、動態島、CarPlay 全部重畫。** 內容沒變就不要送：`makeState()` 的 `trackStart` 取整秒外再加 1.5 秒遲滯（直連每 10 秒對時不會讓它來回跳）；不要在 widget 的 body 裡做檔案 I/O 或網路（即時動態在自己的沙盒裡執行，檔案根本寫不出去；量「畫出來了沒」用 `DrawProbe`，走系統的 notify 狀態）。

12. **小工具上的 ⏸／▶／⏭**（`Shared/PlaybackIntents.swift` → `SyncEngine.press`）。怎麼叫 Spotify、怎麼防舊狀態見 lyrics-dev「控制播放」，這裡是按鈕本身：
    - 意圖宣告成 `LiveActivityIntent` 才會在主 App 執行（App 沒開著也會被叫起來）；用 `Button`，不用 `Toggle`（CarPlay 上沒把握）。看起來 32×28，按得到的範圍用內外一正一負的 `padding` 往外長到歌詞下緣和小工具邊緣（約 40×43，車子會晃）；改版面時兩邊要一起改。
    - 小工具的畫面可能是舊的，**該停還是該播以 App 知道的為準**，不是看按鈕畫什麼；手機有沒有聲音跟 App 以為的不一樣時，先問一次 Spotify 再決定。同一顆 2 秒內又按一次當作手抖（車子會震），但上次沒成功的話可以馬上再按。
    - 沒效果一定要說原因：`NowPlaying.notice`，橘色，佔上一句的位置，10 秒後自己消失（時間表裡多排一個時間點，不用刷新）。
    - App 剛被叫起來、還沒問到 Spotify 之前（`hasAnswer`），不要蓋掉小工具原本排好的歌詞。
    - 只有「歌詞＋歌曲」有這兩顆；↻ 在「歌詞＋快慢」，其他地方點歌詞就會更新。

13. **車上的無聲音訊**（`App/CarAudio.swift`；設定頁「車上讓小工具更快換歌」，預設開）。[Apple 文件](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date)說 App 有音訊工作階段時刷新不計額度，Lyrics Dash、lyricar 都是播放時一直開著；但論壇有人回報背景中沒用（thread 734757），所以讓 App 自己驗證：
    - `CarAudioPolicy.whyOff`：定位已經在跑時，要接著 CarPlay、在播（暫停 1 分鐘內也算）、有在用小工具、溫度正常才開。偏燙或省電模式馬上關，降溫滿 5 分鐘才再開。
    - `ReloadTrial`：照 1.0.28 量到的額度算「這次應該沒額度了」，iOS 卻在 10 秒內重算 → 有用的證據；30 秒還沒重算 → 沒用的證據。同一邊連續 3 次下結論，存在 UserDefaults（iOS 更新後重新試）。前景要求的、按鈕換來的重算都不算證據。
    - 有用 → 換歌後的等待從 8 秒改成 4 秒（`WidgetPolicy.settleWhenFree`）；沒用 → 不再開，設定頁有「再試一次」。
    - 拿 1.0.28 的聽歌順序重播（小工具歌詞正確的時間）：iOS 照樣計額度 → 83%，跟沒有這個功能一樣；真的不計額度 → 96%，連佇列順序完全不準都有 95%（原本 58%）。
    - WidgetKit 開發者模式打開時，iOS 本來就不限制，會被判成「有用」：這時音訊是白開的，請使用者把開關關掉。

## 省電與發熱（規則在 `App/EnergyPolicy.swift`，改之前先讀）

手機在車上本來就熱（無線 CarPlay＋充電＋導航），LyricLane 的原則是「沒必要就不要醒」：

- **三個等級**（`EnergyMonitor.level`）：`normal`；`saving`（thermalState serious、低耗電模式、或使用者開「省電優先」）少連網路、不預抓、背景不試直連、鎖定畫面沒有進度條、小工具後面只排 1 首；`paused`（critical）停止換句、不刷小工具、即時動態顯示「手機過熱，歌詞先暫停」，降溫自動恢復（critical → serious 要等 60 秒，避免來回切換）。
- **自動休眠**：沒在播放超過 5 分鐘（車上 15 分鐘）且 App 不在前景 → `goToSleep()` 關掉定位、音訊、輪詢、即時動態。恢復點：`appBecameActive`、`startFromIntent`、`resync`、`refreshFromWidget`、`press`。**新增任何會在背景持續跑的東西，都要在 `stop()` 裡關掉**（小工具也是：它已經排好後面幾首，不叫停會自己跑十幾分鐘）。
- **背景不更新 App 畫面**：`reschedule()` 只在前景改 `currentIndex`；沒開即時動態時背景完全沒有換句計時器。設 `@Published` 一律用 `publish(_:_:)`，值沒變就不發佈。
- **無聲音訊用 `AVAudioPlayer`**，不要改回 `AVAudioEngine`（引擎的算圖執行緒在我們的程式裡，每幾十毫秒就醒一次）。
- **不要監看 `contentUpdates`**：每句都要多一次來回與解碼；摘要直接讀 `activity.content`。
- 自己關即時動態前先 `stopWatching()`，所以紀錄裡的「狀態變成 dismissed/ended」一定是使用者滑掉或系統收掉的。
- 每句的紀錄用 `DiagLog.quiet`（累積 20 筆才寫檔），重要事件才用 `DiagLog.log`。

## 開發流程（沒有 Mac）

1. **改程式** → 開分支（不要直接推 main）。
2. **本機先測純計算的規則**（省電、時間表、刷新時機、統計），Linux 也能跑：
   ```bash
   docker run --rm -v "$PWD:/w" -w /w swift:6.2-noble Tests/run-rules.sh
   ```
3. **改版面一定要看圖**：`Tests/render-layout.sh`（要 macOS）把真正的小工具三種樣式畫成一張圖。CI 每次都會畫（`test` 跑在 macOS 26，SwiftUI 跟 iOS 26 同一代），順便量每一行有沒有置中，沒置中就算失敗。圖在 `test` 那個 job 的 Artifacts「layout」；雲端環境連不到 Artifacts 時，從那個 job 的紀錄還原（`gh api repos/…/actions/jobs/<id>/logs`，`##[group]layout.jpg` 之後的 base64）。即時動態只畫得到歌詞區，鎖定畫面和動態島畫不到。
4. **推分支開 PR** → GitHub Actions（`.github/workflows/build.yml`，macOS runner + Xcode）跑規則測試、模擬（`Tests/run-simulation.sh`：真正的 SyncEngine＋假 Spotify＋假的 iOS 刷新額度，改到同步、保活、小工具時要一起更新）並編譯，但**不會發佈**。這就是「Xcode 檢查」。
   ⚠️ **不要在分支上手動觸發這個 workflow**（`workflow_dispatch`）：它會直接發佈成最新版，使用者的 SideStore 會更新到還沒確認的程式。等它綠燈：
   ```bash
   gh run list -R chunyichen0601/LyricLane -b <分支> -L 1
   ```
   （這個環境 gh 的 GraphQL 不能用，PR／合併都用 `gh api repos/...` REST。）
5. **合併到 main** → Actions 編譯並發 Release＋`source.json` → 使用者在 SideStore 的 My Apps 更新。
6. **實機驗證只能靠使用者開車測**。請他卡住時按一下 ↻（紀錄裡留記號），回家後 ⚙️ › 進階與診斷 › 匯出診斷紀錄。

## 看診斷紀錄（`Shared/DiagLog.swift`）

先看「📊 這趟」：改動有沒有變好就看這三個數字，再往下找原因。小工具那個是照它**自己的時間表**推算的，不是真的看到畫面：使用者說沒換、變空白，數字卻很高 → iOS 沒照時間表換或整份拒收，先把 `WidgetSchedule.limit`（130）調小。

| 紀錄裡看到 | 代表 | 方向 |
|---|---|---|
| 「📊 這趟：…小工具歌詞正確 X%、即時動態還在 Y%、至少一個對 Z%」 | 有歌在播的時間裡，車上看得到對的歌詞的比例（停止時寫，每 10 分鐘也寫一次） | 基準 1.0.28：43%／19%／52%（那時只能比歌名，算得比較寬）。同一份紀錄重播「多排 3 首」的引擎：佇列順序都準 84～85%、完全不準 58～59%（舊版 50～54%，模擬偏樂觀）→ 小工具低於 60% 先查佇列準不準 |
| 「通知小工具刷新：歌名（原因；…第 N 次）」→「小工具重算：A → B → C」→「小工具在要求後 X 秒才重算」 | X 很大 = 額度用完，在排隊 | 看「原因」：常是「時間對不上」→ 歌之間有重疊（Spotify 的淡入淡出）或對時在跳；常是「接下來的歌不一樣了」→ 佇列順序不準，對照「預抓歌詞：接下來…（A → B → C）」 |
| 「定位保活已在跑，不開無聲音訊：原因」「開著無聲音訊，…」 | 車上的無聲音訊開或關，以及為什麼 | 開車中一直是「沒接 CarPlay」→ `KeepAlive.isCarPlayRoute` 在這台車上認不出來，對照「音訊輸出：」那行 |
| 「✅ 無聲音訊有用」「無聲音訊沒用」 | `ReloadTrial` 的結論 | 有用 → 之後「小工具在要求後 X 秒才重算」應該都是 0～2 秒。沒用 → Apple 文件說的在這支手機的背景不成立，改建議使用者開 WidgetKit 開發者模式 |
| 「在小工具上點了歌詞：…照時間表，小工具應該是對的」 | App 以為對、使用者卻去點：iOS 可能沒收下那份時間表，或 CarPlay 換得慢 | 一兩次多半是試按；常出現就把 `WidgetSchedule.limit` 調小 |
| 「按了小工具的 ⏭」→「⏭ 成功：Spotify X 秒回應，共 Y 秒」 | 從按下到小工具更新花了 Y 秒 | Y 很大時看 X：X 也大 = 網路慢；X 小 = Spotify 太晚回報換歌 |
| 「▶ ⚠️ 沒有成功（noDevice／noEffect）」「沒有使用中的裝置。Spotify 看得到：…」 | 停太久，手機上的 Spotify 被 iOS 暫停了 | 「一台都沒有」或指名之後還是 noEffect = 網路叫不醒它，只能用車機或方向盤播 |
| 按了 ▶ 卻沒有「聽到手機出聲，歌詞接著走」 | `isOtherAudioPlaying` 沒聽到，改等網路說在播（慢一兩秒） | 每次都這樣就代表這個偵測在車上不能用，暫停／恢復的本機偵測也是靠它 |
| 「⚠️ 即時動態不見了…當時 …」 | 螢幕關著或鎖定中 → 不是使用者滑掉的（「螢幕亮著」不一定準） | 累積幾次再找規律。點小工具的歌詞會重開 |
| 摘要寫「量不到有沒有畫出來」 | 即時動態的沙盒連 notify 狀態也寫不出去 | `DrawProbe` 沒用，換方法；不要改回寫檔 |
| 「第 i/N 句」持續在記，但畫面沒動 | App 活著，iOS 沒顯示 | 看下一列的序號 |
| 每分鐘摘要：送出 #N 遠大於 iOS 套用 #M | iOS 拒絕／節流更新 | 檢查定位保活、更頻繁更新 |
| iOS 套用 #M 正常，CarPlay 畫出 #K 停住 | CarPlay 沒重畫（不在畫面上時本來就不畫） | 確認當時 CarPlay 有顯示即時動態 |
| 紀錄中間一大段空白、「換句計時器晚了 X 秒」 | App 被系統暫停 | 背景保活失效：看「背景音訊被打斷」「定位保活」紀錄 |
| 開車途中出現「===== App 啟動」 | App 被系統結束後重啟 | 記憶體、`記憶體不足警告` |
| 「即時動態：狀態變成 dismissed/ended」 | 被滑掉、系統收掉或到 8 小時上限（實測常在 CarPlay 自動化啟動後 10～60 秒發生） | 下次前景會自動重開；車上點小工具的歌詞或 ↻（LiveActivityIntent）也會依 `wantsActivity` 重開 |
| 「定位保活：開啟」後沒有「已生效」，或「⚠️ 定位權限只有『使用 App 期間』又是從背景啟動」 | iOS 沒給定位，只靠無聲音訊 → 即時動態在背景會被擋 | 請使用者把定位改「永遠」 |
| 「耗電：溫度偏燙，…LyricLane CPU X%，網路 N 次…無聲音訊開／關」（每分鐘一行） | 燙的時候 LyricLane 在不在忙。CPU 是 App 本身，不含小工具與系統畫面 | CPU 長期 < 2% 卻很燙 → 熱源多半是無線 CarPlay、充電、導航；CPU 高 → 找是什麼在跑。比較「無聲音訊開」和「關」的溫度，就知道它熱不熱 |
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
