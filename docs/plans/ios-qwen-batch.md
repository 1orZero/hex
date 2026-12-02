# Hex iOS：Qwen 非即時模型

2026-12-02，HEX-54（DER-298）。範圍是 `ios-stable` 的 iPhone App 與鍵盤擴充功能，基準 commit 是 `0d1ad9e3d`（#56 之後）。前一份計畫是 `docs/plans/ios-qwen-dashscope.md`（#53，只涵蓋串流）。設計稿是 `docs/design/qwen-dashscope.pen`，這次新增一個 frame。

這份計畫寫給實作 agent。第 14 節每一項先依「推薦」實作；如果 Derek 改選其他選項，就依該項「改成別的選項時」修改。遇到計畫未涵蓋的設計決定，或同一問題連續修正 2 次仍失敗，就停下來交回撰寫計畫的模型，不要自行猜測。

Derek 2026-12-02 11:41 的原話：「你可以幫我implement那個Qwen provider，但是非real time，就是non real time的model嗯，然後當它跑的時候，我們可以不用顯示那個real time text。(ios app)」

**2026-12-02 實作後補充：** 第 2 節與其他章節中的「未實測」「未確認」是撰寫計畫當時的狀態；第 10 節記錄了同日的 live 測試結果，以第 10 節為準。

## 1. 結論

- 新增可選的非即時模型 `qwen-audio-3.1-asr-flash`，畫面顯示為「Qwen-Audio 3.1 非即時」。保留現有串流模型 `qwen-audio-3.1-asr-flash-message`（「Qwen-Audio 3.1 串流」），並維持為預設值。
- 選擇非即時模型時，錄音中不送出任何請求，也不顯示即時文字：鍵盤預覽區持續顯示「Listening…」。按 ✓ 後，以單一 HTTPS 請求送出整段錄音，回傳的文字就是最終文字。沒有金鑰時例外：見 4.2，Apple 即時文字照常運作。
- 兩個模型共用金鑰、主機、語言、字典（熱詞格式相同）與退回本機辨識的規則。非即時模型不支援「過濾語氣詞並潤色」，選擇該模型時隱藏這一列。
- upstream 檔案改動 0 行。所有修改都在 fork 檔案內：Qwen 設定、辨識入口、即時文字來源、設定頁，以及 `ForkDroplineAudio` 的長度上限參數。
- 非即時模型的錄音上限是 298 秒（去除長停頓後），超過時退回本機辨識。現有串流重送與 Dropline 仍維持 178 秒。

## 2. 模型（問題 1）

### 2.1 Derek Voice Local（DVL）用了什麼

DVL `main`（`0be2e850`）的 DashScope 辨識只有兩個模型：

- `qwen3-asr-flash`：錄完後送出。`POST https://<host>/compatible-mode/v1/chat/completions`，body 是 OpenAI 相容格式：`messages` 第一則可以是 `system`（`content: [{type: "text", text: 字典}]`，超級熱詞、個人字典、技術字典以 `", "` 串接，最多 3,000 字），最後一則是 `user` 的 `input_audio`（`data:audio/ogg;base64,…`，16 kHz 單聲道 24 kbit/s Ogg Opus），另帶 `stream: false`、`asr_options: {enable_itn: true, language?}`。Data URI 超過 10 MiB 時不送出。逾時是 `10 秒 + Ogg bytes / 30 毫秒`，且不超過呼叫端剩餘時間；502、503、504 或網路錯誤在剩餘 5 秒以上時重試一次。已知問題：`content` 是純字串時回傳 HTTP 400；超過 5 分鐘回傳 400「The audio is too long」；重複語音會耗盡輸出，`finish_reason` 仍是 `stop`，DVL 以 `completion_tokens >= 4095` 攔截。來源：DVL `ios/DerekVoiceHostSupport/Services/Device/DashScope.swift` 第 149–183、312–380 行。
- `qwen-audio-3.1-asr-flash-message`：WebSocket 串流，Hex 已經在使用（#53）。

DVL 曾量測同一段 217 秒的錄音：`qwen3-asr-flash` 約 8 秒，串流模型整段重送約 14 秒（DVL `ios/AGENTS.md` 第 197 行）。新的 `qwen-audio-3.1-asr-flash` 沒有實測紀錄。

### 2.2 阿里雲官方文件（華北 2 北京，2026-12-02 查）

