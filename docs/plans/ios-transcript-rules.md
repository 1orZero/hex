# iPhone 聽寫：中英間距與語氣詞

在 Hex App 與 Hex 鍵盤交付聽寫定稿前，以同一組 Swift 規則整理文字。例如，中文聽寫的「，這個請用Hex打字」套用 Polished 樣式後，應輸出「這個請用 Hex 打字。」規格以個人 Mac 文字轉換規則（the personal Mac transformations）為準；不載入 TypeScript，不新增網路請求，也不移植 Jev 或 OpenCode。

## 實作前要決定的兩件事

1. **建議第一版不移植簡轉繁。** Dropline 與三種 Qwen 都已在 iPhone 轉換漢字，但裝置端模型、Apple Speech 及雲端失敗後的本機辨識不保證會轉換。若在意輸入台灣用詞，差異在於：現有轉換會把「软件」轉成「軟件」，Mac 的 `s2twp` 還會換成「軟體」。延後處理能維持現有語言選擇，也不增加鍵盤載入的字典，但離線時仍可能出現簡體。若要求與 Mac 完全一致，應另案移植同版本的 `s2twp` 詞表與比對順序（資料約 1.2 MB，未計程式、壓縮與執行期記憶體），排在間距與語氣詞之前轉換，並驗證已轉換的雲端文字、識別字、粵語及明確指定的簡體翻譯。只擴大套用既有的 `Hans-Hant` 不需附詞表，但不能等同 `s2twp`。
2. **建議預設啟用，不加開關。** Polished、Casual 與 Notes 一律套用；Verbatim 維持現狀，以保留原話。不依語言偵測結果決定是否啟用，否則英文辨識中的中文片段會漏處理。代價是無法在同一樣式內單獨停用這兩條規則。若需獨立控制，應另增一組控制這兩條規則的 App Group 偏好設定，於開始聽寫時讀取；先完成獨立的介面計畫並核准 `.pen` 設計，再更動畫面。不要挪用 Qwen 的開關。

以下實作範圍依上述兩項建議撰寫。若改採詞表或新增設定畫面，先補齊對應計畫，不把設計留給實作者。

## 定稿在哪裡處理

以下以 `ios-stable` 的 `164b1ff7a` 為準。[DictationPipeline.swift](../../ios/HEXShared/DictationPipeline.swift) 是共同入口；辨識器只負責交回文字，不必各自加上規則。

| 路徑 | 處理與交出方式 |
| --- | --- |
| App 錄音、動作按鈕、控制中心、Siri、鍵盤交給 App 的冷啟動或暖工作階段 | [DictationController.finishRecording](../../ios/HEXMobile/DictationController.swift) 先呼叫 [transcribePreferringDropline](../../ios/HEXMobile/Fork/ForkDroplineLocalTranscribing.swift)。選定的雲端模型成功便採用其結果，否則改用本機結果（含 Parakeet、Parakeet Ultra 與 Apple 語音引擎），一律經過 `pipeline.run`。顯示、複製與傳回鍵盤都讀取 `stages.formatted`。 |
| 鍵盤自行錄音（iOS 26 起） | [KeyboardTranscription.transcribe](../../ios/HEXKeyboard/KeyboardParakeet.swift) 依序嘗試 Qwen、Dropline、可用的 Parakeet 與 Apple Speech。[KeyboardLocalDictation](../../ios/HEXKeyboard/KeyboardLocalDictation.swift) 的 `finishRecording(jobID:)` 與補處理中斷錄音的 `recoverLeftRecording` 都會將結果交給 `run`，再插入或暫存 `steps.formatted`。若 Dropline 的最後一次請求失敗，鍵盤採用的即時備援文字也經過這裡。已暫存的定稿送達時不再重複處理。 |
| 雲端結果及語系 | [Dropline](../../ios/HEXShared/Fork/ForkDroplineClient.swift)、[Qwen-Audio 串流](../../ios/HEXShared/Fork/ForkDashScopeClient.swift)、[Qwen-Audio 非即時](../../ios/HEXShared/Fork/ForkDashScopeBatch.swift)、[Qwen3-ASR-Flash](../../ios/HEXShared/Fork/ForkDashScopeQwen3.swift) 皆呼叫 [traditionalChinese](../../ios/HEXShared/Fork/ForkDroplineText.swift)，透過系統轉換處理文字，同時保留反引號內的程式碼、部分識別字及粵語「吓」。[Apple Speech](../../ios/HEXMobile/AppleSpeechTranscriber.swift) 傳回辨識或合併後的文字；[裝置端辨識](../../ios/HEXMobile/OnDeviceSpeechTranscriber.swift) 的 Hant/TW 對應是用於選擇語系，而非輸出轉換。雲端失敗後改用這些引擎時，同樣不會經過雲端解析器。 |

