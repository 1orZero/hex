# Hex iOS：Qwen（阿里雲百煉 DashScope，北京）聽寫

2026-11-30，HEX-47。範圍是 `ios-stable` 的 iPhone App 與鍵盤擴充；Mac、`stable` 與 `fork/daily.sh` 都不改。基準是 `origin/ios-stable` 的 `2562a556894d98cddf1b99fb7151c5b581981123`（#52 刪除 SenseVoice 之後）。設計稿是 `docs/design/qwen-dashscope.pen`。

這份計畫寫給實作的 agent。第 2 節的每一項先照「推薦」實作；Derek 選了別的選項時，照該項的「改成別的選項時」修改。遇到計畫沒寫到的設計決定，或同一個問題連續修正 2 次仍失敗，就停下來交回，不要自己猜。

## 1. 結論

- 新增一個雲端辨識服務「Qwen（阿里雲百煉）」，作法照 fork 已有的 Dropline 私人 API：fork 的程式都放在新檔案，upstream 檔案只加 3 個檔、共 5 行的掛勾。
- 使用者在 Hex App 輸入自己的 DashScope API 金鑰與主機（預設北京的 `dashscope.aliyuncs.com`）。金鑰存在 Keychain 的 App Group access group，主 App 和鍵盤都讀得到。
- 模型有兩個，照 Derek Voice Local（DVL）：
  - `qwen-audio-3.1-asr-flash-message`（串流，預設）：錄音中用 WebSocket 把聲音送出，DashScope 回的中間結果直接顯示在鍵盤錄音時的預覽區（upstream 的 `LiveDictationPreviewView`，沒字前顯示「Listening…」）。按 ✓ 後用同一條連線收最後文字，不重送錄音。
  - `qwen3-asr-flash`（整段）：停止後整段送；錄音中每 4 秒把到目前為止的錄音送一次，當作即時文字（Dropline 的作法）。
- 字典：超級熱詞、iPhone 的整份字典清單，加上 Mac 每晚同步到 iPhone 的全部詞（約 249 個）。串流模型收成熱詞（超級熱詞權重 50、其他 5，最多 2,000 個）；Flash 收成 system message（最多 3,000 字元）。
- 失敗時退回 Apple 的辨識，跟 Dropline 一樣；設定頁顯示上次退回的原因。
- 選了 Qwen 時，鍵盤不載入 Parakeet，也不啟動 Apple 的即時辨識。Qwen 與 Dropline 互斥：開一個就關另一個。

## 2. 需要 Derek 決定

Derek 2026-11-30 決定：D1 選 A（只做串流），D2–D10 照推薦。

每一項先列選項與優缺點，最後是推薦。實作照推薦做；Derek 改選時，照「改成別的選項時」調整。

### D1. 用哪個模型

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 只用串流 `qwen-audio-3.1-asr-flash-message` | 即時文字是 DashScope 自己的中間結果，幾百毫秒更新一次；按 ✓ 後不用重送錄音，最後文字最快；錄音長度沒有 178 秒的限制 | 熱詞算進每次聽寫的 input tokens；串流的語言提示只有 `zh`、`en`，沒有 `yue` |
| B. 只用整段 `qwen3-asr-flash` | 跟 DVL 鍵盤的現況一樣（停止後整段送） | 即時文字只能每 4 秒整段重送一次，每次都計整段的秒數，60 秒的錄音約計 480 秒；按 ✓ 後還要等整段辨識（217 秒的錄音 DVL 量到 8 秒） |
| C. 兩個都做，設定頁選模型，預設串流 | 有 DVL 的模型設定；Derek 可以比較兩者 | 程式與測試多一條路徑 |

推薦 C。Derek 要求 DVL 有的設定 iOS 也要有，而 DVL 每個模式都能選這兩個模型；預設用串流，因為即時文字只有它做得好。

改成別的選項時：選 A，拿掉設定頁的「模型」列與 Flash 的程式（`ForkDashScopeFlash`、Flash 的即時文字）；選 B，拿掉「模型」列、`ForkDashScopeLiveTranscriber` 與交接（第 9.3 節），即時文字一律走 Flash 的 4 秒重送。

### D2. 主機欄位

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 固定 `dashscope.aliyuncs.com`，不能改 | 最簡單，不會填錯 | Derek 的 Mac 用的是業務空間主機 `ws-….cn-beijing.maas.aliyuncs.com`；如果他的金鑰只在那個業務空間能用，就無法使用 |
| B. 可以改，只收北京：`dashscope.aliyuncs.com` 或 `<業務空間>.cn-beijing.maas.aliyuncs.com`，預設 `dashscope.aliyuncs.com` | 符合「一樣要用北京 endpoint」；也能填 Mac 上那個業務空間主機 | 多一個欄位；業務空間 ID 填錯時，檢查金鑰的請求照樣回 200（DVL 的 `keys.ts` 有記），要到第一次聽寫才會失敗 |
| C. 照 DVL，也收新加坡 `dashscope-intl.aliyuncs.com` 與其他區域 | 跟 DVL 完全一樣 | 違反「要用北京」 |

推薦 B。

改成別的選項時：選 A，`ForkDashScopeSettings.host` 固定回傳預設值，設定頁拿掉「主機」欄位；選 C，主機檢查改用 DVL 的 regex `^(?:dashscope(?:-intl)?|[a-z0-9-]+\.[a-z0-9-]+\.maas)\.aliyuncs\.com$`。

### D3. 設定放在哪裡

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 首頁「自訂辨識服務」（Dropline）卡片下面一張新卡片，點進去是 Qwen 的設定頁 | 跟 Dropline 放在一起；upstream 只加 2 行（`ContentView.swift`） | 首頁多一張卡片 |
| B. Labs 頁的一張卡片，預設關（SenseVoice 的作法） | 首頁不變 | Captain 的 crew 規則是新功能不放 Labs；設定項目多，Labs 頁會變很長 |
| C. 設定 › 聽寫 › 模型選單裡加一個選項 | 跟本機模型放在同一個選單 | 要改 upstream 的 `SpeechModelChoice` enum 與它的列，每天合併 upstream 時最容易衝突 |

推薦 A。

改成別的選項時：選 B，`ContentView.swift` 不加掛勾，改在 `ios/HEXMobile/Settings/ExperimentsSettingsPage.swift` 最後一張卡片後面加 `ForkDashScopeSettingsCard()`（SenseVoice #39 用過的位置）；選 C，停下來交回，因為這需要重新設計。

### D4. 失敗時要不要退回 Apple

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 退回：同一段錄音交給 Apple 的辨識（鍵盤已載入 Parakeet 時用 Parakeet），設定頁記錄原因 | 聽寫一定有結果；跟 Dropline 一樣 | 退回的文字品質較差，Derek 可能沒注意到是退回的結果 |
| B. 不退回：顯示失敗，錄音留著可以重試 | 不會插入品質較差的文字 | 沒網路時完全不能聽寫 |

推薦 A。沒有網路時仍能聽寫比較重要；設定頁會顯示「上次改用 Apple 辨識：原因（時間）」。

改成別的選項時：選 B，`ForkDashScopeRecognition.recognize` 失敗時拋出 `ForkDashScopeFailure`，不呼叫 `local`；鍵盤顯示 upstream 既有的轉寫失敗訊息。這需要確認鍵盤失敗時錄音是否保留，計畫沒涵蓋，實作前先交回。

### D5. 主 App 的聽寫是否也用 Qwen

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 也用：App 的 Dictate、動作按鈕、控制中心、Siri，以及交給 App 的鍵盤聽寫，停止後整段送 Qwen | 跟 Dropline 一樣，所有聽寫用同一個服務 | App 裡沒有即時文字（upstream 的 App 聽寫本來就沒有） |
| B. 只有鍵盤 | 少改一個 fork 檔 | 沒開 Full Access、或鍵盤把聽寫交給 App 時，會用本機引擎，結果不一致 |