來源：[非即時語音辨識指南](https://help.aliyun.com/zh/model-studio/non-realtime-speech-recognition-user-guide)、[Qwen-Audio-ASR HTTP API](https://help.aliyun.com/zh/model-studio/qwen-audio-asr-http-api)、[Qwen3-ASR API](https://help.aliyun.com/zh/model-studio/qwen-asr-api-reference)、[Fun-ASR-Flash HTTP API](https://help.aliyun.com/zh/model-studio/fun-asr-flash-recorded-speech-recognition-http-api)、[模型價格](https://help.aliyun.com/zh/model-studio/model-pricing)。

| | `qwen-audio-3.1-asr-flash`（推薦） | `qwen3-asr-flash` | `fun-asr-flash-2026-06-15` |
|---|---|---|---|
| 呼叫方式 | 同步 HTTP，單次請求取得文字 | 同步 HTTP（OpenAI 相容或原生） | 同步 HTTP |
| Endpoint | `POST /api/v1/services/aigc/multimodal-generation/generation` | `POST /compatible-mode/v1/chat/completions` | 同左（原生） |
| 音訊傳送方式 | 公開 URL 或 Base64 Data URI，每次一個 | 同左 | 同左 |
| 上限 | 5 分鐘、2 GB（Base64 編碼後上限未確認） | 5 分鐘、Base64 編碼後 10 MB | 5 分鐘、2 GB |
| 格式 | 含 `ogg`、`opus`、`wav`；取樣率任意 | 含 `ogg`、`opus`、`wav`；非 PCM 由伺服器端轉為 16 kHz | 同 3.1 |
| 字典 | `parameters.vocabulary`（詞對權重 1–5，超級熱詞 50、最多 50 個；合計最多 2,000）與 `vocabulary_id`，格式與串流模型相同 | `system` 訊息放入文字（背景、詞表），沒有權重 | 只有 `vocabulary_id`，沒有即時熱詞 |
| 語言 | `language_hints`（最多 4 個，`zh`、`en` 等；沒有 `yue`，粵語屬於中文方言）；`keep_dialect` 保留方言寫法 | `asr_options.language` 單選，有 `yue` | `language_hints` 只取第一個 |
| 北京價格 | 輸入 ¥0.8／百萬 token，輸出 ¥2.7／百萬 token；免費 100 萬 token／90 天 | ¥0.00022／秒（¥0.792／小時）；免費 36,000 秒／90 天 | ¥0.00022／秒；免費 36,000 秒／90 天 |
| 其他 | 官方指南針對「5 分钟以内的短音频，需要直接获取结果」推薦這個模型 | 日期快照（`-2025-09-08`、`-2026-02-10`）已公告下線；無日期的主線仍在 | 沒有保留方言選項 |

目前使用的串流模型 `qwen-audio-3.1-asr-flash-message` 是輸入 ¥6、輸出 ¥4.5／百萬 token，非即時模型的輸入單價是它的 13%。文件未寫明兩個 3.1 模型每秒音訊換算多少 token，因此每分鐘費用未確認。

主機：Qwen-Audio-ASR HTTP API 的北京範例採用業務空間主機 `https://{WorkspaceId}.cn-beijing.maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation`，因此使用者已儲存的業務空間主機可直接使用。Base URL 文件仍列出公用主機 `https://dashscope.aliyuncs.com/api/v1`；透過公用主機呼叫這個模型沒有範例，也未實測。

### 2.3 推薦：`qwen-audio-3.1-asr-flash`

- 與現有串流模型同代，熱詞格式相同（可直接沿用 `ForkDashScopeWords.hotwords`），`vocabulary_id` 與 `keep_dialect` 也相同，切換模型時字典與方言行為不變。
- 官方指南針對短音訊推薦這個模型；`qwen3-asr-flash` 的日期快照已公告下線。
- 輸入單價較低。
- 缺點：沒有人實測過它的延遲與準確度（DVL 使用的是 `qwen3-asr-flash`）；文件未列出 `disfluency_removal_enabled`，因此不送出「過濾語氣詞並潤色」。

`qwen3-asr-flash` 是備選（第 14 節 D1）：DVL 實際使用過，但字典只能以文字傳入，且有 10 MB 上限。

## 3. 設定怎麼選模型（問題 2）

### 3.1 行為

- 在 Qwen 設定頁「辨識」卡片第一列新增「模型」，右側顯示目前模型與 `chevron.up.chevron.down`，點擊後開啟選單：「Qwen-Audio 3.1 串流」、「Qwen-Audio 3.1 非即時」，目前選項前顯示勾選記號。
- 預設是「Qwen-Audio 3.1 串流」，升級後行為與目前相同。
- 選擇「Qwen-Audio 3.1 非即時」時，隱藏「過濾語氣詞並潤色」這一列（含上方分隔線）並保留設定值；切回串流時重新顯示，設定值不變。「語言」、「熱詞」、「連線」不變。
- 刪除金鑰時一併清除模型設定（回到串流）。
- 首頁的 Qwen 卡片不變。

### 3.2 要改的檔案

`ios/HEXShared/Fork/ForkDashScopeSettings.swift`：

- 在 `Key` 新增 `static let model = "fork.dashscope.model"`，並加入第 27 行 `static let all` 陣列尾端。
- 新增：

  ```swift
  /// Which DashScope model transcribes a dictation. The stream sends audio while recording; the
  /// batch model gets the whole recording once it stops, so nothing shows while recording.
  nonisolated enum ForkDashScopeModel: String, CaseIterable, Sendable {
      case stream = "qwen-audio-3.1-asr-flash-message"
      case batch = "qwen-audio-3.1-asr-flash"

      var title: String {
          switch self {
          case .stream: "Qwen-Audio 3.1 串流"
          case .batch: "Qwen-Audio 3.1 非即時"
          }
      }

      /// What the keyboard's typing log calls the engine.
      var engine: String {
          switch self {
          case .stream: ForkDashScopeRequests.engine
          case .batch: "Qwen-Audio 3.1 非即時 (keyboard)"
          }
      }
  }
  ```

- 在 `ForkDashScopeSettings` 新增：

  ```swift
  /// Unknown or unset values read as the stream, the default.
  var model: ForkDashScopeModel {
      get { defaults?.string(forKey: Key.model).flatMap(ForkDashScopeModel.init(rawValue:)) ?? .stream }
      nonmutating set { defaults?.set(newValue.rawValue, forKey: Key.model) }
  }
  ```

`ios/HEXMobile/Fork/ForkDashScopePage.swift`：

- 在第 8 行附近新增 `@State private var model = ForkDashScopeModel.stream`；在 `reload()`（第 338 行）加入 `model = settings.model`。
- 在 `recognitionCard`（第 147 行）的「語言」列之前新增：

  ```swift
  row("模型") {
      Menu {
          Picker(selection: Binding(
              get: { model },
              set: { value in
                  ForkDashScopeSettings().model = value
                  model = value
              }
          )) {
              ForEach(ForkDashScopeModel.allCases, id: \.self) { option in
                  Text(verbatim: option.title).tag(option)
              }
          } label: {
              EmptyView()
          }
      } label: {
          SettingsMenuValue(value: model.title)
      }
      .accessibilityIdentifier("qwen-model")
  }
  SettingsDivider()
  ```

  將 `Picker` 放入 `Menu` 內，iOS 會在目前選項前顯示勾選記號，與設計稿一致。
- 將「過濾語氣詞並潤色」的 `SettingsDivider()` 與 `SettingsToggleRow`（第 161–172 行）包入 `if model == .stream { … }`。

### 3.3 驗收

1. 首次開啟設定頁時，「模型」顯示「Qwen-Audio 3.1 串流」，`fork.dashscope.model` 沒有值。
2. 選擇「Qwen-Audio 3.1 非即時」後，App Group 的 `fork.dashscope.model` 是 `qwen-audio-3.1-asr-flash`，隱藏「過濾語氣詞並潤色」那一列；切回串流後那一列重新顯示，開關值與切換前相同。
3. 刪除金鑰後，`fork.dashscope.model` 被移除。
4. 畫面與 `.pen` 的 `qwen-settings-batch-dark`、`qwen-settings-model-menu-dark` 一致（第 7 節）。

### 3.4 單元測試（`ForkDashScopeBatchTests`）

- `testModelDefaultsToTheStreamAndReadsUnknownValuesAsTheStream`：未設定時是 `.stream`；寫入 `"qa-unknown"` 時讀到 `.stream`；設為 `.batch` 時讀到 `.batch`。
- `testClearRemovesTheModel`：設為 `.batch` 後呼叫 `clear()`，`defaults.object(forKey: "fork.dashscope.model")` 是 nil。
- 既有的 `ForkDashScopeTests.testClearRemovesEverySetting` 不修改，仍要通過。

## 4. 錄音中（問題 3）

### 4.1 行為

- 鍵盤（開啟 Full Access、iOS 26 自行錄音）：選擇非即時模型且開啟「Show what I say」或「Type as I speak」時，按下聽寫後按鍵區照常切換成預覽，預覽區持續顯示灰色的「Listening…」，直到按 ✓。錄音中不送出網路請求，不啟動 Apple 即時辨識，也不載入 Parakeet（現有 `warmUp` 掛勾已涵蓋）。設計稿沿用既有的 `kb-listening-light`、`kb-listening-dark`。（沒有金鑰時除外，見 4.2。）
- 兩個開關都關閉時，與目前相同：沒有預覽，保留按鍵，錄音中也不送出請求。
- 開啟「Type as I speak」且輸入欄位接受即時輸入時，錄音中輸入欄位不顯示文字，按 ✓ 後才插入。只開「Type as I speak」且欄位接受即時輸入時，upstream 本來就不顯示預覽（`LiveDictation.swift` 既有行為），所以錄音中沒有任何文字。
- App 本身的聽寫（Dictate、動作按鈕、控制中心、Siri、轉交 App 的鍵盤聽寫）原本就沒有即時文字，畫面不變。

### 4.2 鍵盤：要改的檔案

upstream 掛勾不修改：`ios/HEXKeyboard/KeyboardLiveDictation.swift` 第 108 行維持 `if let source = ForkDashScopeLiveWords.source(sampleRate: sampleRate) { attach(source); return }`。`attach` 接收 `LiveTranscriptSource`，因此 fork 只需讓 `source` 在選擇非即時模型時回傳不輸出文字的 source。

`ios/HEXShared/Fork/ForkDashScopeLiveWords.swift`：

- 將 `source(sampleRate:recognition:hints:)`（第 11 行）的回傳型別改為 `(any LiveTranscriptSource)?`，並在第 16 行 `guard` 之後新增：

  ```swift
  if recognition.settings.model == .batch { return ForkDashScopeQuietSource() }
  ```

- 在同一檔案新增：

  ```swift
  /// Live words while Qwen's batch model is selected: none. It takes the preview's place so
  /// neither Apple's recogniser nor DashScope runs while recording, and the preview says
  /// Listening… until the dictation goes in. The audio is dropped; the final text comes from the
  /// recording's file.
  @MainActor
  final class ForkDashScopeQuietSource: LiveTranscriptSource {
      var onUpdate: ((LiveTranscript) -> Void)?
      var onFailure: ((String) -> Void)?

      func append(_ pcm: Data) {}

      func stop() {
          onUpdate = nil
          onFailure = nil
      }
  }
  ```

- 檔頭說明補充一句：非即時模型時回傳 `ForkDashScopeQuietSource`。

沒有金鑰時仍回傳 nil（與目前相同）：這是「選擇非即時模型時沒有即時文字」的例外，Apple 即時文字照常運作，最終文字會因 `notConfigured` 退回本機辨識。

### 4.3 App：不用改

`DictationController.finishRecording()` 經既有的 `transcribePreferringDropline`（`ios/HEXMobile/Fork/ForkDroplineLocalTranscribing.swift`）進入 `ForkDashScopeRecognition.recognize`，模型分流見第 5 節。

### 4.4 驗收

1. 選擇非即時模型並開啟 Show what I say：鍵盤錄音中預覽區持續顯示「Listening…」，`KeyboardProbeLog` 的 `live: stopped …` 那一行記錄 `first words none`、`0 updates`。
2. 同一段錄音期間，`fork-dashscope` 的 log 沒有以 `Qwen live:` 開頭的行，也沒有 WebSocket 連線。
3. 切回串流模型後，即時文字照常顯示（既有行為）。

### 4.5 單元測試（`ForkDashScopeBatchTests`，`@MainActor`）

- `testTheBatchModelGetsAQuietSourceThatNeverConnects`：`settings.model = .batch` 且已設定金鑰。`source(sampleRate: 16_000, recognition:)` 回傳 `ForkDashScopeQuietSource`；對它 `append` 10 段 3,200 bytes 的 PCM 後呼叫 `stop()`；`FakeDashScopeConnector.connects` 是 0；`onUpdate` 與 `onFailure` 都未被呼叫；`ForkDashScopeHandoff` 沒有 park 任何項目（`take(matching: nil)` 回傳 nil）。
- `testWithoutAKeyTheBatchModelGivesNoSource`：`.batch` 沒有金鑰時回傳 nil。
- 既有的 `ForkDashScopeLiveTranscriberTests` 第 80–85 行三個 `XCTAssertNil`／`XCTAssertNotNil` 不修改，仍要通過。

## 5. 按 ✓ 之後（問題 4）

### 5.1 流程

`ForkDashScopeRecognition.recognize` 維持不變（選用時才走 Qwen、失敗退回本機、取消時拋出 `CancellationError`）。要改的是 `finalText`（`ios/HEXShared/Fork/ForkDashScopeRecognition.swift` 第 189 行）開頭：

```swift
if settings.model == .batch {
    handoff.clear()
    return try await batch(url, hints: hints, within: budget - started.duration(to: .now))
}
```

`handoff.clear()` 用於清除串流模型留下的 park（例如錄音途中切換模型）。新增的 `private func batch(_:hints:within:)` 步驟如下：

1. `audio = try encodeBatch(url)`。將 `ForkDroplineFailure.tooLong` 轉為 `ForkDashScopeFailure.tooLong`，其他錯誤轉為 `.encoding`（與 `resend` 相同）。
2. `try Task.checkCancellation()`。
3. `guard let host = settings.host, let key = apiKey else { throw ForkDashScopeFailure.notConfigured }`。
4. `words = ForkDashScopeVocabulary.words(hints: hints, settings: settings)`。
5. 寫入 log：`Qwen batch, \(audio.count) bytes`。
6. `return try await ForkDashScopeBatch.recognize(audio: audio, words: words, settings: settings, host: host, key: key, http: http, clock: clock, within: limit)`。

在 `ForkDashScopeRecognition` 新增一個屬性，置於 `seconds` 之後（不影響既有的 memberwise init 呼叫）：

```swift
var encodeBatch: @Sendable (URL) throws -> Data = {
    try ForkDroplineAudio.encodedRecording(at: $0, maxKeptSeconds: ForkDashScopeBatch.maxKeptSeconds)
}
```

時間預算沿用目前設定：鍵盤 20 秒（`ForkKeyboardDashScope.budget`），App 25 秒。

### 5.2 請求（新檔 `ios/HEXShared/Fork/ForkDashScopeBatch.swift`）

```http
POST https://<主機>/api/v1/services/aigc/multimodal-generation/generation
Authorization: Bearer sk-qa-0000000000000000
Content-Type: application/json
X-DashScope-SSE: disable
```

```json
{
  "model": "qwen-audio-3.1-asr-flash",
  "input": {
    "messages": [
      {"role": "user", "content": [{"type": "input_audio", "input_audio": {"data": "data:audio/ogg;base64,T2dnUw..."}}]}
    ]
  },
  "parameters": {
    "format": "opus",
    "sample_rate": "16000",
    "keep_dialect": true,
    "vocabulary": {"qa-超級熱詞": 50, "Dropline": 5},
    "vocabulary_id": "vocab-qa-0000",
    "language_hints": ["zh"]
  }
}
```

- `vocabulary` 帶 `words.hotwords`（空時省略）；`vocabulary_id` 帶 `settings.vocabularyID`（空字串時省略）；`language_hints` 帶 `settings.language.streamHint`（只有 `zh`、`en`；自動與粵語省略），與串流模型相同。
- `keep_dialect` 一律設為 `true`，與串流模型相同。
- 不帶 `disfluency_removal_enabled`、`speaker_diarization_enabled` 與 context 訊息（依 #53 的 D8，不傳送游標前文字）。
- `sample_rate` 是字串（官方範例與型別都是字串）。
- `format` 使用 `opus`、MIME 使用 `audio/ogg`，即 Ogg 容器封裝的 Opus，與串流模型整段重送的 `format: "opus"` 相同。官方格式表同時列出 `ogg` 與 `opus`，這個組合未實測（第 10 節）。
- 主機取自 `settings.host`（已限定只接受北京主機），URL 以 `URLComponents` 組合。使用 `URLRequest(url:timeoutInterval:)` 並設 `cachePolicy = .reloadIgnoringLocalCacheData`，透過既有的 `ForkDroplineHTTP`（`ForkDroplineURLSession`，ephemeral session，金鑰不會寫入磁碟快取）傳送。
- body 以 `JSONSerialization`（`.withoutEscapingSlashes`）產生，Base64 以 `audio.base64EncodedString()` 編碼。

`ForkDashScopeBatch` 的介面（全部 `nonisolated`）：

```swift
nonisolated enum ForkDashScopeBatch {
    static let model = ForkDashScopeModel.batch.rawValue
    static let path = "/api/v1/services/aigc/multimodal-generation/generation"
    /// The model takes 5 minutes; Derek Voice stops at 298 s.
    static let maxKeptSeconds = 298
    static let retryFloor: Duration = .seconds(5)

    static func request(host: String, key: String, audio: Data, words: ForkDashScopeWords, settings: ForkDashScopeSettings, timeout: Duration) throws -> URLRequest
    static func body(audio: Data, words: ForkDashScopeWords, settings: ForkDashScopeSettings) -> Data
    /// 10 s plus 1 ms for every 30 bytes of Ogg, as Derek Voice waits for its Flash requests.
    static func timeout(bytes: Int) -> Duration
    static func answer(data: Data, status: Int) throws -> ForkDashScopeAnswer
    static func recognize(audio: Data, words: ForkDashScopeWords, settings: ForkDashScopeSettings, host: String, key: String, http: any ForkDroplineHTTP, clock: any ForkDroplineClock, within limit: Duration) async throws -> ForkDashScopeAnswer
}
```

### 5.3 回應、逾時、失敗

`answer(data:status:)`：

| 情況 | 結果 |
|---|---|
| 200，`output.text` 是字串 | `ForkDashScopeAnswer(text: ForkDroplineClient.traditionalChinese(text.trimmingCharacters(in: .whitespacesAndNewlines)))` |
| 200，缺少 `output.text` 或不是 JSON | `invalidResponse` |
| 400，body 的 `code` 是 `AUDIO_DURATION_TOO_LONG`（live 測試 2026-12-02 實測）或 `InvalidFile.AudioLengthError`，或 `message` 轉小寫後包含 `too long` | `tooLong` |
| 401、403 | `keyRefused(status:)` |
| 429 | `rateLimited` |
| 其他（含其他 400） | `http(status:)` |

`recognize(...)`：

1. 單次等待 `min(timeout(bytes: audio.count), 剩下的時間)`，使用既有的 `forkDashScope(within:clock:)`；超過就是 `timeout`。
2. 將 `http.send` 拋出的 `URLError` 轉為 `network`；`CancellationError` 原樣拋出。
3. 如果結果是 `http(status: 502/503/504)` 或 `network`，且剩餘時間不少於 5 秒，就以同一請求再送出一次，只重試一次。`timeout`、429、401／403、`tooLong` 與其他狀態都不重試。
4. DashScope 回傳的錯誤訊息（`message`）不寫入 log、設定頁或 `reason`。

後續都由既有程式處理：

- 成功且文字非空：鍵盤經 `ForkKeyboardDashScope` 回傳，App 經 `transcribePreferringDropline` 回傳，再執行 Hex 原本的步驟（修正、字典拼字、風格、整理、翻譯）。
- 空字串：`spokenText()` 拋出 `ForkDashScopeNoSpeech`，聽寫靜默結束，不插入文字，也不退回本機。
- 任何失敗：`recognize` 呼叫 `settings.recordFallback(failure.reason, at:)` 記錄，設定頁顯示「上次改用 Apple 辨識：原因（時間）」，並將同一段錄音交給本機引擎（鍵盤優先使用已載入的 Parakeet，否則使用 Apple 辨識；App 使用目前的本機引擎）。行為與目前的 Qwen 和 Dropline 相同。
- 取消聽寫：拋出 `CancellationError`，不記錄退回，也不執行本機引擎。
- 超過長度上限：`encodedRecording` 在去除長停頓後超過 298 秒時拋出 `tooLong`，不送出請求並退回本機，原因是「錄音超過上限」。伺服器端回傳「太長」時也一樣。

將 `ForkKeyboardDashScope.swift` 第 13 行的 `ForkDashScopeRequests.engine` 改為 `ForkDashScopeSettings().model.engine`，讓 typing log 能區分所使用的模型。

### 5.4 `ForkDroplineAudio` 的長度參數

`ios/HEXShared/Fork/ForkDroplineAudio.swift`：

- 第 35 行改為 `static func encodedRecording(at url: URL, maxKeptSeconds: Int = 178) throws -> Data`，將 `maxKeptSeconds * 16_000` 傳給 `encoded`。
- 第 45 行的 `private static func encoded(...)` 新增 `maxKeptFrames: Int` 參數，第 60 行改用這個參數。`encoded(chunks:)`（Dropline 即時草稿）傳入 `maxKeptFrames`（維持 178 秒不變）。
- 保留 `static let maxKeptFrames = 178 * 16_000`。

Dropline 與串流重送都不傳入這個參數，行為不變。

### 5.5 驗收

1. 非即時模型單次聽寫只發出一個 HTTPS 請求（重試時兩個），URL、header、body 都與 5.2 節相符，沒有 WebSocket 連線。
2. 回應的 `output.text` 轉為正體中文後插入；空字串時不插入任何文字。
3. 遇到 401、429、500、逾時、沒有網路或超過 298 秒時，都退回本機辨識，文字照常插入，設定頁顯示對應原因。
4. 第一次 502、第二次 200：插入第二次回傳的文字，不記錄退回。
5. 取消聽寫時不記錄退回，也不執行本機引擎。
6. 串流模型行為與既有測試都維持不變。

### 5.6 單元測試（`ForkDashScopeBatchTests`）

使用 `FakeDroplineHTTP`、`FakeDroplineClock`（`ios/HEXMobileTests/ForkDroplineTests.swift`）、`FakeDashScopeSecrets`、`FakeDashScopeConnector`（`ios/HEXMobileTests/Fork/ForkDashScopeTests.swift`），參照 `ForkDashScopeTests` 第 31–46 行實作 `makeRecognition`，設定 `settings.model = .batch`、`encodeBatch: { _ in Data(repeating: 7, count: 7_000) }`。測試資料的詞與 ID 一律加上 `qa-` 前綴。

1. `testBodyCarriesTheAudioTheWordsAndTheLanguage`：解析 `body` 的 JSON，驗證 `model`、`input.messages[0].role == "user"`、`content[0].type == "input_audio"`、`data` 以 `data:audio/ogg;base64,` 開頭且可解碼回原本的 bytes；`parameters.format == "opus"`、`sample_rate == "16000"`（字串）、`keep_dialect == true`、`vocabulary` 中超級熱詞是 50、其他是 5、`vocabulary_id` 與 `language_hints == ["en"]`。
2. `testBodyLeavesOutWhatIsNotSet`：沒有字典、沒有 ID、語言是自動或粵語時，省略 `vocabulary`、`vocabulary_id`、`language_hints`；任何情況下都不包含 `disfluency_removal_enabled`。
3. `testRequestGoesToTheSavedBeijingHost`：主機是 `ws-qa1.cn-beijing.maas.aliyuncs.com` 時，URL 是 `https://ws-qa1.cn-beijing.maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation`；method 是 POST；帶 `Authorization: Bearer sk-qa-key`、`X-DashScope-SSE: disable` 與 `Content-Type: application/json`。
4. `testTimeoutGrowsWithTheAudio`：0 bytes 是 10 秒；30,000 bytes 是 11 秒；900,000 bytes 是 40 秒。
5. `testAnswerIsReadFromOutputTextInTraditionalChinese`：`{"output": {"text": "软件 Dropline"}}` → `軟件 Dropline`。
6. `testStatusesMapToFailures`：涵蓋 5.3 節表格每一列，包含 `InvalidFile.AudioLengthError` 與 `message: "The audio is too long"`。
7. `testABatchDictationSendsOneRequestAndNoSocket`：HTTP 回傳 200 → `.dashScope`；`http.requests.count == 1`；`connector.connects == 0`。
8. `testAParkedStreamIsDroppedNotUsed`：先 park 一筆串流 answer（同一錄音 ID），再執行非即時模型；結果取自 HTTP，已 park 的 Task 被取消。
9. `testA502IsRetriedOnceThenAnswers`、`testANetworkFailureIsRetriedOnce`、`testA429IsNotRetriedAndFallsBack`（`http.requests.count == 1`、`.local`、`lastFallback?.reason == "請求太頻繁（HTTP 429）"`）、`testNoRetryWithLessThanFiveSecondsLeft`（以 `FakeDroplineClock` 讓預算只剩 4 秒）。
10. `testATimeoutFallsBack`：`FakeDroplineHTTP.hang` 搭配 `clock.timesOut = true` → `.local`，原因是「逾時」。
11. `testTooLongToEncodeSendsNothing`：`encodeBatch` 拋出 `ForkDroplineFailure.tooLong` → 不送出請求，回傳 `.local`，原因是「錄音超過上限」。
12. `testAnEmptyAnswerMeansNoSpeech`：`output.text` 是 `""`，經 `transcribePreferringDropline` 拋出 `meansNoSpeech == true` 的錯誤，未呼叫本機引擎。
13. `testCancellationThrowsAndRecordsNoFallback`：HTTP hang 時取消呼叫端 Task → 拋出 `CancellationError`，`lastFallback` 是 nil。
14. 在 `ForkDroplineAudioTests` 新增 `testTheBatchLimitKeepsLongerRecordings`：參照既有第 116 行的 `tooLong` 測試寫法，建立一段 200 秒無停頓的錄音：`encodedRecording(at:)` 拋出 `tooLong`，`encodedRecording(at:maxKeptSeconds: 298)` 成功。

## 6. 鍵盤的記憶體與編碼（問題 5）

- 編碼：沿用 `ForkDroplineAudio.encodedRecording`。錄音檔讀取兩次、每次 4,096 frames，轉成 16 kHz 單聲道，縮短長停頓並裁切頭尾靜音，再編碼成 24 kbit/s 的 Ogg Opus（約 3 KB／秒）。整段錄音不會以 samples 留在記憶體中。
- 大小：298 秒上限對應的 Ogg 約 0.9 MB、Base64 約 1.2 MB、JSON body 約 1.2 MB。送出前同時存在的峰值約 3.5 MB（Ogg、Base64 字串與 body），回應是幾 KB 的 JSON。目前串流整段重送的峰值是 Ogg 最多約 0.54 MB，加上 3,200 bytes 的分段。
- 錄音中：`ForkDashScopeQuietSource` 直接丟棄音訊且沒有連線，也不載入 ICU 簡繁字表（約 1–2 MB），因此錄音中記憶體用量比串流模型少（串流模型估計多 3–6 MB）。字表在按 ✓ 後轉換文字時才載入。
- 鍵盤記憶體上限約 77 MB；`KeyboardLiveDictation.start` 要求至少 32 MB 可用，本機轉寫保留量是 24 MB。整段請求的峰值在這些範圍內，但未在 iPhone 上實測；Derek 安裝後查看 `KeyboardProbeLog` 的 `footprint` 行。
- 第 10 節的 live 測試會在測試 host 量測 `task_vm_info.phys_footprint`，增加量要小於 8 MB。

## 7. 設計稿（問題 6）

鍵盤畫面沒有新增元素：錄音中沿用既有的 `kb-listening-light`、`kb-listening-dark`。設定頁新增「模型」列與選單，因此比照 #53 的作法更新同一檔案 `docs/design/qwen-dashscope.pen`：

- 新 frame `qwen-settings-batch-dark`：選擇非即時模型時的設定頁。「模型」顯示「Qwen-Audio 3.1 非即時」，沒有「過濾語氣詞並潤色」。
- 既有 frame `qwen-settings-model-menu-dark`：選單第二項從「Qwen3-ASR-Flash」改為「Qwen-Audio 3.1 非即時」。
- 既有 frame `qwen-settings-dark`（串流）原本就有「模型」列，不用修改。

截圖（2x）：

- `docs/design/qwen-batch/qwen-settings-batch-dark.png`
- `docs/design/qwen-batch/qwen-settings-model-menu-dark.png`

這次只修改一個選項文字並移除一列，顏色、字型與間距都沿用 `.pen` 原本的變數，沒有新增樣式。實作以 `Text(verbatim:)` 直接寫入正體中文，不加入 `Localizable.xcstrings`，與 Qwen 頁面其他字串一致。

## 8. 檔案總表

新增（fork 檔）：

| 檔案 | 內容 |
|---|---|
| `ios/HEXShared/Fork/ForkDashScopeBatch.swift` | 第 5.2、5.3 節 |
| `ios/HEXMobileTests/Fork/ForkDashScopeBatchTests.swift` | 第 3.4、4.5、5.6 節 |

修改（fork 檔）：

| 檔案 | 改動 |
|---|---|
| `ios/HEXShared/Fork/ForkDashScopeSettings.swift` | `ForkDashScopeModel`、`model`、`Key.model`（3.2） |
| `ios/HEXShared/Fork/ForkDashScopeRecognition.swift` | `encodeBatch`、`finalText` 分流、`batch(_:hints:within:)`；型別說明改為「streaming or batch model」（5.1） |
| `ios/HEXShared/Fork/ForkDashScopeLiveWords.swift` | 回傳型別、`ForkDashScopeQuietSource`（4.2） |
| `ios/HEXShared/Fork/ForkDroplineAudio.swift` | `maxKeptSeconds` 參數（5.4） |
| `ios/HEXKeyboard/Fork/ForkKeyboardDashScope.swift` | engine 名稱（5.3） |
| `ios/HEXMobile/Fork/ForkDashScopePage.swift` | 「模型」列、隱藏潤色列（3.2） |
| `ios/HEXMobileTests/Fork/ForkDashScopeLiveAPITests.swift` | 非即時模型的 live 測試（第 10 節） |
| `ios/HEXMobileTests/ForkDroplineAudioTests.swift` | 5.6 第 14 項 |
| `FORK.md` | 第 9 節 |

upstream 檔案：0 行。交付前執行：

```sh
git diff origin/ios-stable --stat -- ios/HEXKeyboard ios/HEXMobile ios/HEXShared ios/HEXWidgets ios/HEXActivity ios/project.yml \
  ':!ios/HEXKeyboard/Fork' ':!ios/HEXMobile/Fork' ':!ios/HEXShared/Fork'
```

輸出必須為空。`ios/project.yml` 以資料夾作為 sources，新增檔案不用修改它。

## 9. FORK.md

「## Qwen (DashScope Beijing)」一節（英文，依現有寫法）：

- 將開頭的「Only the streaming model `qwen-audio-3.1-asr-flash-message` is used.」改為說明有兩個模型，在 Qwen 設定頁的「模型」選擇（`fork.dashscope.model`），預設串流；非即時模型是 `qwen-audio-3.1-asr-flash`。
- 新增一段非即時模型說明：錄音中不送出請求，`ForkDashScopeQuietSource` 讓預覽停在 Listening…，不啟動 Apple 即時辨識；停止後送出單一 `POST /api/v1/services/aigc/multimodal-generation/generation`，內容是 Base64 的 Ogg Opus，熱詞與語言提示與串流相同，`keep_dialect` 是 true，沒有潤色；上限是去除長停頓後 298 秒；逾時 `10 s + bytes/30 ms`，502–504 或網路錯誤在剩餘 5 秒以上時重試一次；失敗退回本機，空字串表示沒有說話。
- 在設定那一行的 key 清單加入 `model`。

在「Fork-only files」的 Qwen 項目加入 `ios/HEXShared/Fork/ForkDashScopeBatch.swift`、`ios/HEXMobileTests/Fork/ForkDashScopeBatchTests.swift`、`docs/plans/ios-qwen-batch.md`、`docs/design/qwen-batch/`。

「Upstream files the fork changes」表格維持不變（只有在 D3 選擇 B 時才新增一列，見第 14 節）。

## 10. Live 測試與未確認的事

2026-12-02 已用 Derek 的北京業務空間主機與公用主機 `dashscope.aliyuncs.com` 各跑一次 live 測試（`ForkDashScopeLiveAPITests` 的 `testTheBatchModelTranscribesTheWholeRecording`、`testTheBatchResponseReportsItsUsage`、`testASixMinuteRecordingShowsTheTooLongError`；缺少 `DASHSCOPE_API_KEY` 時 `XCTSkip`，不印出金鑰與錯誤訊息）。結果如下：

| 項目 | 結果 |
|---|---|
| `format: "opus"` 搭配 `data:audio/ogg` | 可用，兩個主機都回 200 |
| 公用主機 `dashscope.aliyuncs.com` | 可用，回 200，`output.text` 相同 |
| Base64 大小上限 | 189 秒錄音（597,318 bytes 的 Ogg）回 200；298 秒的上限未直接測，約 0.94 MB 的 Ogg |
| 每秒音訊的 token | 6 秒：輸入 86、輸出 18；9 秒：114、26；189 秒：2,369、483（約每秒 12.5 個輸入 token、2.6 個輸出 token；北京價約 ¥0.06／小時音訊） |
| API 呼叫耗時（不含編碼） | 6 秒錄音 0.5–0.8 秒；189 秒錄音 7.3 秒。含編碼的鍵盤端到端延遲未驗證，待實機 |
| 記憶體 | `phys_footprint` 增加 3.3–3.7 MB（低於 8 MB） |
| 6 分鐘錄音 | 400，`code` 是 `AUDIO_DURATION_TOO_LONG`；5.3 節對照表已加入 |
| 是否預設潤色 | 不會：含「嗯」「呃」的錄音，這些字都保留在回應中 |

仍待 Derek 實機確認：

| 未確認 | 如何確認 | 結果不如預期時 |
|---|---|---|
| 鍵盤實機的端到端延遲（含編碼）與記憶體 | 實機使用一週後查看 log 與 `KeyboardProbeLog` 的 `footprint` 行 | 3 分鐘錄音超過 20 秒時回報，討論是否加大鍵盤預算 |
| 準確度、粵語、中英混說，與串流比較 | Derek 實機比較 | 不修改程式 |

## 11. 測試指令

在 ET Mac Studio 的 worktree 透過模擬器執行，不使用 Derek888 或任何實機。

```sh
cd ios
./scripts/fetch-cleanup-model.sh
mise x xcodegen@2.48.0 -- xcodegen generate
UDID=$(xcrun simctl create qa-hex-qwen-batch "iPhone 17 Pro")

# 新測試與相關的既有測試
xcodebuild test -project HEXMobile.xcodeproj -scheme HEXMobile -destination "id=$UDID" \
  -only-testing:HEXMobileTests/ForkDashScopeBatchTests \
  -only-testing:HEXMobileTests/ForkDashScopeTests \
  -only-testing:HEXMobileTests/ForkDashScopeLiveTranscriberTests \
  -only-testing:HEXMobileTests/ForkDroplineTests \
  -only-testing:HEXMobileTests/ForkDroplineLiveTests \
  -only-testing:HEXMobileTests/ForkDroplineAudioTests \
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

xcrun simctl delete "$UDID"
```

測試音檔依 `docs/plans/ios-qwen-dashscope.md` 第 13.2 節，以 `say` 與 `afconvert` 產生。

QA（獨立 subagent）：

- 有明確對錯的項目（上述指令、upstream diff 為空）依 Derek 的 QA 規則選擇模型。
- 畫面：在模擬器擷取設定頁三種狀態（串流、非即時、選單開啟），交給 `anthropic/claude-sonnet-5-5` 與 `docs/design/qwen-batch/` 的兩張 PNG 及 `qwen-settings-dark` 對照。已設定頁面須先儲存金鑰；沒有真實金鑰時，由 Captain 提供，或在 UI 測試中注入假的 secret store。
- 鍵盤的「Listening…」是 upstream 既有的畫面。模擬器無法注入錄音，因此鍵盤錄音中的行為由 4.5 節的單元測試證明，實機畫面待 Derek 安裝後確認。報告要寫明這一點。

## 12. 驗收標準（總表）

1. 第 3.3、4.4、5.5 節的每一項。
2. 第 11 節的全部單元測試通過；有金鑰時 live 測試通過，或依第 10 節表格處理。
3. upstream 檔案 0 行改動（第 8 節的指令輸出為空）。
4. log、測試輸出、PR 與報告中沒有金鑰，也沒有 DashScope 回傳的錯誤訊息全文。
5. FORK.md 依第 9 節更新。
6. 設定頁畫面與 `.pen` 對照通過 QA。

## 13. 實作者要停下來交回的情況

- Derek 在第 14 節選擇的選項，其「改成別的選項時」寫明要交回。
- 出現第 10 節表格中標示「停下交回」的情況。
- 計畫標示的行號附近，程式碼與計畫描述不符。
- 同一測試連續修正 2 次仍失敗。

## 14. 需要 Derek 決定

每一項先依「推薦」實作。

### D1. 用哪個非即時模型

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. `qwen-audio-3.1-asr-flash` | 與現有串流模型同代：熱詞（含權重與超級熱詞）、預編譯熱詞 ID、保留方言都相同；官方針對短音訊推薦這個模型；輸入單價 ¥0.8／百萬 token，是串流的 13% | 沒有人實測過延遲與準確度；沒有潤色選項 |
| B. `qwen3-asr-flash` | DVL 使用過，217 秒錄音約 8 秒；按秒計價，好估算；語言可指定 `yue` | 字典只能以文字傳入，沒有權重與超級熱詞；Base64 編碼後上限 10 MB；日期快照已公告下線 |
| C. `fun-asr-flash-2026-06-15` | 按秒計價；5 分鐘、2 GB | 只能使用預編譯熱詞 ID，無法傳送 iPhone 與 Mac 的字典；沒有保留方言選項 |

推薦 A。字典是 Derek 最在意的部分，A 的字典格式與現有串流模型完全相同。

改成別的選項時：若選 B，`ForkDashScopeBatch` 改用 DVL 的請求（`/compatible-mode/v1/chat/completions`；`system` 訊息放入以 `", "` 串接的 `words.all`，最多 3,000 字元；`asr_options.language` 使用 `zh`／`yue`／`en`；讀取 `choices[0].message.content`；`finish_reason == "length"` 或 `completion_tokens >= 4095` 視為 `invalidResponse`；加入 DVL 的 `isEcho`），Data URI 超過 10 MiB 視為 `tooLong`；`ForkDashScopeModel.batch` 的 rawValue 與 title 改為 `qwen3-asr-flash`、「Qwen3-ASR-Flash」，`.pen` 兩處文字一併修改。若選 C，就停下交回，因為字典要重新設計。

### D2. 怎麼選模型、預設哪個

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 設定頁「模型」選單，預設串流 | 升級後行為不變；隨時可切回 | 多一列設定 |
| B. 同上，預設非即時 | 較便宜；符合本次需求 | 升級後鍵盤突然沒有即時文字 |
| C. 整段取代串流，不留選單 | 程式少一條路徑 | 移除 Derek 11-30 剛選用的串流與即時文字，且無法切回 |

推薦 A。Derek 想試用非即時模型時可自行切換，不習慣也能馬上切回。

改成別的選項時：若選 B，將 `ForkDashScopeSettings.model` 預設值改為 `.batch`，3.3 節第 1 項的預期結果一併修改。若選 C，就停下交回，因為要刪除串流與交接的程式碼，範圍不同。

### D3. 錄音中鍵盤顯示什麼（Show what I say 開著時）

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 按鍵換成預覽，持續顯示「Listening…」 | upstream 0 行；與串流模型出字前的畫面相同，設計稿已有 | 整段錄音都看不到按鍵；畫面一直停在同一個字，看起來像在等出字 |
| B. 與關閉即時文字時相同：保留按鍵，只有上方錄音列 | 不會讓人以為字會出來；就是 upstream 沒有即時文字時的畫面 | upstream 多 1 行掛勾 |

推薦 A。這是 Captain 的假設，不用修改 upstream，而且錄音列波形仍會動，看得出正在錄音。

改成別的選項時：若選 B，在 `ios/HEXKeyboard/KeyboardLiveDictation.swift` 的 `resolve()` 第 108 行之前新增一行 `if ForkDashScopeLiveWords.suppressesLiveWords { giveUp("Qwen batch model"); return }`；在 `ForkDashScopeLiveWords` 新增 `static var suppressesLiveWords: Bool`（條件為選用 Qwen、有金鑰且模型是 `.batch`），`source` 不再回傳 `ForkDashScopeQuietSource`（刪除這個 class）。`giveUp` 在 `attach` 之前呼叫，因此預覽不會閃現。FORK.md 的 upstream 表格新增一列，第 8 節的 diff 檢查改為只允許這一行。

### D4. 錄音長度上限

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 去除長停頓後 298 秒（DVL Mac 的上限；只用於非即時模型，串流重送維持 178 秒） | 用到模型的 5 分鐘上限；3 分鐘以上的聽寫（DVL 有 217 秒紀錄）也能走 Qwen | 要為 `ForkDroplineAudio.encodedRecording` 新增一個參數（fork 檔） |
| B. 178 秒，與 Dropline 及串流重送相同 | 不修改 `ForkDroplineAudio` | 約 3 分鐘的聽寫會退回本機 |

推薦 A。

改成別的選項時：若選 B，`encodeBatch` 不傳入 `maxKeptSeconds`，5.4 節與 5.6 節第 14 項都不做，並刪除 `ForkDashScopeBatch.maxKeptSeconds`。

### D5. 選了非即時模型時「過濾語氣詞並潤色」怎麼辦

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 隱藏那一列 | 不顯示沒有作用的設定 | 切換模型時畫面高度會變 |
| B. 顯示但停用（反灰、顯示關閉） | 畫面高度不變 | 看不出為何不能操作，且不附說明文字 |

推薦 A。

改成別的選項時：若選 B，那一列持續顯示，`model == .batch` 時設為 `.disabled(true)`，開關顯示關閉（不更改已儲存的值）；`.pen` 的 `qwen-settings-batch-dark` 補回那一列（停用樣式），並重新輸出截圖。

### D6. 選單上的名稱

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 「Qwen-Audio 3.1 串流」／「Qwen-Audio 3.1 整段」 | 與現有的「串流」對稱；看得出傳送方式的差異 | 「整段」未直接說明「沒有即時文字」 |
| B. 「Qwen-Audio 3.1 串流」／「Qwen-Audio 3.1 非即時」 | 與 Derek 的說法一致 | 「非即時」較像技術名詞 |

推薦 A。

改成別的選項時：若選 B，更新 `ForkDashScopeModel.batch` 的 `title` 與 `engine` 文字，`.pen` 兩處文字一併修改並重新輸出截圖。

**Derek 2026-12-02 12:25 選 B。** `ForkDashScopeModel.batch` 的 `title` 是「Qwen-Audio 3.1 非即時」，`engine` 是「Qwen-Audio 3.1 非即時 (keyboard)」，`.pen` 兩處文字與兩張截圖已更新；本計畫其他章節的顯示名稱一併改為「非即時」。

## 15. 追加：Qwen3-ASR-Flash

2026-12-02，DER-314。Derek 2026-12-02 20:07 的原話：「要幫我開始做吧。」（回覆「在 Qwen 選單再加一個 qwen3-asr-flash」。）`qwen3-asr-flash` 與 Derek 的 Mac 上的 Qwen3-ASR 1.7B 同一個系列，辨識結果應該最接近。

第 14 節 D1 選項 B 已寫好這個模型的請求做法；這次不是取代非即時模型，而是新增第三個選項。第 3 至 8 節與第 12 節寫的是兩個模型（串流、非即時），新增 Qwen3-ASR-Flash 後以本節為準；那些章節中「選單兩項」「只有 `.batch`」的敘述，都要加上第三個模型。決定如下：

1. `ForkDashScopeModel` 最後加 `case qwen3 = "qwen3-asr-flash"`，`title` 是「Qwen3-ASR-Flash」，`engine` 是「Qwen3-ASR-Flash (keyboard)」。選單順序：串流、非即時、Qwen3-ASR-Flash。預設仍是串流。
2. 行為與「非即時」相同：錄音中 `ForkDashScopeQuietSource`（預覽顯示 Listening…，不送請求），按 ✓ 後送一次整段；失敗或逾時改用本機，空字串表示沒說話，取消不退回。上限 298 秒（`ForkDashScopeBatch.maxKeptSeconds`），Data URI 超過 10 MiB 視為 `tooLong`。逾時與重試規則與非即時相同。
3. 選擇 Qwen3-ASR-Flash 時也隱藏「過濾語氣詞並潤色」。
4. 字典放在 `system` 訊息，`content` 是 `[{type:"text", text:…}]`（純字串會回 400）；內容是 `ForkDashScopeVocabulary` 的詞以 `", "` 串接，超級熱詞排最前，最多 3,000 字元，超過就從後面截掉整個詞；沒有詞時不送 `system` 訊息；不帶 `vocabulary_id`。
5. 語言：自動時不帶 `asr_options.language`；國語 `zh`；英文 `en`；粵語 `yue`。`asr_options.enable_itn` 是 true，`stream` 是 false。
6. 主機沿用使用者儲存的主機，路徑 `/compatible-mode/v1/chat/completions`。
7. 回應讀 `choices[0].message.content`，轉成正體中文；`finish_reason == "length"` 或 `completion_tokens >= 4095` 視為 `invalidResponse`；符合 DVL 的 `isEcho` 規則時（至少兩個詞；恰為兩詞時須從字典開頭）視為沒有說話。
8. 實作在 `ios/HEXShared/Fork/ForkDashScopeQwen3.swift`（介面仿 `ForkDashScopeBatch`）；`ForkDashScopeRecognition.finalText` 對串流以外的模型都送整段，`wholeRecording` 再依模型分流。`ForkDashScopeLiveWords.source` 對串流以外的模型回傳 `ForkDashScopeQuietSource`。upstream 檔案 0 行。
9. 設計稿：`docs/design/qwen-dashscope.pen` 的 `qwen-settings-model-menu-dark` 加第三項，`docs/design/qwen-batch/qwen-settings-model-menu-dark.png` 重新輸出。
10. 測試：`ForkDashScopeQwen3Tests`；live 測試在 `ForkDashScopeLiveAPITests` 新增 `testQwen3*`（缺金鑰時 `XCTSkip`）。公用主機與北京業務空間主機是否都能用，以 live 測試結果為準，結果記在 PR。