**順序。** Qwen-Audio 串流會先依「過濾語氣詞並潤色」設定送出 `disfluency_removal_enabled`；非即時與 Qwen3 不帶此參數。這是辨識服務端的改寫，收到定稿時已無法復原；無論開啟或關閉，都不影響本機規則。既有的羅馬字轉寫、詞語替換、學習修正、詞彙拼寫、數字與 `CleanupTagger`（英文模型另有獨立設定）都維持原樣，再照現況執行 App 專屬的 Apple Intelligence、翻譯與 [TranscriptFormatter](../../ios/HEXShared/Formatting/TranscriptFormatter.swift) 的樣式處理。翻譯成功便整理譯文，失敗則整理原文；翻譯時何時略過或補做詞語替換，仍由 `run` 決定。

新規則放在**樣式處理之後、Lowercase 之前**。上游樣式會先清除英文語氣詞；中文樣式的 `closingUnspacedGaps` 還會移除漢字旁的空格，若提早補間距，補上的空格會被刪掉。樣式處理後的第二次詞彙拼寫照舊保留，接著依序執行中英間距、語氣詞、既有小寫設定與法文間距。Mac 預設順序為台灣正體轉換、間距、語氣詞，本版只實作後兩項。原始辨識與中間階段照舊，不將定稿寫回 `heard` 供學習，也不新增紀錄。

**上游只改兩處，各一行。**

- 在 `DictationPipeline.format(_:language:)` 中，只替換 `let spelled = …` 這一行，讓原有拼寫結果先經過規則：`let spelled = ForkTranscriptRules.apply(VocabularySpelling.apply(vocabulary + DictationCorrections.spellings(corrections), to: styled), style: style, language: language)`。下一行的 `let cased = …` 維持不變。
- 在 `KeyboardLocalDictation.finishRecording(jobID:)` 中，通過取消檢查與 `guard let self, !job.interrupted` 的中斷分支後、建立紀錄與進入 `.finished` 之前，加上 `guard !text.isEmpty else { self.endQuietly("empty transcript"); return }`。若整段只有語氣詞，空字串就是正確結果，不得改回原文。[KeyboardBridge](../../ios/HEXShared/KeyboardBridge.swift) 不交付空字串；若停在 `.finished`，[鍵盤](../../ios/HEXKeyboard/KeyboardViewController.swift) 就不會呼叫 `markDelivered`，即時草稿也無法循正常結束流程收回。中斷與復原路徑已有非空檢查，App 也只複製非空結果。

**範圍限於定稿。** 不更動即時預覽、游標兩側原有文字或手動輸入。[Type as I speak](../../ios/HEXKeyboard/KeyboardLiveTyping.swift) 通常會收回草稿並換成定稿；但若使用者在辨識完成前就先送出草稿，已送出的文字無法事後修改。引文、單位與大小寫的保護僅適用於 fork 規則收到的文字；例如上游英文樣式若已刪去 `5 um wide` 的 `um`，這一層無法補回。

## Swift 規則

在 `HEXShared/Fork` 新增無狀態的 `nonisolated enum ForkTranscriptRules`。入口 `apply(_:style:language:)` 遇到 Verbatim 時原樣傳回，其他樣式先整理間距，再移除語氣詞。兩個純函式皆可單獨測試，不讀取偏好設定、日期或語言服務；使用 Foundation，且正規表示式只編譯一次。

審查後補充：只在定稿語系為英文、中文（含粵語）或未知時移除英文語氣詞。葡萄牙文、德文及其他語系保留 `um`／`uh`，中文語氣詞與中英間距規則照常。Notes 逐項整理條列正文，只移除整理後為空的項目；保留項目的標記，補齊同一份清單的編號，整份條列都沒有正文時才回傳空字串。