推薦 A。

改成別的選項時：選 B，不改 `ForkDroplineLocalTranscribing.swift`。

### D6. 跟 Dropline 的關係

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 互斥：打開 Qwen 時關掉 Dropline，反之亦然 | 一次聽寫只走一個雲端服務，不會兩邊都計費 | 要改 fork 的 `ForkDroplineSettings`（1 處 setter） |
| B. 兩個都能開，Qwen 先，失敗再 Dropline，最後才本機 | 多一層備援 | 失敗時延遲加倍；兩邊都可能計費 |

推薦 A。

改成別的選項時：選 B，停下來交回，因為兩個服務的即時文字誰優先、退回順序都要重新設計。

### D7. 字典的範圍

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 一律送：超級熱詞、iPhone 整份清單、Mac 同步來的全部詞，不管「設定 › 聽寫 › Custom vocabulary」開關 | Derek 要求「要 accept 那個字典」；Mac 的詞不受 iPhone 清單 100 個的上限限制 | 跟 Hex 本機引擎的行為不同（本機引擎只在開關開著時用字典） |
| B. 跟 Custom vocabulary 開關走，關著時只送超級熱詞 | 跟 Hex 一致 | 那個開關預設關，Derek 沒開就等於沒有字典 |

推薦 A。

改成別的選項時：選 B，第 8 節第 2、3 步只在 `CustomVocabularySettings().isEnabled` 時加入。

### D8. 游標前的文字要不要送（DVL 串流模型的 `context`）

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 不送 | 不必再加 upstream 掛勾；輸入框的文字不離開 iPhone | 少了上下文，專有名詞的準確度可能差一點 |
| B. 照 DVL 送游標前最後 400 字 | 跟 DVL 一樣 | 要在 `KeyboardLocalDictation.swift` 多加一個掛勾，把 `textDocumentProxy` 的文字傳進來；輸入框的內容會送到阿里雲 |

推薦 A。字典已經涵蓋大部分專有名詞。

改成別的選項時：選 B，停下來交回，因為掛勾的位置與內容要另外設計。

### D9. 讀音別名（sounds like）

Mac 的字典有讀音別名，但 `fork/lib/ios.sh` 只把詞本身（`.entries[].term`）抄到 iPhone，DashScope 的熱詞也沒有別名欄位。

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 不送別名 | 不改 `stable` 的 daily.sh | 別名只在 Mac 有用 |
| B. 改 daily.sh 一起匯出別名，在 Flash 的 system message 寫成「詞（可能聽成：別名）」 | 也許能修正常聽錯的詞 | 要改另一個分支；DashScope 沒有說明這種寫法有效，要另外實測 |

推薦 A。Hex 在辨識之後仍會用 iPhone 的字典修正拼字。

### D10. 設計稿跟 Dropline 表單不同的兩處

設計檢查（better-interface）時改了兩處，跟現有的 Dropline 表單不一樣：

| 項目 | 選項 | 推薦 |
|---|---|---|
| 輸入框外框 | A. 加 1pt 的 `textFaint` 外框（對卡片 3.33:1；原本輸入框底色對卡片只有約 1.2:1，看不出邊界）、placeholder 用 `textMuted`（`textFaint` 只有 3.28:1）；B. 照 Dropline，不加外框 | A，只用在 Qwen 的頁面；Dropline 表單這次不改 |
| 「金鑰無效」的文案 | A. 只寫「金鑰無效」；B. 「金鑰無效，請從百煉主控台重新複製」 | A，跟 DVL 的字串一樣；Derek 想要修正方法時改成 B |

換金鑰的方式：先「刪除金鑰」再重新輸入。設定頁不另做「更換金鑰」，因為很少用到。

## 3. 使用者看到的行為

括號裡是設計稿的 frame 名稱。

1. 首頁 Settings 卡片與「自訂辨識服務」（Dropline）卡片下面，多一張卡片：「Qwen（阿里雲百煉）」，右邊是狀態與 `chevron.right`（`home-dark`）。狀態：還沒存金鑰是「新增」，存了而且開著是「使用中」，存了但關著是「已關閉」。
2. 點卡片進入同名的設定頁。
   - 還沒存金鑰（`qwen-setup-dark`）：「API 金鑰」（安全輸入框，placeholder `sk-…`）、「主機」（預填 `dashscope.aliyuncs.com`），下面是「儲存」。金鑰欄空白或主機格式不對時「儲存」停用。
   - 儲存時先用金鑰呼叫 DashScope 確認（第 7 節）。失敗時什麼都不存，顯示錯誤（`qwen-setup-error-dark`）：「金鑰無效」、「這不是北京區域的 DashScope 主機」、「無法連線到 DashScope，請稍後再試」或「無法存入鑰匙圈（狀態碼）」。成功後存進 Keychain、打開「使用 Qwen 辨識」、關掉 Dropline，頁面換成已設定的樣子。
   - 已存金鑰（`qwen-settings-dark`）：
     - 「使用 Qwen 辨識」開關。
     - 「辨識」：模型（選單：「Qwen-Audio 3.1 串流」、「Qwen3-ASR-Flash」，`qwen-settings-model-menu-dark`）、語言（選單：自動、國語、粵語、英文）、「過濾語氣詞並潤色」開關（模型是 Flash 時停用並顯示關）。
     - 「熱詞」：字典（右邊顯示會送出的詞數，例如「249 個詞」，不能點）、超級熱詞（輸入框，placeholder「逗號分隔，最多 50 個」）、預編譯熱詞 ID（輸入框；模型是 Flash 時停用）。
     - 「連線」：主機（可編輯）、API 金鑰「已儲存」；有退回紀錄時多一列「上次改用 Apple 辨識：原因（時間）」，時間用 `relative(presentation: .named)` 與 `zh_Hant_TW`，跟 Dropline 卡片一樣。
     - 「刪除金鑰」：先跳確認「刪除 Qwen 的 API 金鑰？」，按「刪除金鑰」後刪 Keychain 與所有 `fork.dashscope.*` 設定。
3. 鍵盤（開了 Full Access，「設定 › 聽寫 › Show what I say」開著，選了 Qwen）：
   - 按下聽寫後，按鍵區換成預覽，沒字前是灰色的「Listening…」（`kb-listening-light`／`kb-listening-dark`）。
   - DashScope 回中間結果後，預覽顯示文字：已結束的句子用一般字色，還在說的句子用淡色（`kb-live-light`／`kb-live-dark`）。這是 upstream 既有的顯示方式，鍵盤畫面不改。
   - 按 ✓ 後文字留著，✓ 換成轉圈（`kb-finishing-light`／`kb-finishing-dark`），最後文字回來後照 Hex 原本的步驟處理並插入。
4. 「Show what I say」與「Type as I speak」都關時，錄音中不連線，停止後整段送（第 9.4 節）。

設定頁的細節照設計稿：輸入框是 `layer02` 底、`controlRadius` 圓角、1pt `textFaint` 外框（D10），placeholder 用 `textMuted`；錯誤訊息放在出錯的欄位正下方，13pt `danger`，該欄外框同時改成 `danger`。「主機」在已設定的頁面是靠右的 `TextField`（值用 `textMuted`），點了就能編輯；「API 金鑰：已儲存」與「字典」是純文字，不能點。

新的介面字串都是正體中文，用 `Text(verbatim:)` 寫死，跟 Dropline 卡片一樣，不進 `Localizable.xcstrings`。版面用 `ios/HEXMobile/SettingsComponents.swift` 的 `SettingsCard`、`SettingsSectionHeader`、`SettingsDivider`、`SettingsToggleRow`、`SettingsMenuValue`；顏色只用 `HexTheme` 的 token。主 App 只有深色（`HexTheme` 是固定色），所以設定頁的設計稿只有深色。

## 4. 資料流

```mermaid
flowchart TD
    Mic[鍵盤錄音 KeyboardLocalDictation] -->|PCM 每段| Live[KeyboardLiveDictation.append]
    Mic -->|同一段 PCM| File[keyboard-id.wav]
    Live -->|掛勾：resolve 第一行| Src{ForkDashScopeLiveWords.source}
    Src -->|串流模型| Stream[ForkDashScopeLiveTranscriber<br/>16 kHz s16le → WebSocket]
    Src -->|Flash 模型| Drafts[ForkDroplineLiveTranscriber<br/>每 4 秒整段 → Flash]
    Stream -->|result-generated| Text[LiveTranscript settled + tentative<br/>轉正體]
    Drafts -->|choices content| Text
    Text --> Preview[LiveDictationPreviewView<br/>Listening… → 文字]
    Stop[按 ✓：finishRecording] -->|sink.stopLive| Park[串流送 finish-task<br/>ForkDashScopeHandoff.park]
    Stop -->|掛勾：KeyboardTranscription 第一行| Final{ForkKeyboardDashScope.transcribe}
    Park -->|涵蓋整段錄音| Final
    File -->|沒有串流或沒涵蓋| Whole[整段送：串流新連線 opus 或 Flash HTTP]
    Whole --> Final
    Final -->|成功：轉正體| Pipeline[DictationPipeline → 插入]
    Final -->|失敗：記原因、回 nil| Apple[Parakeet（已載入時）或 Apple 辨識]
    Apple --> Pipeline
```

主 App 的聽寫沒有即時文字：`DictationController.finishRecording()` 經 `transcribePreferringDropline` 進到 `ForkDashScopeRecognition.recognize`，整段送，失敗時用 App 目前的本機引擎。

## 5. 檔案

### 5.1 新增（都是 fork 檔，不會跟 upstream 衝突）

每個檔案低於 800 行。`ios/project.yml` 用資料夾當 sources，所以不用改：`ios/HEXShared/Fork/` 編進 App 與鍵盤，`ios/HEXKeyboard/Fork/` 只進鍵盤，`ios/HEXMobile/Fork/` 只進 App，`ios/HEXMobileTests/Fork/` 進測試。測試的 host 是 App，所以要測的邏輯都放在 `HEXShared/Fork/`。

| 檔案 | 內容 |
|---|---|
| `ios/HEXShared/Fork/ForkDashScopeSettings.swift` | `ForkDashScopeSettings`（App Group 的設定，第 6 節）、`ForkDashScopeModel`、`ForkDashScopeLanguage`、`ForkDashScopeHost.normalized(_:)` 與 `isBeijing(_:)`、`ForkDashScopeSecretStore` protocol、`ForkDashScopeKeychain`（第 7 節） |
| `ios/HEXShared/Fork/ForkDashScopeRequests.swift` | 純函式，從 DVL `ios/DerekVoiceHostSupport/Services/Device/DashScope.swift` 移植：`flashBody`、`runTask`、`finishTask`、`hotwords`（權重）、`terms`（system message）、`isEcho`、`join`、`Sentences`（加上未結束的句子）、`errorMessage`、`superWords(_:)` 的切分 |
| `ios/HEXShared/Fork/ForkDashScopeClient.swift` | `ForkDashScopeFailure`（第 11 節）、`ForkDashScopeAnswer`、`checkKey`（`GET /compatible-mode/v1/models`）、`ForkDashScopeFlash.recognize`（HTTP，用既有的 `ForkDroplineHTTP`／`ForkDroplineURLSession`）、`ForkDashScopeSocket` protocol 與 `URLSessionWebSocketTask` 的實作、`ForkDashScopeRun` actor（一個 run-task 的 WebSocket，從 DVL 的 `DashScopeRun` 移植，加上中間結果的 callback） |
| `ios/HEXShared/Fork/ForkDashScopeVocabulary.swift` | 組字典（第 8 節）；讀 `ForkMacVocabulary.copyURL` 的 `{"terms": [...]}` |
| `ios/HEXShared/Fork/ForkDashScopeRecognition.swift` | 入口：`recognize(_:hints:budget:local:)`（App 與鍵盤共用，含交接與整段送）、`save(key:host:)`、`updateHost(_:)`、`remove()`、`ForkDashScopeHandoff`（第 9.3 節）、`ForkDashScopeNoSpeech: NoSpeechError` |
| `ios/HEXShared/Fork/ForkDashScopeLiveWords.swift` | `ForkDashScopeLiveWords.source(sampleRate:)`、`ForkDashScopeLiveTranscriber: LiveTranscriptSource`（串流）；模型是 Flash 時回傳 `ForkDroplineLiveTranscriber`，`send` 用 Flash |
| `ios/HEXKeyboard/Fork/ForkKeyboardDashScope.swift` | 鍵盤的入口，照 `ForkKeyboardDropline.swift` |
| `ios/HEXMobile/Fork/ForkDashScopeSettingsCard.swift` | 首頁的卡片（`SettingsCard` 裡一個 `NavigationLink`，destination 是 `ForkDashScopePage()`；狀態用 `UserDefaults.didChangeNotification` 重讀，照 Dropline 卡片） |
| `ios/HEXMobile/Fork/ForkDashScopePage.swift` | 設定頁（第 3 節第 2 點） |
| `ios/HEXMobileTests/Fork/ForkDashScopeTests.swift` | 單元測試（第 13.1 節） |
| `ios/HEXMobileTests/Fork/ForkDashScopeLiveTranscriberTests.swift` | 用假的 socket 測即時文字與交接 |
| `ios/HEXMobileTests/Fork/ForkDashScopeLiveAPITests.swift` | 有金鑰才跑的 live 測試（第 13.2 節） |
| `docs/design/qwen-dashscope.pen` | 設計稿（已在這個分支） |

### 5.2 修改既有的 fork 檔

| 檔案 | 改動 |
|---|---|
| `ios/HEXMobile/Fork/ForkDroplineLocalTranscribing.swift` | `transcribePreferringDropline` 的開頭：`ForkDashScopeSettings().isSelected` 時改走 `ForkDashScopeRecognition().recognize(audioURL, hints: vocabulary, budget: .seconds(25)) { try await self.transcribe(audioURL, vocabulary: vocabulary) }`，`.dashScope(answer)` 回 `answer.spokenText()`，`.local(text, _)` 回 `text`；其他情況照原本的 Dropline 程式。檔頭註解改成「Dropline 或 Qwen」。這樣 `DictationController.swift` 的掛勾不用動。 |
| `ios/HEXShared/Fork/ForkDroplineSettings.swift` | `isEnabled` 的 setter：`newValue` 是 `true` 時先 `ForkDashScopeSettings(defaults: defaults).isEnabled = false`（D6 互斥）。`ForkDashScopeSettings.isEnabled` 的 setter 反過來做同樣的事；只有設成 `true` 時才動對方，所以不會互相呼叫不停。 |
| `FORK.md` | 第 18 節的內容。 |

### 5.3 upstream 檔案的掛勾（3 個檔、+5 行，0 行刪除）

行號以 `2562a556` 為準。每一行都加在現有 Dropline 掛勾的旁邊，合併時可以一起看。

1. `ios/HEXKeyboard/KeyboardLiveDictation.swift`，`resolve()`，在第 108 行 `if let source = ForkDroplineLiveWords.source(sampleRate: sampleRate) { attach(source); return }` 之前加一行：

   ```swift
           if let source = ForkDashScopeLiveWords.source(sampleRate: sampleRate) { attach(source); return }
   ```