- **間距採用 pangu 子集。** 相鄰的漢字（`Script=Han`）與 ASCII 英數字（`[A-Za-z0-9]`）之間補一個半形空格，雙向皆補，原有間距不重複加。遇到「漢字＋左彎引號 `“` 或 `‘`＋ASCII 英數字」或「ASCII 英數字＋右彎引號 `”` 或 `’`＋漢字」，只在漢字和引號之間補空格。例如 `改“SwiftUI”` 變成 `改 “SwiftUI”`。中文側逐字沿用下方 `closeUpCjk` 的字集、左右條件與兩輪替換：第一輪可去除引號內的空格，第二輪才看得到引號外的中文。保留斷行，不做全字串的空白正規化。引文保護是下一步刪語氣詞的規則，不套用到間距。只實作上述邊界，不要用「所有非 ASCII 都算中文」替代。預估 35–65 行 Swift；網址、括號、運算子、日韓文與特殊標點不保證等同完整 pangu。完整移植預估數百行，還得跟進原版規則順序、授權與測試；現有 6 個間距案例不需要這筆維護成本。
- **語氣詞照原規則移植。** 以下附錄為比對基準，包含詞首清單與兩次 `orphanedStart`，不可改成通用的 trim 或忽略大小寫。先清除全文開頭，辨認整段是否只有語氣詞，再交替處理引文與一般片段；引文即使為空，也要保留其位置。每個一般片段先處理中文，再以更新後的片段處理英文，最後只再清除一次全文開頭。不要刪掉引文後的「啊」或每行開頭的頓號。
- **處理 Swift 與 JS 的差異。** 以 `NSRegularExpression` 在每輪不變的輸入上收集 UTF-16 範圍，依序重組結果。prefix、offset、句首與下一個字的判斷皆以該輪輸入為準，不要用 Swift 的字元數切分 UTF-16。明確列出 JS 的 ASCII `\w`、`\d`、`\b` 與空白字元集，不直接套用 ICU 同名類別，同時保留 `\p{L}`、`\p{N}` 的 Unicode 語意。僅兩個 pause 模式啟用多行錨點。補測非 BMP 漢字、emoji、CRLF、U+2028 與 U+2029，避免切斷字元或誤將換行當作水平空白。

## 檔案與驗收

| 新增或修改檔案 | 預估行數 | 用途 |
| --- | ---: | --- |
| `ios/HEXShared/Fork/ForkTranscriptRules.swift` | 130–210 | 入口、兩條規則與所需的替換邏輯，含上述間距子集。 |
| `ios/HEXMobileTests/Fork/qa-transcript-rules.json` | 約 38 | 直接複製附錄的兩組對照，不改輸入也不正規化空白；日後可從兩份 TS 測試的 `cases` 物件匯出同一份 JSON。 |
| `ios/HEXMobileTests/Fork/ForkTranscriptRulesTests.swift` | 80–130 | 逐筆測試純函式，再以固定字串執行實際的 `DictationPipeline`。 |
| `ios/HEXShared/DictationPipeline.swift`、`ios/HEXKeyboard/KeyboardLocalDictation.swift` | 各 1 行 | 前者替換一行，後者新增一行；不更動辨識器或畫面。 |
| `FORK.md` | 約 5–10 | 以英文記錄兩處掛勾、定稿範圍、測試位置，以及與完整 pangu 的差異。 |

[project.yml](../../ios/project.yml) 已讓 App 與鍵盤同時編譯 `HEXShared`，測試 target 也會納入整個 `HEXMobileTests`。比照 [現有 JSON 測試](../../ios/HEXMobileTests/Fork/ForkThreeLanguageEnglishWordsTests.swift)，透過 `Bundle(for: Self.self)` 讀取測試資源，不將 fixture 打包進 App 或鍵盤，也不修改 XcodeGen 或產生的專案檔。

1. 對 JSON 的 26 筆 `removeFillers` 與 6 筆 `spaceCjk` 逐筆比對 UTF-8，失敗時列出輸入與預期值。這 32 筆只測純函式，不套用會增刪句點的 iOS 樣式。另測 `說 “ 好 ” 吧` → `說“好”吧`、換行、引號內的程式碼，以及整段被刪成空字串的情境。
2. 以中文 Polished 執行首段範例，關閉翻譯及選用的清理功能；另設一組詞語替換，將英文單字換成 `Hex`，確認替換先於間距，且開啟小寫設定時仍輸出 `hex`。透過 `run` 確認 `heard` 與原輸入一致；翻譯測試則以假引擎回傳中英混排譯文，確認只整理最終輸出。測試結束後還原更動過的測試偏好設定。
3. 驗證 Verbatim 不會新增空格或去除語氣詞，Casual 與 Notes 也不會失去既有句尾與條列樣式；英文清理依上游設定運作。App 與鍵盤共用同一個 `run`，不會因辨識來源或 Qwen 串流開關不同而跳過。對照原始碼中上表三個 `run` 呼叫端，並搭配假辨識結果與既有提供者測試驗證，不需實際呼叫雲端或取得憑證。
4. 在模擬器確認輸入只有語氣詞時，App 不會複製，鍵盤不會插入空白或標點，仍由鍵盤控制的即時草稿會收回，且下一次聽寫仍能正常開始；中斷復原也不會留下空的待插入結果。模擬器僅驗證定稿交付，不作為實機辨識品質的證明。