2. `ios/HEXKeyboard/KeyboardParakeet.swift`，`KeyboardTranscription.transcribe(_:hints:audioSeconds:)`，在第 422 行 `if let dropline = try await ForkKeyboardDropline.transcribe(url, hints: hints) { return dropline }` 之前加一行：

   ```swift
           if let qwen = try await ForkKeyboardDashScope.transcribe(url, hints: hints) { return qwen }
   ```

3. `ios/HEXKeyboard/KeyboardParakeet.swift`，`warmUp(memoryWarned:)`，在第 80 行 `if ForkDroplineSettings().isSelected { return }` 之後加一行：

   ```swift
           if ForkDashScopeSettings().isSelected { return }
   ```

4. `ios/HEXMobile/ContentView.swift`，`homeView`，在第 316 行 `ForkDroplineSettingsCard()` 之後加一個空行和一行：

   ```swift

                   ForkDashScopeSettingsCard()
   ```

不加掛勾的地方與原因：

- `DictationController.swift`：沿用 `transcribePreferringDropline` 掛勾（5.2）。
- `KeyboardLocalDictation.swift` 的 `ForkDroplineRecognition.prepare()`：Qwen 不需要開始錄音時的準備；串流在第一段聲音進來時才連線。互斥之後，選了 Qwen 時 Dropline 的 `prepare` 因為 `isEnabled` 是 false 而什麼都不做。
- `ForkDroplineLiveWords.source` 不改成也回傳 Qwen：`ForkDroplineLiveTests` 用它回傳的具體型別，改回傳型別會動到既有測試。

交付前執行 `git diff origin/ios-stable --stat -- ios/HEXKeyboard ios/HEXMobile ios/HEXShared ios/HEXWidgets ios/HEXActivity ios/project.yml`，確認 fork 資料夾以外只有上面 3 個檔、5 行新增、0 行刪除。

## 6. 設定的 key 與預設值

都存在 App Group 的 `UserDefaults(suiteName: KeyboardBridge.appGroup)`，App 與鍵盤共用。金鑰不在這裡（第 7 節）。

| Key | 型別 | 預設 | 用途 |
|---|---|---|---|
| `fork.dashscope.enabled` | Bool | `false` | 「使用 Qwen 辨識」。存金鑰成功時設成 `true`。設成 `true` 時把 `ForkDroplineSettings().isEnabled` 設成 `false`。 |
| `fork.dashscope.host` | String | 未設時讀 `dashscope.aliyuncs.com` | 主機，存的是 `ForkDashScopeHost.normalized` 的結果（小寫、去掉 `https://`、`wss://` 與路徑）。 |
| `fork.dashscope.model` | String | `qwen-audio-3.1-asr-flash-message` | `ForkDashScopeModel.stream` 或 `.flash`（`qwen3-asr-flash`）。讀到不認得的值時用預設。 |
| `fork.dashscope.language` | String | `auto` | `auto`、`zh`、`yue`、`en`（顯示為自動、國語、粵語、英文）。 |
| `fork.dashscope.superWords` | String | `""` | 超級熱詞，以 `,`、`，`、`、` 或換行分隔，去空白、去重複、保留順序，最多 50 個。 |
| `fork.dashscope.vocabularyID` | String | `""` | 預編譯熱詞列表的 ID，只給串流模型；去空白後是空字串就不帶。列表要先在 DashScope 用 `POST /api/v1/services/audio/asr/customization` 建好（`target_model` 是串流模型），App 只帶 ID。 |
| `fork.dashscope.disfluencyRemoval` | Bool | `false` | 「過濾語氣詞並潤色」，只給串流模型（`disfluency_removal_enabled`）。 |
| `fork.dashscope.fallbackReason` | String | 無 | 上次退回本機的原因（第 11 節的字串）。 |
| `fork.dashscope.fallbackAt` | Double | 無 | 上次退回的時間（`timeIntervalSince1970`）。 |

`ForkDashScopeSettings.isSelected` 等於 `isEnabled && host != nil`，跟 Dropline 一樣不讀 Keychain（`warmUp` 每次鍵盤出現都會呼叫）。`clear()` 移除上面全部的 key。

主機檢查（D2 推薦 B）：`normalized` 之後要符合 `^(?:dashscope|[a-z0-9-]+\.cn-beijing\.maas)\.aliyuncs\.com$`。不符合時顯示「這不是北京區域的 DashScope 主機」。

DVL 的設定與這裡的對照：主機、語言、超級熱詞、預編譯熱詞 ID、過濾語氣詞並潤色、模型（DVL 是每個模式各選一個，Hex 沒有模式，所以只有一個）。DVL 的「技術字典」（內建約 1,900 字的 `RECOGNITION_NAMES`）Hex 沒有，改用 Mac 同步來的字典。

## 7. 金鑰與 Keychain

- Generic password：service `anomaly.hex.fork.dashscope`、account `api-key`、access group `KeyboardBridge.appGroup`、`kSecAttrAccessibleAfterFirstUnlock`。寫法照 `ForkDroplineKeychain`：App Group 同時是 Keychain 的 access group，不需要新增 entitlement；模擬器的未簽章建置沒有 App Group entitlement，回 `errSecMissingEntitlement` 時改用 App 自己的 item（只在 `targetEnvironment(simulator)`）。`ForkDroplineKeychain` 本身不改。
- 儲存（`ForkDashScopeRecognition.save(key:host:)`）：
  1. 去掉金鑰頭尾空白；主機 `normalized` 並檢查是北京，不是就拋 `invalidHost`，不送請求。
  2. `GET https://<主機>/compatible-mode/v1/models`，header `Authorization: Bearer <金鑰>`，逾時 10 秒，用 ephemeral session（`ForkDroplineURLSession`），金鑰不會進磁碟快取。這個請求不花額度（DVL 的 `keys.ts`）。
  3. 200：寫 Keychain、寫 `host`、`isEnabled = true`。401 或 403：拋 `invalidKey`，什麼都不存。其他狀態或網路錯誤：拋 `unavailable`，什麼都不存。Keychain 寫入失敗：拋 `keychain(status)`。
- 改主機（已存金鑰時，按完成或離開欄位）：跟目前的主機一樣就不送；不同時用 Keychain 的金鑰重做第 2 步，成功才寫入；失敗時欄位下方顯示錯誤，設定保留原本的主機。同一時間只送一個請求。
- 刪除：刪 Keychain item、`settings.clear()`、清掉交接中的串流。
- 鍵盤要開 Full Access 才讀得到金鑰（App Group 與共用 Keychain 都要 Full Access）。沒有時讀到 nil，見第 12 節。
- 金鑰不出現在 log、錯誤訊息、測試輸出或設定頁上（設定頁只顯示「已儲存」）。

## 8. 字典怎麼轉

`ForkDashScopeVocabulary.words(hints:)` 依序串起來，去掉頭尾空白與空字串，以小寫比對去重複，保留第一次出現的位置：

1. 超級熱詞（第 6 節的切分，最多 50 個）。
2. `CustomVocabularySettings().terms`：iPhone 的整份清單（最多 100 個；包含 Mac 前 90 個詞與 iPhone 自己加的詞），不管 Custom vocabulary 開關（D7 推薦 A）。
3. Mac 的全部詞：讀 `ForkMacVocabulary.copyURL`（App Group 的 `Library/fork-mac-vocabulary.json`，`{"terms": [...]}`）。檔案不存在或讀不了時略過。這份檔案每晚由 `fork/lib/ios.sh` 的 `ios_vocabulary` 寫入，只有詞本身，沒有讀音別名（D9）。
4. `hints`：呼叫端傳進來的辨識提示（App 是 `vocabulary` 參數，鍵盤是 `preferences.recognitionHints`），包含 Learn how I type 學到的詞。

轉成請求：

- 串流（run-task 的 `parameters.vocabulary`，物件，詞對權重）：超級熱詞權重 50；其他權重 5；總數最多 2,000 個，超過的捨棄。熱詞會算進每次聽寫的 input tokens（DVL 2026-11-15 量過）。`fork.dashscope.vocabularyID` 有值時另外帶 `vocabulary_id`；即時熱詞加上預編譯列表超過 2,000 個時，由 DashScope 自己挑。
- Flash（system message）：同一份清單用 `", "` 連起來，最多 3,000 個字元（Swift 的 `count`），放不下時從那個詞起都不放。content 一定要是 `[{"type": "text", "text": "…"}]`；純字串會回 HTTP 400。
- Flash 的回答如果只是把字典詞照順序吐回來（DVL 的 `isEcho`：連續三個以上的字典詞，或字典開頭的兩個詞），當作沒有說話（`ForkDashScopeNoSpeech`）。

設定頁「字典」列顯示 `words(hints: [])` 的個數，最多顯示到 2,000。

## 9. 即時文字與最後文字

### 9.1 串流模型（預設）

`ForkDashScopeLiveWords.source(sampleRate:)`（`@MainActor`）在這些情況回 nil，鍵盤照原本的路徑走：`isSelected` 是 false、Keychain 沒有金鑰、capture 的 sample rate 無法轉成 16 kHz（`ForkDroplineResampler(from:)` 回 nil）。模型是 Flash 時改回傳第 9.2 節的 transcriber。

`ForkDashScopeLiveTranscriber`：

- `append(_ pcm: Data)`：PCM 是 capture 的 16-bit 單聲道。不是 16 kHz 時用 `ForkDroplineResampler` 轉成 16 kHz，再轉成 s16le 的 `Data`，累計樣本數（`fedSamples`），交給 `ForkDashScopeRun.send`。第一段進來時才建立 run：`format: "pcm"`、`sample_rate: 16000`，送 run-task；task-started 之前的聲音先排在 run 裡。
- 連線與 task-started 合計 10 秒沒好就算逾時。
- 每個 `result-generated` 事件更新 `Sentences`：`sentence_end` 為 true 的句子依 `sentence_id` 存進已結束；沒結束的句子記成目前的中間句（同一個 id 結束時清掉）；`heartbeat` 為 true 的事件略過。每次更新後在 MainActor 呼叫 `onUpdate(LiveTranscript(settled: 正體(join(已結束)), tentative: 正體(中間句)))`。`join` 照 DVL：前一句以 ASCII 字母、數字或標點結尾，下一句以 ASCII 字母或數字開頭時，中間補一個空格。
- 正體轉換用 `ForkDroplineClient.traditionalChinese`（第 14 節），在 run 的 actor 上做，不在 MainActor。建立 transcriber 時在背景先轉一次「测试」，讓 ICU 的字表先載入（DVL 量到第一次約 0.7 秒）。
- run 失敗（任何 `ForkDashScopeFailure`）時，在 MainActor 呼叫一次 `onFailure(failure.reason)`。`KeyboardLiveDictation.giveUp` 會停掉 source；畫面上已有的字會留著，沒有字時預覽收起、按鍵回來。
- `stop()`（`KeyboardLiveDictation.stop()` 在錄音停止、放棄或收到記憶體警告時呼叫）：設 `onUpdate = nil`，不再收聲音。run 已建立時送 finish-task，建立一個 Task 等 task-finished（最多 10 秒），連同 `fedSeconds = fedSamples / 16000` 交給 `ForkDashScopeHandoff.shared.park(...)`。run 沒建立時（一段聲音都沒有）什麼都不做。

### 9.2 Flash 模型

`ForkDashScopeLiveWords.source` 回傳 `ForkDroplineLiveTranscriber(sampleRate:) { chunks in ... }`。每 4 秒把到目前為止的錄音送一次、超過 180 秒不再送、上一個請求還沒回來時跳過，這些都是那個 class 既有的規則。`send` 的內容：`ForkDroplineAudio.encoded(chunks:)` 編成 Ogg Opus，用 `ForkDashScopeFlash.recognize` 送（逾時 10 秒，不重試），回 `ForkDroplineAnswer(text: 正體(text), language: nil)`。錯誤要換成 `ForkDroplineFailure`，讓那個 class 判斷要不要停：401／403 → `.unauthorized`，429 → `.http(status: 429)`，錄音太長 → `.tooLong`，沒有金鑰 → `.notConfigured`，其他 → `.network`。草稿不記退回原因，也不跑本機引擎。Flash 的最後文字一律整段送（9.4），草稿不影響最後文字。

### 9.3 交接（`ForkDashScopeHandoff`，`@MainActor final class`，`shared`）

- `park(_ parked: Parked)`：`Parked` 有 `answer: Task<ForkDashScopeAnswer, Error>`、`fedSeconds: Double`、`at: ContinuousClock.Instant`。已經有一個時先 cancel 舊的再換。15 秒後還沒被拿走就 cancel 並清掉（使用者按 ✕ 取消聽寫時會這樣）。
- `take(maxAge: .seconds(5)) -> Parked?`：拿走並清掉；超過 5 秒的不算。

順序依據：`KeyboardLocalDictation.finishRecording(jobID:)` 先呼叫 `sink.stopLive()`（約第 1030 行），再呼叫 `KeyboardTranscription.transcribe`（約第 1065 行），所以 park 一定在 take 之前。

### 9.4 最後文字（`ForkDashScopeRecognition.recognize`）

輸入：錄音檔 `url`、`hints`、`budget`（鍵盤 20 秒，App 25 秒）、`local`（本機引擎）。回傳 `ForkDashScopeResult<Local>`：`.dashScope(ForkDashScopeAnswer)` 或 `.local(Local, fallback: ForkDashScopeFailure?)`。

1. 不是 `isSelected` 時直接回 `.local(try await local(), fallback: nil)`。
2. Keychain 沒有金鑰或 `host` 是 nil：失敗 `notConfigured`。
3. 串流模型：`await ForkDashScopeHandoff.shared.take()`。拿到時，用 `AVAudioFile(forReading: url)` 算錄音秒數（`length / fileFormat.sampleRate`）。`fedSeconds >= 錄音秒數 - 0.5` 時等 `answer`：
   - 成功：用它。
   - 失敗是 401、403、429、`taskFailed` 或 cancel：不重送，當作失敗。
   - 其他失敗（逾時、網路、`invalidResponse`、其他 HTTP）：記一行 log，走第 4 步。
   沒拿到，或 `fedSeconds` 不夠（中途放棄或記憶體警告），也走第 4 步。
4. 整段送，時間用剩下的 `budget`：
   - `audio = ForkDroplineAudio.encodedRecording(at: url)`（16 kHz、24 kbit/s 的 Ogg Opus，長停頓已縮短）。拋 `ForkDroplineFailure.tooLong` 時換成 `tooLong`，其他錯誤換成 `encoding`。
   - 串流模型：新的 run，`format: "opus"`、`sample_rate: 16000`，task-started 後把 Ogg 每 3,200 bytes 一段送出，不照即時速度；送完 finish-task，等 task-finished。
   - Flash：`ForkDashScopeFlash.recognize`（第 10.1 節）。
5. 成功：文字用 `ForkDroplineClient.traditionalChinese` 轉一次，回 `.dashScope`。空字串時呼叫端拋 `ForkDashScopeNoSpeech`（`meansNoSpeech` 為 true），聽寫安靜結束，不退回本機。
6. 失敗：呼叫端被取消時拋 `CancellationError`；其他情況 `settings.recordFallback(failure.reason, at: now)`、記一行 log，回 `.local(try await local(), fallback: failure)`。