在配有 Xcode 26 以上、XcodeGen 2.46.0 以上及 iOS 模擬器的 Mac 上執行。先以 `xcrun simctl list devices available` 查詢 iPhone 模擬器的 UDID 並設定 `SIM_UDID`，再從 repo 根目錄執行：

```sh
cd ios
scripts/fetch-cleanup-model.sh
xcodegen generate
xcodebuild test -project HEXMobile.xcodeproj -scheme HEXMobile \
  -destination "platform=iOS Simulator,id=${SIM_UDID:?set an iPhone simulator UDID}" \
  -only-testing:HEXMobileTests/ForkTranscriptRulesTests \
  -only-testing:HEXMobileTests/SpokenCleanupRulesTests \
  -only-testing:HEXMobileTests/TranslationPasteSwitchTests \
  -only-testing:HEXMobileTests/ForkDroplineTests/testSuccessfulDictationConvertsOnlyTheChineseScript \
  -only-testing:HEXMobileTests/ForkDashScopeLiveTranscriberTests/testSettledAndTentativeWordsAreTraditionalChinese \
  -only-testing:HEXMobileTests/ForkDashScopeBatchTests/testAnswerIsReadFromOutputTextInTraditionalChinese \
  -only-testing:HEXMobileTests/ForkDashScopeQwen3Tests/testAnswerIsReadFromTheFirstChoiceInTraditionalChinese \
  -only-testing:HEXMobileTests/KeyboardBridgeTests
```

## 附錄：移植與測試基準

`removeFillers` 的分支條件會受替換順序與字串位置影響；以下保留規則原文，以便逐條對照。

```ts
const quoted = /(```[\s\S]*?```|`[^`\n]*`|「[^」]*」|『[^』]*』|“[^”]*”|"[^"\n]*"|‘[^’]*’|(?<!\w)'[^'\n]+'(?!\w))/gu
const requestStart = /^(?:[請请幫帮]|我(?:想|[覺觉]得|需要|[們们])|你(?:可以|可不可以|可唔可以|能|有|知)|所以|但是|可是|另外|然[後后]|[現现]在|其[實实]|[為为]什[麼么]|能不能|可不可以|[這这][個个])/
const chinesePause = /(^|[，,。！？!?；;][ \t]*)((?:[啊嗯哎欸誒诶呃][，,。][ \t]*)+)(?=[\p{L}\p{N}])/gmu
const englishPause = /(^|[，,。！？!?；;][ \t]*|\.[ \t]+|[ \t]+)(?:(?:[Uu]m+|[Uu]h+)(?:[，,][ \t]*|[.?][ \t]+|[ \t]+))+(?=[\p{L}\p{N}])([a-z]+\b)?/gmu
const sentenceStarter = /^(?:a|actually|after|are|can|could|do|how|is|it|let|not|please|so|that|the|there|this|we|what|when|which|why|would|you)$/
const orphanedStart = /^(?:[，,、。；;：:\s]|\.(?=\s)|呃(?=[，,][ \t]*[，,]))+/u