鍵盤入口 `ForkKeyboardDashScope.transcribe(_ url: URL, hints: [String]) async throws -> (String, SpeechLanguage, String)?`：

- 呼叫 `recognize(url, hints: hints, budget: .seconds(20), local: {})`；`.local` 時回 nil，`KeyboardTranscription` 接著用 Parakeet（這個鍵盤行程已載入時）或 Apple 的辨識。
- `.dashScope(answer)` 時回 `(answer.spokenText(), SpeechLanguage(locale: Locale(identifier: LanguageSettings().effectiveDictationLanguage ?? Locale.preferredLanguages.first ?? "en-US"), module: .speech), engine)`。`engine` 是 `"Qwen-Audio 3.1 串流 (keyboard)"` 或 `"Qwen3-ASR-Flash (keyboard)"`。之後 Hex 照原本的步驟（修正、字典拼字、風格、整理、翻譯）處理文字，跟 Dropline 一樣。

## 10. 請求格式

範例裡的金鑰與業務空間都是假的。

### 10.1 `qwen3-asr-flash`

```http
POST https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions
Authorization: Bearer sk-qa-0000000000000000
Content-Type: application/json
```

```json
{
  "model": "qwen3-asr-flash",
  "stream": false,
  "messages": [
    {"role": "system", "content": [{"type": "text", "text": "qa-超級熱詞, Dropline, Capy Agent, Cloudflare"}]},
    {"role": "user", "content": [{"type": "input_audio", "input_audio": {"data": "data:audio/ogg;base64,T2dnUw..."}}]}
  ],
  "asr_options": {"enable_itn": true, "language": "zh"}
}
```

- 沒有字典時不帶 system message。語言是 `auto` 時 `asr_options` 不帶 `language`。
- data URI 超過 10 MB 時不送，失敗 `tooLong`。
- 等待時間：`min(10 秒 + Ogg bytes / 30 毫秒, 剩下的 budget)`。HTTP 502、503、504 或網路錯誤，而且剩下 5 秒以上時重試一次。
- 回答取 `choices[0].message.content`。`finish_reason` 是 `length`，或 `usage.completion_tokens` 大於等於 4,095 時，當作 `invalidResponse`（模型在重複；DVL 量過這時 `finish_reason` 仍可能是 `stop`）。HTTP 400 而且錯誤訊息含 `audio is too long` 時是 `tooLong`。
- 錯誤訊息取 body 的 `error.message`，沒有時取 `message`；只放在 `ForkDashScopeFailure.http` 裡給測試看，不寫進 log 與設定頁。

### 10.2 `qwen-audio-3.1-asr-flash-message`

連線：`wss://<主機>/api-ws/v1/inference`，header `Authorization: Bearer <金鑰>`。握手失敗時，用 `URLSessionWebSocketTask.response` 的狀態碼判斷 401、403、429；其他是 `network`。

run-task（text frame）：

```json
{
  "header": {"action": "run-task", "task_id": "<小寫 uuid>", "streaming": "duplex"},
  "payload": {
    "task_group": "audio", "task": "asr", "function": "recognition",
    "model": "qwen-audio-3.1-asr-flash-message",
    "parameters": {
      "format": "pcm",
      "sample_rate": 16000,
      "intermediate_result_enabled": true,
      "heartbeat": true,
      "keep_dialect": true,
      "disfluency_removal_enabled": false,
      "vocabulary": {"qa-超級熱詞": 50, "Dropline": 5, "Capy Agent": 5},
      "vocabulary_id": "vocab-qa-0000",
      "language_hints": ["zh"]
    },
    "input": {}
  }
}
```

- `vocabulary` 空的時候不帶；`vocabulary_id` 沒設時不帶。
- `language_hints` 只在語言是 `zh` 或 `en` 時帶；`yue` 與 `auto` 不帶（串流模型沒有 `yue`）。
- `keep_dialect` 一律是 `true`：粵語照粵語寫。DVL 實測 `false` 只在沒帶熱詞、語言提示與潤色時才會把粵語寫成國語，而這裡一定帶字典。
- `input` 一律是空物件（D8 推薦 A，不送 `context`）。
- 錄音中：binary frame，16 kHz s16le 單聲道，每段照 capture 給的大小送。整段重送時 `format` 是 `opus`，每 3,200 bytes 一段。
- 停止：`{"header": {"action": "finish-task", "task_id": "<同一個>", "streaming": "duplex"}, "payload": {"input": {}}}`。task-started 還沒來時，等它來了再送。
- 事件（`header.event`）：`task-started`、`result-generated`（`payload.output.sentence`：`sentence_id`、`text`、`sentence_end`、`heartbeat`）、`task-finished`（`payload.usage` 只記在 log）、`task-failed`（`header.error_code`、`header.error_message`）。最後文字是所有已結束的句子依 `sentence_id` 排序後 `join`。

## 11. 錯誤、逾時與退回

`ForkDashScopeFailure` 與 `reason`（設定頁「上次改用 Apple 辨識：」後面接的字）：

| case | 來源 | `reason` | 即時文字 | 最後文字 |
|---|---|---|---|---|
| `notConfigured` | 沒有金鑰或主機 | 找不到 API 金鑰 | 不開始 | 退回 |
| `keyRefused(status)` | HTTP 或握手 401、403 | 金鑰被拒（HTTP 401） | 停止 | 退回，不重送 |
| `rateLimited` | 429 | 請求太頻繁（HTTP 429） | 停止 | 退回，不重送 |
| `taskFailed(code)` | 串流的 task-failed | DashScope 錯誤（`code`） | 停止 | 退回，不重送 |
| `http(status)` | 其他 HTTP 狀態 | HTTP `status` | 停止 | 有交接時整段重送一次，否則退回 |
| `timeout` | 超過等待時間 | 逾時 | 停止 | 同上 |
| `network` | 連不上、斷線 | 網路錯誤 | 停止 | 同上 |
| `invalidResponse` | 回答格式不對或停在輸出上限 | 回應格式錯誤 | 停止 | 同上 |
| `tooLong` | 錄音超過上限 | 錄音超過上限 | 停止 | 退回 |
| `encoding` | Ogg 編碼失敗 | 編碼失敗 | 不適用 | 退回 |

設定頁儲存時的錯誤另外是 `ForkDashScopeSetupError`：`invalidHost`（這不是北京區域的 DashScope 主機）、`invalidKey`（金鑰無效）、`unavailable`（無法連線到 DashScope，請稍後再試）、`keychain(status)`（無法存入鑰匙圈（`status`））。

逾時一覽：

| 項目 | 時間 |
|---|---|
| 存金鑰、改主機的檢查請求 | 10 秒 |
| 串流連線到 task-started | 10 秒 |
| 停止後等交接中的 task-finished | 10 秒（同時受 budget 限制） |
| 鍵盤最後文字的總時間（`budget`） | 20 秒（DVL 的 `recognitionBudget`） |
| App 最後文字的總時間 | 25 秒 |
| Flash 的單次等待 | `10 秒 + bytes / 30 毫秒`，不超過剩下的 budget |
| Flash 即時草稿 | 10 秒，不重試 |
| 交接沒被拿走 | 15 秒後 cancel |

## 12. 沒有網路、沒開 Full Access

- 沒有網路：`URLSession` 很快回 `notConnectedToInternet`，算 `network`。錄音中第一次連線失敗就呼叫 `onFailure`，沒有字時預覽收起、按鍵回來；停止後整段送也失敗，退回 Apple 的辨識，文字照常插入，設定頁顯示「上次改用 Apple 辨識：網路錯誤（…）」。不事先檢查網路狀態，因為失敗很快，而且 `NWPathMonitor` 的結果不一定準。
- 沒開 Full Access：鍵盤讀不到 App Group 的設定與 Keychain，`isSelected` 是 false、金鑰是 nil，所以 `ForkDashScopeLiveWords.source` 與 `ForkKeyboardDashScope.transcribe` 都回 nil，鍵盤照 upstream 既有的行為走。upstream 的鍵盤沒有 Full Access 時本來就不能自己聽寫，會交給 Hex App，而 App 的聽寫會用 Qwen（D5）。不另外加提示。
- iPhone 鎖定：Keychain 的 item 是 `AfterFirstUnlock`，開機後解鎖過一次就讀得到。

## 13. 測試

### 13.1 單元測試（`ForkDashScopeTests`、`ForkDashScopeLiveTranscriberTests`）

測試資料的詞與 ID 都加 `qa-` 前綴。

1. 主機：`normalized` 去掉 scheme、路徑並轉小寫；北京檢查接受 `dashscope.aliyuncs.com`、`ws-qa123.cn-beijing.maas.aliyuncs.com`，拒絕 `dashscope-intl.aliyuncs.com`、`ws-qa.ap-southeast-1.maas.aliyuncs.com`、`evil.aliyuncs.com.example.com`、`ws-1.cn-beijing.maas.aliyuncs.com:8443` 與空字串。
2. 設定：預設值；未知的 `model` 讀成串流；`isSelected`；`clear()`；Qwen 與 Dropline 互斥（打開一個，另一個變關）。
3. 超級熱詞切分：半形逗號、全形逗號、頓號、換行；去重複；最多 50 個。
4. 字典：順序（超級、iPhone 清單、Mac 檔、hints）、不分大小寫去重複、Mac 檔第 91 個之後的詞也在、Mac 檔不存在時略過、Custom vocabulary 開關關著仍會送。
5. `hotwords`：超級 50、其他 5、上限 2,000。`terms`：`", "` 連接、上限 3,000 字元、超級熱詞在前。
6. `flashBody`：content 是陣列；`auto` 不帶 `language`；沒有字典時沒有 system message。
7. `runTask`：參數全部欄位；`language_hints` 只在 `zh`、`en`；`vocabulary_id` 只在有設時；`disfluency_removal_enabled` 跟設定；`input` 是空物件。`finishTask` 的形狀。
8. `Sentences`：中間句與已結束句；heartbeat 略過；`join` 的空格規則；結果轉成 `LiveTranscript` 的 settled 與 tentative，而且經過正體轉換（「软件」→「軟件」）。
9. `isEcho`；Flash 停在輸出上限算 `invalidResponse`；HTTP 400 `audio is too long` 算 `tooLong`。
10. 失敗對照：每個 case 的 `reason`；哪些停止即時文字；哪些交接後重送。
11. 儲存：用假的 HTTP 與假的 `ForkDashScopeSecretStore`。200 才存金鑰、主機與 `isEnabled`；401 拋 `invalidKey` 而且什麼都沒存；500 與網路錯誤拋 `unavailable`；主機不是北京時不送請求。
12. 即時文字（假的 `ForkDashScopeSocket`）：48 kHz 的 PCM 轉成 16 kHz 送出；task-started 之前的聲音有排隊；`onUpdate` 收到 settled 與 tentative；socket 失敗時 `onFailure` 只呼叫一次；`stop()` 送 finish-task 並 park。
13. 交接：涵蓋整段時用 park 的結果，不重送；`fedSeconds` 不夠時整段重送（假 socket 收到 `format: "opus"`）；park 的結果是 401 時不重送並退回；超過 5 秒的 park 不拿；15 秒沒拿走會 cancel。
14. 退回：失敗時呼叫 `local` 並記錄原因；空字串回 `ForkDashScopeNoSpeech`；cancel 時拋 `CancellationError` 而且不記退回。

### 13.2 有金鑰才跑的 live 測試（`ForkDashScopeLiveAPITests`）

環境變數沒設時用 `XCTSkip` 跳過。`xcodebuild` 只把 `TEST_RUNNER_` 開頭的變數傳給測試，測試裡讀的是去掉前綴的名稱：`DASHSCOPE_API_KEY`、`DASHSCOPE_HOST`（沒設時 `dashscope.aliyuncs.com`）、`DASHSCOPE_LIVE_WAV`（16 kHz 單聲道 16-bit WAV 的絕對路徑）。測試印出耗時、字數、`usage` 與 `phys_footprint`，不印金鑰。

1. Flash：整段 WAV → 有字。
2. 串流：用 `ForkDashScopeLiveTranscriber` 照即時速度送（每 100 毫秒 3,200 bytes），至少收到一次 `onUpdate`；`stop()` 後經交接拿到最後文字，沒有重送。
3. 整段重送：同一個 WAV 編成 Ogg，用新連線送，有字。
4. 錯誤的金鑰（`sk-qa-invalid`）：檢查請求回 `invalidKey`；串流的握手或 task-failed 對到 `keyRefused`。
5. 記憶體：第 2 項之前與之中取 `task_vm_info.phys_footprint`，增加量小於 8 MB。

測試音檔（`say` 只寫檔案，不會播放聲音）：

```sh
mkdir -p ~/.capy/work/<thread code>
say -v Meijia -o ~/.capy/work/<thread code>/qa-qwen-zh.aiff "我們今天用 Vercel 部署這個 branch，然後再看一下 Cloudflare 的 log。"
afconvert -f WAVE -d LEI16@16000 -c 1 ~/.capy/work/<thread code>/qa-qwen-zh.aiff ~/.capy/work/<thread code>/qa-qwen-zh.wav
```

### 13.3 指令

在 ET Mac Studio 的 worktree 執行，不用 Derek888 或任何實機。

```sh
cd ios
./scripts/fetch-cleanup-model.sh
mise x xcodegen@2.48.0 -- xcodegen generate
UDID=$(xcrun simctl create qa-hex-qwen "iPhone 17 Pro")

# 新測試與相關的既有測試
xcodebuild test -project HEXMobile.xcodeproj -scheme HEXMobile -destination "id=$UDID" \
  -only-testing:HEXMobileTests/ForkDashScopeTests \
  -only-testing:HEXMobileTests/ForkDashScopeLiveTranscriberTests \
  -only-testing:HEXMobileTests/ForkDroplineTests \
  -only-testing:HEXMobileTests/ForkDroplineLiveTests \
  -only-testing:HEXMobileTests/ForkDroplineAudioTests \
  -only-testing:HEXMobileTests/ForkMacVocabularyTests \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO

# 全部單元測試
xcodebuild test -project HEXMobile.xcodeproj -scheme HEXMobile -destination "id=$UDID" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO

# live 測試：金鑰由 Captain 提供，只放在環境變數，不寫進檔案
TEST_RUNNER_DASHSCOPE_API_KEY="$DASHSCOPE_API_KEY" \
TEST_RUNNER_DASHSCOPE_HOST="${DASHSCOPE_HOST:-dashscope.aliyuncs.com}" \
TEST_RUNNER_DASHSCOPE_LIVE_WAV="$HOME/.capy/work/<thread code>/qa-qwen-zh.wav" \
xcodebuild test -project HEXMobile.xcodeproj -scheme HEXMobile -destination "id=$UDID" \
  -only-testing:HEXMobileTests/ForkDashScopeLiveAPITests \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO
```

### 13.4 QA（獨立 subagent）

- 有明確對錯的項目（測試、指令輸出、upstream diff 行數）交給 `particle/particle-1`，條件照 Derek 的規則。
- 畫面跟 `.pen` 對照交給 `anthropic/claude-sonnet-5-5`：在模擬器截 `home-dark`、`qwen-setup-dark`、`qwen-setup-error-dark`、`qwen-settings-dark`、`qwen-settings-model-menu-dark` 對應的畫面。儲存流程用 `sk-qa-invalid` 跑出錯誤畫面；成功的畫面在有金鑰時才跑。
- 鍵盤的預覽是 upstream 的畫面，沒有改。模擬器裡沒有能注入錄音的方法，而 repo 規定自動測試不能播放聲音，所以鍵盤錄音中的即時文字由 13.2 第 2 項驗證資料，畫面等 Derek 安裝後在實機確認。報告要寫明這一點。