export function removeFillers(text: string): string {
  text = text.replace(orphanedStart, "")
  if (/^\s*(?:(?:啊[，,]\s*啊|呃|[Uu]m+|[Uu]h+)[，,。. \t\n]*)+$/u.test(text)) return ""

  return text.split(quoted).map((part, index) => {
    if (index % 2) return part
    return part
      .replace(chinesePause, (match, prefix: string, sounds: string, offset: number) => {
        if (/^呃[，,]/.test(sounds) || requestStart.test(part.slice(offset + match.length))) return prefix
        const startsSentence = prefix ? /[。！？!?]/.test(prefix) : index === 0 || offset > 0
        return startsSentence ? prefix + sounds.replace(/^(?:啊[，,][ \t]*)+/, "") : match
      })
      .replace(englishPause, (match, prefix: string, word: string | undefined, offset: number, input: string) => {
        if (/\d$/.test(input.slice(0, offset)) && /^\s+$/.test(prefix)) return match
        const startsSentence = offset === 0 || input[offset - 1] === "\n" || /[。！？.!?]/.test(prefix)
        const next = word && startsSentence && sentenceStarter.test(word) ? word[0].toUpperCase() + word.slice(1) : word ?? ""
        return prefix + (/^[,;!?]$/.test(prefix) && word ? " " : "") + next
      })
  }).join("").replace(orphanedStart, "")
}
```

間距子集只取代 `pangu.spaceText`；其後的兩輪清理照下列定義，不改字集：

```ts
const CJK = "[\\p{Script=Han}\\u3001-\\u303f\\uff01-\\uff0f\\uff1a-\\uff20\\uff3b-\\uff40\\uff5b-\\uff65]"
/** Ellipses and middle dots, which Chinese writes without spaces too; only next to Chinese, so English "… ·" stays. */
const DOTS = "[…‥⋯·・]"
// Curly quotes count only on their Chinese side: 說 “好” 吧 closes up, 改 “SwiftUI” and English “a” “b” keep theirs.
const CJK_LEFT = `(?:${CJK}|${CJK}[”’]|[“‘])`
const CJK_RIGHT = `(?:${CJK}|[“‘]${CJK}|[”’])`
// Horizontal whitespace only, so line and paragraph breaks stay.
const BLANK = "[^\\S\\r\\n\\u2028\\u2029]+"
const SPACE_BETWEEN_CJK = new RegExp(`(${CJK_LEFT})${BLANK}(?=${CJK_RIGHT}|${DOTS})|(${DOTS})${BLANK}(?=${CJK_RIGHT})`, "gu")

/** Two passes: spaces inside quotes (“ 好 ”) go first, so the quote's Chinese side shows for the spaces outside it. */
function closeUpCjk(text: string): string {
  return text.replace(SPACE_BETWEEN_CJK, "$1$2").replace(SPACE_BETWEEN_CJK, "$1$2")
}
```

下列 JSON 提供 Swift 測試中 26 筆 `removeFillers` 與 6 筆 `spaceCjk` 案例的預期值，不需要 Mac 個人設定檔即可執行：

```json
{
  "removeFillers": {
    "，這個請你晚上大概 8:30 的時候再叫我，重新繼續做吧。": "這個請你晚上大概 8:30 的時候再叫我，重新繼續做吧。",
    "、 好": "好",
    "，": "",
    "呃，，這個": "這個",
    " \t，,。；;：: . 好": "好",
    ".env 檔": ".env 檔",
    "... 好": "... 好",
    "「啊」，對": "「啊」，對",
    "！好\n、 好": "！好\n、 好",
    "啊，我已經問了，他同意了，直接 merge 吧。": "我已經問了，他同意了，直接 merge 吧。",
    "先停一下。啊，明天再說。": "先停一下。明天再說。",
    "他說「啊，明天再說」啊，昨天就說了。": "他說「啊，明天再說」啊，昨天就說了。",
    "啊，啊。呃，幫我看一下。": "幫我看一下。",
    "先不要安裝，呃，等我確認。": "先不要安裝，等我確認。",
    "嗯，請你試試。哎，我想知道結果。": "請你試試。我想知道結果。",
    "誒，你可以幫我嗎？": "你可以幫我嗎？",
    "啊，啊。呃 um": "",
    "好啊，嗯，好。對啊，我就是要那個。": "好啊，嗯，好。對啊，我就是要那個。",
    "嗯。": "嗯。",
    "啊？": "啊？",
    "哎呀，打呃是什麼？": "哎呀，打呃是什麼？",
    "Um, can you check? Uh, we can.": "Can you check? We can.",
    "Um, uh, iOS is fine.": "iOS is fine.",
    "So um after lunch\nUm,幫我確認": "So after lunch\n幫我確認",
    "把「嗯，請你」和 `um, value` 留下。": "把「嗯，請你」和 `um, value` 留下。",
    "Album, UH, umbrella, uh-huh, 5 um wide, and src/um.ts.": "Album, UH, umbrella, uh-huh, 5 um wide, and src/um.ts."
  },
  "spaceCjk": {
    "我用Hex打字": "我用 Hex 打字",
    "今天有3個bug要修": "今天有 3 個 bug 要修",
    "你 好 世 界": "你好世界",
    "說 “好” 吧，改 “SwiftUI”": "說“好”吧，改 “SwiftUI”",
    "Hello world, already spaced 中文 OK": "Hello world, already spaced 中文 OK",
    "第一行用API\n第二行": "第一行用 API\n第二行"
  }
}
```