## 14. 簡繁轉換

- 國語的結果是簡體。最後文字與即時文字都用 `ForkDroplineClient.traditionalChinese`（`ios/HEXShared/Fork/ForkDroplineText.swift`）轉成正體，跟 Dropline（#9）一樣：程式碼、底線識別名稱、日文與韓文不轉，原本就是正體的字保留，`了解`、`吓` 等寫法有特別處理。
- 這個轉換以字為主，不換詞（「软件」變「軟件」，不是「軟體」）。DVL 用 OpenCC 轉成台灣國語，Hex iOS 沒有 OpenCC，這是已知的差異，這次不處理。
- 粵語因為 `keep_dialect: true` 保留粵語字。

## 15. 記憶體估算（鍵盤上限約 77 MB）

沒有在 iPhone 上量過；下面是估算。實機的數字等 Derek 安裝後，看 `KeyboardProbeLog` 的 `live: stopped … footprint +X MB` 那一行。

| 項目 | 估算 | 依據 |
|---|---|---|
| 錄音中的聲音 | 平常 0；task-started 之前最多排 10 秒，約 320 KB | 16 kHz s16le 是 32 KB／秒，送出就丟 |
| WebSocket、URLSession、TLS | 1–3 MB | 估算，未實測 |
| ICU 的 `Hans-Hant` 字表 | 1–2 MB | 估算；Dropline 的即時文字現在就在鍵盤載入它 |
| 文字 | 小於 50 KB | 最長約 600 秒的錄音 |
| 停止後整段重送 | Ogg 最多約 540 KB（178 秒 × 約 3 KB／秒）；Flash 加上 base64 與 JSON，峰值約 1.5 MB | `ForkDroplineAudio` 是 24 kbit/s |
| 不再使用的 | Apple 即時辨識在鍵盤裡約 2 MB（upstream 量過）不啟動；Parakeet 不載入 | 第 5.3 節掛勾 1、3 |

合計約比待命多 3–6 MB。`KeyboardLiveDictation.start` 本來就要求可用記憶體至少 32 MB，低於 24 MB 時停掉即時文字，所以離 77 MB 的上限很遠。13.2 第 5 項在測試 host 裡確認增加量在 8 MB 以內。

## 16. 隱私與 log

- 錄音只送到使用者填的 DashScope 主機；不存錄音，不改 upstream 的錄音保留規則。
- Logger：subsystem `anomaly.hex.mobile`，category `fork-dashscope`。可以記：模型、耗時、送出的 bytes、字數、失敗的 case 名稱、HTTP 狀態碼、`usage`、`handoff`／`resend` 與 `fed` 秒數。不記：金鑰、辨識出的文字、字典內容、DashScope 回的錯誤訊息。
- 設定頁只顯示金鑰「已儲存」。

## 17. 驗收標準

1. 設定頁：錯的金鑰或非北京的主機時，Keychain 與 `fork.dashscope.*` 都沒有寫入，畫面顯示對應的錯誤；對的金鑰儲存後，Keychain 有 item（access group 是 App Group、`AfterFirstUnlock`），「使用 Qwen 辨識」開著，Dropline 關著。
2. 選了串流模型、Show what I say 開著時，鍵盤錄音中預覽先顯示「Listening…」，之後顯示 DashScope 的中間結果（正體）；按 ✓ 後的最後文字來自同一個 WebSocket session，沒有重送錄音（log 有 `handoff` 與 `fed` 秒數，沒有 `resend`）。
3. Show what I say 與 Type as I speak 都關時，錄音中沒有 WebSocket 連線；停止後整段送，文字插入。
4. Flash 模型：即時文字每 4 秒更新；最後文字整段送。
5. run-task 的 `vocabulary` 有超級熱詞（50）、iPhone 清單與 Mac 全部詞（5），總數不超過 2,000；Flash 的 system message 不超過 3,000 字元；Custom vocabulary 開關關著時也一樣。
6. 錯的金鑰、沒有網路時，鍵盤與 App 都退回本機辨識並插入文字，設定頁顯示「上次改用 Apple 辨識：原因（時間）」。
7. 選了 Qwen 時，鍵盤不載入 Parakeet（`warmUp` 提早 return），也不啟動 Apple 的即時辨識。
8. App 的 Dictate 用 Qwen 整段辨識。
9. log、測試輸出、PR 與報告裡沒有金鑰。
10. upstream 檔案只有第 5.3 節的 3 個檔、+5 行、0 行刪除。
11. 13.3 的全部單元測試通過；有金鑰時 13.2 的 live 測試通過。
12. 設定頁畫面跟 `.pen` 的 frame 對照通過 QA。

## 18. FORK.md 要更新的內容

在「Upstream files the fork changes」表格加 4 列（English，照現有格式）：

| Upstream file | Hook | Purpose |
| --- | --- | --- |
| `ios/HEXKeyboard/KeyboardLiveDictation.swift` | `resolve()`: `if let source = ForkDashScopeLiveWords.source(sampleRate: sampleRate) { attach(source); return }` before the Dropline line (1 line) | While Qwen is selected, the keyboard's live words are DashScope's streaming results. |
| `ios/HEXKeyboard/KeyboardParakeet.swift` | `KeyboardTranscription.transcribe(_:hints:audioSeconds:)`: `if let qwen = try await ForkKeyboardDashScope.transcribe(url, hints: hints) { return qwen }` before the Dropline line (1 line) | The keyboard's own dictation: Qwen first, the local engines when it isn't selected or fails. |
| `ios/HEXKeyboard/KeyboardParakeet.swift` | `warmUp(memoryWarned:)`: `if ForkDashScopeSettings().isSelected { return }` after the Dropline line (1 line) | The keyboard doesn't load Parakeet while Qwen is selected. |
| `ios/HEXMobile/ContentView.swift` | `homeView`: `ForkDashScopeSettingsCard()` and a blank line after `ForkDroplineSettingsCard()` | Opens Qwen's settings page. |

另外：

- `DictationController.swift` 的 `finishRecording()` 那一列，Purpose 改成「Dropline or Qwen first, the local engine on failure」，因為 `transcribePreferringDropline` 現在也會走 Qwen。
- 「Fork-only files」加上第 5.1 節的檔案。
- 新增一節「Qwen (DashScope)」，用 English 寫第 3、6、7、8、9、11、12 節的行為重點，以及 Qwen 與 Dropline 互斥。

## 19. 不做的事

- Mac 版（Mac 用 Hex 自己的本機 Qwen3-ASR，不在這次範圍）。
- 游標前的文字當 context（D8）、讀音別名（D9）。
- OpenCC 的台灣用詞轉換。
- 鍵盤畫面的改動：預覽、錄音列、轉圈都是 upstream 既有的。
- 用量或費用的顯示。
- Labs 開關、`site/`、`docs/features/`、版本號。

## 20. 實作者要停下來交回的情況

- Derek 在第 2 節選的選項，在「改成別的選項時」寫著要交回（D3 的 C、D4 的 B、D6 的 B、D8 的 B）。
- 第 5.3 節的行號附近，upstream 的程式跟計畫描述的不一樣（例如 `finishRecording` 先轉寫才 `stopLive`）。
- 同一個測試連續修 2 次仍失敗。
- live 測試顯示 DashScope 的事件格式跟第 10.2 節不同（例如中間結果是差量而不是整句）。
