# Hex Mac：Qwen-Audio 3.1 串流與非即時

2026-12-06，HEX-83（DER-432），規劃。範圍為 `stable` 的 Mac App，基準為 `d20c9f0ee`（v3.6.1 加上 fork PR，含 #60 的 Qwen3-ASR-Flash）。設計稿為 `docs/design/mac-qwen-audio-3-1.pen`，匯出圖檔位於 `docs/design/mac-qwen-audio-3-1/`。

這份計畫寫給負責實作的 agent。第 16 節各項先依「推薦」實作；擁有者改選時，再依該項的「改選時」調整。遇到計畫未涵蓋的設計決定，或同一個問題連續修正 2 次仍失敗時，停下並交回撰寫計畫的模型，不要自行猜測。動工前須先取得擁有者核准的設計稿。

## 0. 已定案（不重議）

沿用 `docs/plans/mac-qwen3-asr-flash.md` 第 0 節與 #60 的決定：

1. 雲端服務位於模型選擇器的「自訂辨識服務」區段；Dropline、Qwen 與本機模型三者互斥；雲端辨識失敗時，由本機模型轉寫同一段錄音並記錄原因。
2. DashScope 的 API 金鑰只須輸入一次，儲存在 Hex Fork 的鑰匙圈（service 為 `anomaly.hex.fork.dashscope`，account 為資料夾路徑）。新增的兩個模型共用同一把金鑰與同一個主機，不另外輸入。
3. 語言一律自動，不傳送語言提示。
4. 單次聽寫的雲端等待上限為 25 秒（`DICTATE_BUDGET`）。
5. 介面文字固定使用台灣正體中文，不經由 `desktop::i18n`，也不出現「Hex」。

不在範圍內：會議、Annotate、`/transcriptions`、`/streams`、iOS、超級熱詞、預編譯熱詞 ID、游標前文字、Labs › Stop phrase 對雲端串流的支援。

## 1. 結論

- Mac 補上 iPhone 已有的兩個模型：「Qwen-Audio 3.1 串流」（`qwen-audio-3.1-asr-flash-message`，WebSocket）與「Qwen-Audio 3.1 非即時」（`qwen-audio-3.1-asr-flash`，HTTPS 單次請求）。連同既有的 Qwen3-ASR-Flash，共三個 Qwen 模型，共用同一組主機與金鑰。
- 選擇器的 Qwen 區塊改為一個服務列「Qwen（阿里雲百煉）」（主機、刪除）加上三個模型列（使用／使用中）。General 的「使用 Qwen3-ASR-Flash 辨識」改為「使用 Qwen 辨識」，開啟時使用上次選擇的模型（D2、D3）。
- 串流模型：按住快速鍵錄音時，聲音以 16 kHz s16le 經由 WebSocket 即時送出；Labs › Live text 開啟時，DashScope 的中間結果顯示在 HUD 既有的即時文字區（D1）。放開後補送剩餘錄音並送出 finish-task，採用同一條連線的結果作為最終文字，不重送整段錄音。若連線失敗、逾時或錄音無法對應，則改以新連線將整段錄音（Ogg Opus）重送一次；若仍失敗，則退回本機模型。
- 非即時模型：放開後將整段錄音（縮短長停頓後的 Ogg Opus）以單次 `POST /api/v1/services/aigc/multimodal-generation/generation` 送出，重試、逾時與退回行為與 Qwen3-ASR-Flash 相同。
- 兩個模型都會將 Hex 字典轉成熱詞（每個詞權重 5，最多 2,000 個），`keep_dialect` 一律為 true，結果轉成正體中文。
- upstream 檔案只修改 `build.rs` 1 行（編譯 WebSocket 的 Swift bridge，D5）。錄音中的掛勾沿用既有的 `src/fork/dropline/live.rs`（`dictation.rs` 以 `#[path]` 引入的 fork 檔案），聽寫結束的掛勾沿用 `fork::dropline::job`／`wait`。
- fork 畫面只在 `ui.live()` 時繪製，scene 與測試中不繪製，goldens 維持不變。

## 2. 參考來源與一處更正

- iOS 實作（`ios-stable`）：`ios/HEXShared/Fork/ForkDashScopeRequests.swift`（run-task、事件、句子）、`ForkDashScopeClient.swift`（失敗、WebSocket、`ForkDashScopeRun`）、`ForkDashScopeBatch.swift`（非即時）、`ForkDashScopeRecognition.swift`（交接、重送、退回）、`ForkDashScopeLiveWords.swift`、`ForkDashScopeVocabulary.swift`、`ForkDashScopeSettings.swift`。
- iOS 計畫：`ios-stable` 的 `docs/plans/ios-qwen-dashscope.md`（第 9–11 節）與 `docs/plans/ios-qwen-batch.md`（第 5、10 節的 live 測試結果）。
- Mac：`src/fork/qwen3.rs`、`src/fork/qwen3/{request,store}.rs`、`src/fork/dropline.rs`、`src/fork/dropline/live.rs`、`src/rune_ui/fork_dropline.rs`、`src/rune_ui/fork_dropline/qwen3.rs`、`src/dictation.rs`（`begin_stream`、`feed_stream`、`Recording`）、`src/dictation/live_text.rs`。

**更正：** brief 將串流模型的 id 寫成 `qwen-audio-3.1-asr-flash`。iOS 的對應如下：串流為 `qwen-audio-3.1-asr-flash-message`（`ForkDashScopeModel.stream`，WebSocket `/api-ws/v1/inference`），非即時為 `qwen-audio-3.1-asr-flash`（`ForkDashScopeModel.batch`，HTTPS multimodal-generation）。本計畫比照 iOS。

本次規劃未呼叫 DashScope：唯一的金鑰儲存在鑰匙圈中，brief 不允許存取。請求格式以 iOS 程式碼與 iOS 計畫記錄的 live 測試（2026-12-02，公用主機與業務空間主機皆回應 200）為準。

### 2.1 沿用 iOS 的部分，以及 Mac 不同之處

| 項目 | iOS | Mac（本計畫） | 原因 |
|---|---|---|---|
| 串流 endpoint 與 run-task | `wss://<host>/api-ws/v1/inference`；`format` pcm／opus、`sample_rate` 16000、`intermediate_result_enabled`、`heartbeat`、`keep_dialect` true | 相同 | — |
| 過濾語氣詞並潤色 | 設定頁開關，預設關閉 | 不做，一律傳送 `false`（D4） | Mac 沒有這個設定列 |
| 語言 | 選單；僅 `zh`／`en` 傳送 `language_hints` | 不傳送（第 0 節） | 沿用 Mac 的決定 |
| 熱詞 | 超級熱詞權重 50、其他 5，最多 2,000 個；可附帶 `vocabulary_id` | 每個詞權重 5，最多 2,000 個；不附帶 `vocabulary_id` | Mac 沒有超級熱詞與預編譯 ID 的設定 |
| 字典來源 | iPhone 清單、Mac 同步詞、hints | `crate::dictation::vocabulary::terms()`（與 Dropline、Qwen3 相同） | — |
| 即時文字的條件 | 鍵盤「Show what I say」開啟時才連線 | 錄音中一律串流；Labs › Live text 開啟時才顯示（D1） | Mac 的即時文字開關為 Labs › Live text |
| 交接的錄音識別 | 錄音檔的 frame 數與前 16,000 frame | 同一行程：已送出的前 16,000 個樣本與最終 clip 逐一相等，且已送樣本數不超過 clip 長度加 0.5 秒；放開後補送剩餘樣本 | 同一行程可取得完整 clip，無須容許少送 |
| 交接等待 | 10 秒，同時受 budget 限制 | 相同 | — |
| 重送 | 新連線、`format: opus`、每 3,200 bytes 為一段；上限 178 秒 | 相同 | — |
| 非即時 body | `input.messages`、`parameters`（`format: opus`、`sample_rate: "16000"` 字串、`keep_dialect`、`vocabulary`）；header `X-DashScope-SSE: disable` | 相同，但不傳送 `X-DashScope-SSE` | `client::Request` 沒有自訂 header 欄位；DashScope 預設即為非 SSE，由第 11.1 節的 live 測試確認 |
| 非即時上限、逾時、重試 | 298 秒；`10 s + bytes/30 ms`；502–504 與網路錯誤剩餘 5 秒以上時重試一次 | 相同（沿用 `request.rs`） | — |
| WebSocket | `URLSessionWebSocketTask`，ephemeral session | 相同，經由 Swift bridge（D5） | 與 iOS 行為一致，走系統 proxy |
| 繁體轉換 | `ForkDroplineClient.traditionalChinese` | `crate::fork::dropline::traditional` | 同一套規則的 Mac 實作 |

## 3. 使用者看到的行為

括號內為設計稿的 frame 名稱，淺色與深色各一張。

1. **未新增**（`Picker · Qwen 未新增`）：將選擇器「All speech models」捲動到底部，「自訂辨識服務」下方依序顯示 Dropline 列（不變）、分隔線、「Qwen（阿里雲百煉）」與「新增…」。
2. **表單**（`Picker · Qwen 表單`）：與 #60 相同，僅將名稱改為「Qwen（阿里雲百煉）」。驗證中與驗證失敗的畫面及文字不變（#60 設計稿的 `Picker · Qwen3 金鑰無效` 同樣更換名稱）。
3. **已儲存**（`Picker · Qwen 串流使用中`）：服務列顯示「Qwen（阿里雲百煉）」，下方灰字為主機，右側為「刪除」。下方三個模型列向右縮排 16 px，依序為「Qwen-Audio 3.1 串流」「Qwen-Audio 3.1 非即時」「Qwen3-ASR-Flash」（與 iOS 選單順序相同），右側顯示「使用」或藍點加「使用中」。模型列不附說明文字，儲存後不會自動選用。
4. **使用**：點擊模型列的「使用」後，該模型成為聽寫服務並關閉選擇器；Dropline 取消選用；原本使用中的本機模型改為顯示「失敗時改用」。
5. **上次失敗**（`Picker · Qwen 上次失敗`）：最近一次 Qwen 聽寫退回本機時，使用中的模型列名稱下方會多一行黃字「<多久前>改用 <本機模型>：<原因>」，於該模型下一次成功回答時消失（本機或 Dropline 的聽寫成功不會清除）。這筆紀錄只保存在記憶體中，重開 App 後不保留（與 #60 相同），依模型各存一筆，黃字顯示在失敗的那個模型列（§18 第 4 項）。
6. **刪除**：點選服務列的「刪除」→ 出現紅色「確定刪除？」→ 刪除金鑰與設定檔，三個模型列一併消失並回到未新增狀態。若刪除時正在使用中，則切回本機模型。
7. **General**（`General · Qwen 串流使用中`、`General · Qwen 上次失敗`）：Speech model 的值為使用中的模型名稱（例如「Qwen-Audio 3.1 串流」），下方為灰字「失敗時改用 <本機模型>」或黃字退回原因（既有邏輯；General 只在使用中的模型就是失敗的模型時顯示黃字）。開關列包含「使用 Dropline 辨識」（已設定 Dropline 時）與「使用 Qwen 辨識」（已設定 Qwen 時）。開啟「使用 Qwen 辨識」會選用上次選擇的模型（未曾選過時為 Qwen3-ASR-Flash），並關閉 Dropline；關閉時回到本機模型。
8. **串流模型的聽寫**（按住快速鍵）：
   - 錄音成為有效錄音（超過按住門檻）後開始連線，從錄音的第一個樣本（含 pre-roll）開始送出。
   - Labs › Live text 開啟時，HUD 的即時文字區顯示 DashScope 的結果：已結束的句子為 stable，還在說的句子為 tentative，皆轉成正體中文。畫面沿用 upstream 既有實作，未修改。關閉時不顯示，但錄音期間仍持續串流（D1）。
   - 放開後插入同一條連線的最終文字；失敗時依第 7 節重送或退回。
   - `hex dictation start`／`stop` 與快速鍵走同一條 `RecognitionControl::Capture` 路徑（`CaptureKind::Hotkey`），因此同樣串流並交接。只有 local API `POST /dictations` 這類 programmatic 錄音（`start_programmatic`）upstream 原先即不串流（`begin_stream` 僅對快速鍵錄音呼叫），放開後直接整段重送。一般取消的錄音其 session 在取消時即結束（§18），因此 programmatic 錄音不會接到它；保留取消文字的 `CancelSpoken` 路徑除外（§18 第 1 項已知限制）。
9. **非即時模型與 Qwen3-ASR-Flash 的聽寫**：錄音中不連線、不顯示即時文字，放開後送出單次請求。
10. **History**：Speech model 欄位顯示模型名稱；退回本機時顯示「<本機模型>（<模型名稱> 失敗後改用）」，例如「Qwen3-ASR 0.6B（Qwen-Audio 3.1 串流 失敗後改用）」。
11. **其他不變**：會議、Annotate、`/transcriptions`、`/streams` 維持使用本機模型；從選單列改選本機模型時，Dropline 與 Qwen 皆取消選用；設定不寫入 `settings.json`，因此沒有 `hex settings` key。

## 4. 資料流

```mermaid
flowchart TD
    Chunk[每段錄音：dictation/audio.rs<br/>capture.begin_stream] --> Hook{src/fork/dropline/live.rs<br/>fork_dropline_live}
    Hook -->|沒有選用雲端| Upstream[upstream 本機串流]
    Hook -->|選用串流模型| Feed[qwen3::live::feed<br/>16 kHz s16le，每 100 ms]
    Feed --> Run[qwen3::run::Run<br/>WebSocket run-task]
    Run -->|result-generated| Partial[Partial stable + tentative<br/>轉正體]
    Partial -->|Labs › Live text 開著| Plate[recording.live_text Publisher<br/>HUD 既有畫面]
    Release[放開：parakeet.rs submit] --> Job[fork::dropline::job]
    Job -->|串流模型| Finish[qwen3::live::finish<br/>比對錄音、補送尾段、finish-task、park]
    Wait[推論 worker：fork::dropline::wait] --> T[qwen3::transcribe]
    T -->|串流| Take[取 park 的 Run，最多等 10 秒]
    Take -->|失敗可重送或沒有 park| Resend[新連線整段 opus]
    T -->|非即時| Batch[HTTPS multimodal-generation]
    T -->|Qwen3| Q3[既有 compatible-mode]
    Take & Resend & Batch & Q3 -->|成功| Text[取代本機文字]
    Take & Resend & Batch & Q3 -->|失敗| Local[本機模型轉寫同一段錄音]
```

## 5. 程式結構

### 5.1 檔案總表

| 檔案 | 新增或修改 | 內容 |
|---|---|---|
| `build.rs` | 修改（upstream，1 行） | `compile_swift_bridge("fork/screen_text", …)` 該行之後加入 `compile_swift_bridge("fork/dashscope_socket", "HEXForkDashScopeSocketBridge", &[], None);` |
| `src/fork/dashscope_socket.swift` | 新增 | WebSocket bridge（5.3） |
| `src/fork/qwen3.rs` | 修改（fork 檔案） | `Model`、`Provider.model`、`select_model`、`transcribe` 分流、`PROVIDER_NAME`（5.2） |
| `src/fork/qwen3/store.rs` | 修改 | JSON 加入 `model` 欄位（5.2） |
| `src/fork/qwen3/request.rs` | 修改 | `Failure::TaskFailed`、`resend_cannot_help`、`send_with_retry`、`hotwords`，並將 `base64` 改為 `pub(super)`（5.4） |
| `src/fork/qwen3/batch.rs` | 新增 | 非即時模型的 body、回應、送出（5.5） |
| `src/fork/qwen3/stream.rs` | 新增 | 串流的 run-task、finish-task、事件解析、句子、`join`、s16le 轉換（5.6） |
| `src/fork/qwen3/run.rs` | 新增 | 單一 run-task 的 WebSocket（`Run`）與 `Socket` trait（5.7） |
| `src/fork/qwen3/socket.rs` | 新增 | Swift bridge 的 Rust 端（5.3） |
| `src/fork/qwen3/live.rs` | 新增 | 錄音中的 session、交接與重送（5.8） |
| `src/fork/dropline.rs` | 修改（fork 檔案） | `Cloud::Qwen(Model)`、`job` 交接、`transcribe` 分流，並將 `new_session` 改為 `pub(crate)`（5.9） |
| `src/fork/dropline/live.rs` | 修改（fork 檔案） | 選用串流模型時，將錄音交給 `qwen3::live::feed` 並發布即時文字（5.10） |
| `src/rune_ui/fork_dropline.rs` | 修改（fork 檔案） | 名稱、狀態、General 開關（5.11） |
| `src/rune_ui/fork_dropline/qwen3.rs` | 修改（fork 檔案） | 服務列與三個模型列（5.11） |
| `FORK.md` | 修改 | 第 13 節 |
| `docs/design/mac-qwen-audio-3-1.pen`、`docs/design/mac-qwen-audio-3-1/*.png` | 已在本計畫分支 | 設計稿 |

不改：`Cargo.toml`、`Cargo.lock`、`src/parakeet.rs`、`src/dictation/live_text.rs`、`src/rune_ui.rs`、`src/rune_ui/general.rs`、`src/rune_ui/picker*.rs`、`src/macos_rune.rs`、`src/fork/dropline/client.rs`、`scripts/*-exceptions.txt`、labs、`site/`、`docs/features/`。新增檔案皆置於 `src/fork/qwen3/` 子資料夾，每個檔案的非測試行數均低於 800 行。

### 5.2 `src/fork/qwen3.rs` 與 `store.rs`

模組文件第一段改為：DashScope（阿里雲百煉）的三個 Qwen 模型作為雲端聽寫服務，共用一組主機與金鑰；串流模型於錄音中送出聲音，另外兩個則於放開後送出整段錄音。

```rust
mod batch;
pub(crate) mod live;
mod request;
mod run;
mod socket;
mod store;
mod stream;

/// The service's name in the picker's provider row and its form.
pub const PROVIDER_NAME: &str = "Qwen（阿里雲百煉）";
pub const DEFAULT_HOST: &str = "dashscope.aliyuncs.com";   // 不變
const KEYCHAIN_SERVICE: &str = "anomaly.hex.fork.dashscope"; // 不變
const MAX_KEPT_SECONDS: usize = 298;                        // 非即時與 Qwen3
const DICTATE_BUDGET: Duration = Duration::from_secs(25);   // 不變

/// Which DashScope model transcribes a dictation, in the picker's order.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Model { Stream, Batch, Qwen3 }

impl Model {
    pub const ALL: [Model; 3] = [Model::Stream, Model::Batch, Model::Qwen3];
    pub fn id(self) -> &'static str;      // "qwen-audio-3.1-asr-flash-message" | "qwen-audio-3.1-asr-flash" | "qwen3-asr-flash"
    pub fn title(self) -> &'static str;   // "Qwen-Audio 3.1 串流" | "Qwen-Audio 3.1 非即時" | "Qwen3-ASR-Flash"
    pub(crate) fn log_name(self) -> &'static str; // "dashscope-stream" | "dashscope-batch" | "dashscope-qwen3"
    fn from_id(id: &str) -> Option<Self>;
}

pub struct Provider { pub host: String, pub selected: bool, pub model: Model }

pub fn model() -> Model;                  // provider 的 model；沒有 provider 時 Model::Qwen3。測試時讀 thread-local
#[cfg(test)] pub(crate) fn use_model_for_test(model: Model); // 預設 Model::Qwen3
pub fn select_model(model: Model) -> Result<(), String>;
pub(crate) fn transcribe(model: Model, samples: &[f32], vocabulary: &[String], submitted: Instant)
    -> Result<String, request::Failure>;
pub(crate) fn credentials() -> Result<(String, String), request::Failure>; // 原本的 private fn 改 pub(crate)
```

- 刪除 `NAME` 常數；原本使用處改用 `Model::Qwen3.title()`、`PROVIDER_NAME` 或 `model.title()`（編譯器會列出全部位置）。`request.rs` 的 `MODEL` 常數改用 `Model::Qwen3.id()`，不採保留常數並加測試確認相等的方案。
- `select(true)`：維持既有行為，只將 `selected` 設為 true，模型不變。`select_model(model)`：沒有 provider 時回傳「沒有設定 Qwen」；其餘採用與 `select(true)` 相同的 Dropline 互斥與還原邏輯，但寫入的 `Provider` 為 `{ model, selected: true, ..舊值 }`，且只存檔一次。模型與選用狀態都未變動時，直接回傳 `Ok`。
- `set_selected` 存檔時一併帶入目前的 `model`。
- `save(host, key)`：新的 provider 須帶入 `model`；有舊 provider 時沿用舊值，否則為 `Model::Qwen3`。其餘步驟不變。
- 錯誤文字「沒有設定 Qwen3-ASR-Flash」改為「沒有設定 Qwen」。
- `transcribe(model, samples, vocabulary, submitted)`：
  - `Model::Qwen3`：維持既有流程（不使用 `submitted`）。
  - `Model::Batch`：呼叫 `batch::transcribe(samples, vocabulary, Instant::now() + DICTATE_BUDGET)`（5.5）。
  - `Model::Stream`：呼叫 `live::final_text(samples, vocabulary, submitted, Instant::now() + DICTATE_BUDGET)`（5.8）。
- `selected()` 的測試寫法不變；`model()` 在 `cfg(test)` 下讀取 `MODEL_FOR_TEST` thread-local，寫法比照 `SELECTED_FOR_TEST`。

`store.rs`：

```rust
#[derive(Deserialize, Serialize)]
struct Saved {
    host: String,
    selected: bool,
    #[serde(default)]
    model: Option<String>,
}
```

- 讀取：`model` 缺少或無法辨識時，預設為 `Model::Qwen3`（#60 產生的檔案沒有這個欄位，升級後行為不變）。
- 寫入：一律寫入 `"model": model.id()`。檔名維持 `fork/dashscope-qwen3.json`，不搬移。
- log 文字中的「Qwen3-ASR-Flash settings」改為「Qwen settings」。

### 5.3 WebSocket：`src/fork/dashscope_socket.swift` 與 `src/fork/qwen3/socket.rs`

Swift 端（寫法比照 `src/fork/screen_text.swift`：`@_cdecl`、C 字串、由呼叫端釋放）：

```swift
@_cdecl("hex_fork_dashscope_socket_open")
public func open(_ url: UnsafePointer<CChar>, _ key: UnsafePointer<CChar>) -> UnsafeMutableRawPointer
@_cdecl("hex_fork_dashscope_socket_send")
public func send(_ socket: UnsafeMutableRawPointer, _ bytes: UnsafePointer<UInt8>, _ count: Int, _ binary: Bool, _ timeoutMs: UInt32) -> Int32
@_cdecl("hex_fork_dashscope_socket_receive")
public func receive(_ socket: UnsafeMutableRawPointer, _ timeoutMs: UInt32, _ status: UnsafeMutablePointer<Int32>) -> UnsafeMutablePointer<CChar>?
@_cdecl("hex_fork_dashscope_socket_close")
public func close(_ socket: UnsafeMutableRawPointer)
@_cdecl("hex_fork_dashscope_socket_free")
public func free(_ text: UnsafeMutablePointer<CChar>?)
```

- 單一 `final class Socket`：使用 static 的 `URLSession(configuration: .ephemeral)`（確保金鑰不進入磁碟快取）；`URLRequest` 帶入 `Authorization: Bearer <key>`；建立 `webSocketTask(with:)` 後立即呼叫 `resume()`。`open` 以 `Unmanaged.passRetained` 回傳 handle，`close` 呼叫 `task.cancel(with: .normalClosure, reason: nil)` 後再 `release`。
- 接收：`open` 時啟動接收迴圈，每次 `task.receive` 完成後，將 `.string` 訊息放進由 `NSCondition` 保護的佇列並 broadcast（實作以 `NSCondition` 取代 `NSLock`＋`DispatchSemaphore`，以免失敗後再次接收時卡住）；`.data` 訊息略過；發生錯誤時記下狀態碼、broadcast 一次後結束迴圈。`receive` 以 `wait(until:)` 等待條件（`timeoutMs`）：有訊息時回傳 `strdup` 的字串；逾時則回傳 nil 並設 `status = -2`（連線仍可用；Rust 端 `Bridge::receive` 將 `-2` 對應為 `Ok(None)`，`failure(-2)` 只用於 `send`）；連線已失敗時回傳 nil 並設 `status`。
- 狀態碼：失敗時若 `task.response as? HTTPURLResponse` 有狀態碼即採用（握手遭拒），否則為 `-1`。`send` 以 semaphore 等待 `task.send` 的 completion：成功回傳 0，失敗回傳相同狀態碼，逾時回傳 `-2`。
- 不將 `Error.localizedDescription` 傳回 Rust（其中可能包含 URL）。

Rust 端 `socket.rs`：

```rust
pub(super) struct Bridge(*mut c_void);          // Send + Sync：URLSessionWebSocketTask 可跨執行緒使用
pub(super) fn connect(host: &str, key: &str) -> Bridge; // wss://{host}/api-ws/v1/inference
impl super::run::Socket for Bridge { … }
impl Drop for Bridge { fn drop(&mut self) { /* hex_fork_dashscope_socket_close */ } }
fn failure(status: i32) -> Failure;
```

`failure` 對應規則：401、403 → `KeyRefused(status)`；429 → `RateLimited`；其他正數 → `Network(format!("握手失敗（HTTP {status}）"))`；`-1` → `Network("連線中斷".into())`；`-2` → `Timeout`。

### 5.4 `src/fork/qwen3/request.rs` 的修改

1. `Failure` 末尾新增 `TaskFailed(String)`，`Display` 輸出為「DashScope 錯誤（{code}）」。
2. 新增：

   ```rust
   impl Failure {
       /// A whole-recording resend can't fix these: the key, the limit, the task, or the length.
       pub(super) fn resend_cannot_help(&self) -> bool {
           matches!(self, Self::NotConfigured | Self::Keychain(_) | Self::KeyRefused(_)
               | Self::RateLimited | Self::TaskFailed(_) | Self::TooLong | Self::Encoding(_))
       }
   }
   ```

3. 將 `recognize` 迴圈的主體抽離為：

   ```rust
   pub(super) fn send_with_retry(transport: &dyn Transport, url: &str, key: &str, body: Vec<u8>,
       ogg_bytes: usize, deadline: Instant, answer: &dyn Fn(u16, &[u8]) -> Result<String, Failure>)
       -> Result<String, Failure>;
   ```

   行為與目前的 `recognize` 完全相同（POST、`application/json`、每次逾時為 `min(timeout(ogg_bytes), 剩餘)`、可重試且剩餘 5 秒以上時重試一次）。`recognize` 改為組好 URL 後呼叫此函式，並傳入 `|status, body| answer(status, body, terms)`。`recognize` 的簽章與既有測試維持不變。
4. 新增：

   ```rust
   /// The streaming and batch models' `parameters.vocabulary`: each word at weight 5, trimmed,
   /// without duplicates (compared in lower case), at most 2,000 in order, each at most 64 characters.
   pub(super) fn hotwords(vocabulary: &[String]) -> Option<serde_json::Map<String, Value>>;
   ```

   為空時回傳 `None`。超過 64 個字元（`chars().count()`）的詞直接略過，不計入 2,000 個上限。
5. 將 `base64` 改為 `pub(super)`。

### 5.5 `src/fork/qwen3/batch.rs`（非即時）

```rust
const PATH: &str = "/api/v1/services/aigc/multimodal-generation/generation";
pub(super) fn body(ogg: &[u8], hotwords: Option<&Map<String, Value>>) -> Vec<u8>;
pub(super) fn answer(status: u16, body: &[u8]) -> Result<String, Failure>;
pub(super) fn transcribe(samples: &[f32], vocabulary: &[String], deadline: Instant) -> Result<String, Failure>;
```

`transcribe` 依序執行：`credentials()` → `shorten_pauses` → 超過 `MAX_KEPT_SECONDS * 16_000` 時回傳 `TooLong`（不送出）→ `ogg_opus`（錯誤轉為 `Encoding`）→ `body` → `send_with_retry(&client::Http, &format!("https://{host}{PATH}"), &key, body, ogg.len(), deadline, &answer)`。

請求：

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
    "vocabulary": {"qa-詞一": 5, "Dropline": 5}
  }
}
```

- `sample_rate` 為字串（比照 iOS，已做 live 測試）。沒有字典詞時不附帶 `vocabulary`，也不附帶 `language_hints`、`vocabulary_id` 與 `disfluency_removal_enabled`。

回應（`answer`）：

| 情況 | 結果 |
|---|---|
| 200，`output.text` 為字串 | `Ok(traditional(text.trim()))`；空字串為 `Ok("")`（沒有說話） |
| 200，非 JSON 或缺少 `output.text` | `InvalidResponse` |
| 400，頂層 `code` 為 `AUDIO_DURATION_TOO_LONG` 或 `InvalidFile.AudioLengthError`，或 `message` 轉小寫後包含 `too long` | `TooLong` |
| 其他 400 | `Http(400)` |
| 401、403 | `KeyRefused(status)` |
| 429 | `RateLimited` |
| 其他 | `Http(status)` |

### 5.6 `src/fork/qwen3/stream.rs`（串流的格式，純函式）

```rust
pub(super) const CHUNK_SAMPLES: usize = 1_600;   // 100 ms
pub(super) const RESEND_BYTES: usize = 3_200;
pub(super) fn run_task(task_id: &str, format: &str, hotwords: Option<&Map<String, Value>>) -> String;
pub(super) fn finish_task(task_id: &str) -> String;
pub(super) enum Event { Started, Sentence { id: u64, text: String, end: bool, heartbeat: bool }, Finished, Failed(String), Other }
pub(super) fn event(frame: &str) -> Event;
#[derive(Default)] pub(super) struct Sentences { ended: BTreeMap<u64, String>, current: Option<(u64, String)> }
impl Sentences {
    pub(super) fn apply(&mut self, id: u64, text: &str, end: bool, heartbeat: bool) -> bool;
    pub(super) fn settled(&self) -> String;
    pub(super) fn tentative(&self) -> String;
}
pub(super) fn join(parts: &[&str]) -> String;
pub(super) fn pcm16(samples: &[f32]) -> Vec<u8>;   // clamp 到 [-1, 1]，乘 32767 四捨五入，little-endian i16
```

run-task：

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
      "vocabulary": {"qa-詞一": 5, "Dropline": 5}
    },
    "input": {}
  }
}
```

- `format` 為 `pcm`（錄音中）或 `opus`（整段重送）。`vocabulary` 為空時不附帶。task id 使用 `crate::fork::dropline::new_session()`（已是小寫 UUID v4）。
- finish-task：`{"header": {"action": "finish-task", "task_id": "<同一個>", "streaming": "duplex"}, "payload": {"input": {}}}`。
- `event`：`header.event` 為 `task-started` → `Started`；`task-finished` → `Finished`；`task-failed` → `Failed(header.error_code，沒有時 "unknown")`；`result-generated` 且 `payload.output.sentence` 含有數字型別的 `sentence_id` 與字串型別的 `text` → `Sentence`（`sentence_end`、`heartbeat` 缺少時皆為 false）；其餘一律為 `Other`。不讀取 `header.error_message`。
- `Sentences::apply`：遇到 heartbeat 時回傳 false，不更動任何內容；`end` 為 true 時存入 `ended[id]`（若 `current` 為同一個 id 則清除）；否則設為 `current = (id, text)`。非 heartbeat 時皆回傳 true。
- `settled` 為 `join(ended 依 id 排序的值)`；`tentative` 為 `current` 的文字，沒有時為空字串。
- `join`：略過空字串；若前一段的最後一個字元為 ASCII 字母、數字或標點，且下一段的第一個字元為 ASCII 字母或數字，兩段之間補上一個空格。

### 5.7 `src/fork/qwen3/run.rs`（一個 run-task）

```rust
pub(super) trait Socket: Send + Sync {
    fn send_text(&self, text: &str) -> Result<(), Failure>;
    fn send_binary(&self, bytes: &[u8]) -> Result<(), Failure>;
    /// `Ok(None)` when nothing arrived within `timeout`.
    fn receive(&self, timeout: Duration) -> Result<Option<String>, Failure>;
}

/// Opens the socket and makes the run-task frame; runs on the run's own thread.
pub(super) type Open = Box<dyn FnOnce(&str) -> Result<(Arc<dyn Socket>, String), Failure> + Send>;

pub(super) struct Run { /* Arc<Shared>, mpsc::Sender<Command> */ }

impl Run {
    pub(super) const START_TIMEOUT: Duration = Duration::from_secs(10);
    pub(super) const IDLE: Duration = Duration::from_secs(15);
    pub(super) fn start(open: Open) -> Run;
    pub(super) fn send(&self, bytes: Vec<u8>);        // 不阻塞
    pub(super) fn finish(&self);                       // 不阻塞
    pub(super) fn partial(&self) -> Option<Partial>;   // 上次讀取後有變才回傳
    pub(super) fn result(&self, deadline: Instant) -> Result<String, Failure>;
    pub(super) fn failed(&self) -> bool;
    pub(super) fn cancel(&self);
}
impl Drop for Run { fn drop(&mut self) { self.cancel() } }
```

- `start` 立即回傳，並開啟一條名為 `hex-qwen-stream` 的執行緒：產生 task id、呼叫 `open(&task_id)`（取得金鑰、建立連線、組裝 run-task 皆不在錄音執行緒上執行）、送出 run-task，再開 `hex-qwen-stream-read` 執行緒負責接收。
- 送出執行緒：從 channel 讀取指令（`Audio(Vec<u8>)`、`Finish`、`Cancel`）。收到 `task-started` 前先排隊暫存，收到後依序呼叫 `send_binary` 或送出 finish-task。若 `recv_timeout(IDLE)` 逾時（表示錄音已取消且無新指令送入），則以 `Timeout` 結束。
- 接收執行緒：以 `receive(1 秒)` 迴圈持續接收，直到產生結果。收到 `Started` 時設定旗標並喚醒送出執行緒；收到 `Sentence` 時套用至 `Sentences`，有變動時更新 `Partial { stable: traditional(settled), tentative: traditional(tentative) }` 並標記為已更新；`Finished` 的結果為 `Ok(traditional(settled))`；`Failed(code)` 的結果為 `Err(TaskFailed(code))`。
- `start` 後在 `START_TIMEOUT` 內未收到 `task-started`，結果為 `Err(Timeout)`。任何 `Socket` 錯誤也直接作為結果。
- 結果只設定一次（以 `Mutex<Option<Result<String, Failure>>>` 搭配 `Condvar`）；設定後兩條執行緒結束，socket 隨 `Arc` 釋放而關閉。`cancel` 會將結果設為 `Err(Timeout)`（無人讀取）並通知送出執行緒。
- `result(deadline)`：等待結果產生或到達 `deadline`；逾時則回傳 `Err(Timeout)`（不取消 run，由呼叫端 drop）。
- `traditional` 轉換在接收執行緒上執行，不在錄音執行緒上執行。

### 5.8 `src/fork/qwen3/live.rs`（錄音中的 session 與交接）

```rust
const HEAD_SAMPLES: usize = 16_000;
const OVERFEED: usize = 8_000;               // 0.5 s
const HANDOFF_AGE: Duration = Duration::from_secs(5);
const HANDOFF_WAIT: Duration = Duration::from_secs(10);
const RESEND_KEPT_SECONDS: usize = 178;
const PARKED: usize = 4;

struct Session { id: u64, run: Run, fed: usize, head: Vec<f32>, shows: bool, last_fed: Instant }
static LIVE: Mutex<Option<Session>> = Mutex::new(None);
static PARKED_RUNS: Mutex<VecDeque<(Instant, Run)>> = Mutex::new(VecDeque::new());

/// One capture chunk: `recorded` is the recording's 16 kHz audio so far, in final-clip
/// coordinates. Returns the newest text when it changed and `shows` held when the session opened.
pub(crate) fn feed(id: u64, recorded: &[f32], shows: bool) -> Option<Partial>;
/// The capture ended with `clip`: the session that heard it finishes and waits for `submitted`.
pub(crate) fn finish(clip: &[f32], submitted: Instant);
/// Drops any session and parked run (another service or model took the dictation).
pub(crate) fn clear();
pub(super) fn final_text(samples: &[f32], vocabulary: &[String], submitted: Instant, deadline: Instant)
    -> Result<String, Failure>;
```

`feed`（每段錄音皆會呼叫，不可阻塞）：

1. 鎖定 `LIVE`。若尚無 session，或 `id` 不同（代表上一段錄音已取消），則丟棄舊 session（drop 會觸發 cancel）並建立新 session：呼叫 `Run::start(open("pcm"))`，記下傳入的 `shows` 值，並設 `fed = 0`。`open(format)` 的 closure 在 run 的執行緒上執行：`credentials()`、`socket::connect(&host, &key)`、`stream::run_task(task_id, format, request::hotwords(&crate::dictation::vocabulary::terms()).as_ref())`。
2. run 已失敗（`failed()`）時不再送出，直接回傳 `None`。
3. 當 `recorded.len() - fed >= CHUNK_SAMPLES` 時，將 `recorded[fed..]` 轉為 `pcm16` 後呼叫 `run.send`，更新 `fed = recorded.len()` 與 `last_fed = now`，並將 `head` 補齊至最多 `HEAD_SAMPLES` 個樣本。
4. `shows` 為 true 時回傳 `run.partial()`，否則回傳 `None`。

`finish`（由 `fork::dropline::job` 在 submit 的執行緒上呼叫）：

1. 取出 `LIVE` 中的 session；若不存在則直接結束。
2. 符合以下所有條件才交接，否則 drop（cancel）：
   - `session.head.len() <= clip.len()` 且 `session.head == clip[..session.head.len()]`（同一行程的同一段錄音，樣本完全相同）；
   - `session.fed <= clip.len() + OVERFEED`；
   - `session.last_fed.elapsed() < HANDOFF_AGE`（只適用於尚未失敗的 run；已失敗的 run 不再收到聲音）；
   - run 尚未失敗，或失敗屬於 `resend_cannot_help()`：這類失敗的 run 不再送出聲音，直接暫存，`final_text` 取出後回傳該失敗，不重送；其他失敗則丟棄 session，放開後整段重送。
3. 若 `clip.len() > fed`，將 `clip[fed..]` 以每 `CHUNK_SAMPLES` 為一段轉成 `pcm16` 送出（放開後的尾段），隨後呼叫 `run.finish()`。
4. 放進 `PARKED_RUNS` 最前端，key 為 `submitted`；超過 `PARKED` 個時移除最舊的一筆。

`final_text`（在推論 worker 上由 `qwen3::transcribe` 呼叫）：

1. 從 `PARKED_RUNS` 取出 key 等於 `submitted` 的 run。
2. 若存在：呼叫 `run.result(min(now + HANDOFF_WAIT, deadline))`。成功即回傳（記錄 `tracing::info!(model = "dashscope-stream", path = "handoff")`）；若失敗且 `resend_cannot_help()` 為 true，直接回傳該失敗；其餘失敗則記錄一行 `tracing::info!(reason = %failure, "Qwen handoff failed; resending the recording")`，drop 該 run，改走第 3 步。
3. 整段重送：依序執行 `credentials()` → `shorten_pauses(samples)` → 超過 `RESEND_KEPT_SECONDS * 16_000` 回傳 `TooLong` → `ogg_opus`（錯誤轉 `Encoding`）→ `Run::start(open("opus"))`（字典使用傳入的 `vocabulary`）→ 將 Ogg 以每 `RESEND_BYTES` 為一段 `send` → `finish()` → `result(deadline)`，並記錄 `path = "resend"`。
4. `deadline` 已過時直接回傳 `Timeout`。

測試用：新增 `#[cfg(test)]` 的 thread-local `OPEN_FOR_TEST: Option<fn(&str) -> Open>`；設定後，`feed` 與重送皆改用它建立 run（搭配假 socket）。

### 5.9 `src/fork/dropline.rs`

1. 將 `Cloud::Qwen3` 改為 `Cloud::Qwen(crate::fork::qwen3::Model)`。`name` 與 `short` 回傳 `model.title()`，`log_name` 回傳 `model.log_name()`。
2. `cloud()`：`else if crate::fork::qwen3::selected() { Some(Cloud::Qwen(crate::fork::qwen3::model())) }`。
3. `job()`：在 `let cloud = cloud()?;` 之後加入：

   ```rust
   match cloud {
       Cloud::Qwen(crate::fork::qwen3::Model::Stream) => crate::fork::qwen3::live::finish(samples, submitted),
       _ => crate::fork::qwen3::live::clear(),
   }
   ```

   `prepared` 的 match 分支改為 `Cloud::Qwen(_) => None`。未選用雲端時，`job` 在 `?` 即回傳，殘留的 session 由 15 秒 idle 逾時或下一段錄音清除。
4. `transcribe(job)`：`if let Cloud::Qwen(model) = job.cloud { return crate::fork::qwen3::transcribe(model, &job.samples, &job.vocabulary, job.submitted).map_err(|f| client::Failure::Qwen3(f.to_string())); }`。`client::Failure::Qwen3` 的名稱維持不變。
5. `wait()`：`Some(Cloud::Qwen(_)) => crate::fork::qwen3::set_fallback(fallback)`。
6. 將 `new_session` 改為 `pub(crate)`。
7. 模組文件第一段的「with Qwen3-ASR-Flash selected instead」改為「with a Qwen model selected instead」。
8. 既有測試中的 `Cloud::Qwen3` 改為 `Cloud::Qwen(Model::Qwen3)`，斷言不變（History 名稱仍為「Qwen3-ASR-Flash」）。

### 5.10 `src/fork/dropline/live.rs`（錄音中的掛勾）

這個檔案是 `dictation` 模組的子模組（以 `#[path]` 引入），可直接讀取 `DictationCapture` 與 `Recording` 的私有欄位，因此不需要新增 upstream 掛勾。

```rust
use rubato::Fft;
use super::{DictationCapture, Recording};
use crate::fork::dropline::Cloud;
use crate::fork::qwen3::Model;

impl DictationCapture {
    pub(super) fn fork_dropline_live(&mut self) -> bool {
        let Some(cloud) = crate::fork::dropline::cloud() else { return false };
        if cloud == Cloud::Qwen(Model::Stream)
            && let Some(recording) = &mut self.recording
        {
            stream(recording);
        }
        true
    }
}

/// Hands the streaming model the recording's audio it has not heard, the way
/// `Recording::feed_stream` hands a local stream its audio, and shows its words.
fn stream(recording: &mut Recording) {
    let delay = recording.resampler.as_ref().map_or(0, Fft::output_delay);
    let recorded = &recording.samples[delay.min(recording.samples.len())..];
    let available = recording.feed_limit.map_or(recorded.len(), |limit| limit.min(recorded.len()));
    let shows = crate::labs::live_text() || crate::dictation::live_text::board_demanded();
    if let Some(partial) = crate::fork::qwen3::live::feed(recording.started_at.as_nanos(), &recorded[..available], shows) {
        recording.live_text.get_or_insert_with(crate::dictation::live_text::Publisher::new).show(&partial);
    }
}
```

- 文字寫入 `recording.live_text`，因此錄音結束（放開、取消或短按）時，upstream 的 `Publisher` 在 drop 時會清除畫面，行為與本機串流相同。
- 模組文件改為：選用雲端服務時不開啟本機串流；選用 Qwen-Audio 3.1 串流時，將錄音中的聲音交給 `qwen3::live`，並在 Labs › Live text 開啟時顯示其文字。
- 若變數名稱與 upstream 不同（例如 `started_at`、`feed_limit`、`live_text` 已更名），停下並交回。

### 5.11 視窗

`src/rune_ui/fork_dropline.rs`：

- `model_name`：`Some(dropline::Cloud::Qwen(model)) => model.title()`。
- `status`：`dropline::Cloud::Qwen(_) => service::last_fallback()`。
- `general_rows`：Qwen 開關的標題改為「使用 Qwen 辨識」，key 維持 `fork-qwen3-switch`，仍呼叫 `service::select`（開啟時沿用 provider 的 `model`）。`QWEN3_SWITCH_ERROR` 的文字改為「無法切換 Qwen：」。

`src/rune_ui/fork_dropline/qwen3.rs`：

- 模組文件改為「Qwen（阿里雲百煉）在選擇器自訂服務區段的部分：服務列、新增表單、三個模型列」。
- `add_row` 與 `form_view` 的名稱改用 `PROVIDER_NAME`，其餘不變。
- `provider_row` 改為回傳 `col().key("fork-qwen3-provider")`，包含：
  1. 服務列：`row().key("fork-qwen3-provider-row").py(12.0).gap(16.0).center_y()`；左側為 `name(p, PROVIDER_NAME)` 與灰字 `line(p, "facts", provider.host.clone(), p.faint())`；右側僅保留刪除按鈕（既有的 `fork-qwen3-delete` 與「確定刪除？」）。
  2. 依 `Model::ALL` 順序，每個模型各一列 `model_row(ui, p, provider, model)`。
- `model_row`：`row().key(format!("fork-qwen-model-{}", key))`（key 依序為 `stream`、`batch`、`qwen3`）、`.role("listitem")`、`.label(model.title())`、`.pl(16.0).py(8.0).gap(16.0).center_y()`。左側為 `col().grow(1.0).shrink().gap(2.0)`：包含 `name(p, model.title())`，且當 `provider.selected && provider.model == model` 並存在 `service::last_fallback()` 時，加上黃字 `fallback_line`（key 為 `fallback`）。右側於使用中時顯示既有的藍點加「使用中」（key 為 `in-use`）；否則顯示 `Button::new("使用").variant(ButtonVariant::Neutral).build_small_push(p.k).key(format!("fork-qwen-use-{key}"))`，按下時呼叫 `use_model(ui, model)`。
- `use_model(ui, model)`：呼叫 `service::select_model(model)`，成功時重設 `ui.fork_dropline.qwen3 = Form::default()` 並呼叫 `picker::close(ui)`；失敗時寫入 `form.error`。以此取代原本的 `use_service`。
- 灰字不再顯示「· 失敗時改用 <本機模型>」，因為本機模型列與 General 已有顯示。若 `local_name` 因此不再於此檔案使用，從 `use` 中移除。
- 數值 12、16、8 與既有的 Dropline／Qwen3 列一致，不額外增加 spacing。

## 6. 介面文字

| 位置 | 文字 |
|---|---|
| 服務名稱（服務列、表單） | `Qwen（阿里雲百煉）` |
| 模型名稱（模型列、General 的值、History） | `Qwen-Audio 3.1 串流`、`Qwen-Audio 3.1 非即時`、`Qwen3-ASR-Flash` |
| 服務列灰字 | `<host>` |
| 按鈕 | `新增…`、`取消`、`儲存`、`驗證中…`、`刪除`、`確定刪除？`、`使用`（既有） |
| 狀態 | `使用中`（既有） |
| 黃字 | `<剛才｜N 分鐘前｜N 小時前>改用 <本機模型>：<原因>`（既有的 `fallback_line`） |
| General 開關 | `使用 Qwen 辨識` |
| History 退回 | `<本機模型>（<模型名稱> 失敗後改用）` |
| 選用失敗 | `沒有設定 Qwen`、`無法儲存設定：{error}` |
| General 開關失敗 | `無法切換 Qwen：{error}` |

聽寫失敗原因沿用 #60 計畫第 6.1 節，另新增：

| Failure | 文字 | 何時 |
|---|---|---|
| `TaskFailed(code)` | DashScope 錯誤（{code}） | 串流的 task-failed |
| `Network("握手失敗（HTTP n）")` | 網路錯誤：握手失敗（HTTP n） | WebSocket 握手回應 401、403、429 以外的狀態碼 |
| `Network("連線中斷")` | 網路錯誤：連線中斷 | WebSocket 斷線或無法連線 |

## 7. 時間限制、失敗與退回

| 項目 | 時間 |
|---|---|
| 儲存金鑰的檢查請求 | 10 秒（不變） |
| 串流：開始至 task-started | 10 秒 |
| 串流：已取消錄音的 session 無新指令 | 15 秒後結束 |
| 串流：放開後等待交接的 task-finished | 10 秒，同時受 25 秒 budget 限制 |
| 串流：交接要求最後一次送出聲音距今上限 | 5 秒 |
| 每次聽寫的雲端總時間 | 25 秒（交接、重送、重試皆計入） |
| 非即時：每次請求 | `10 秒 + Ogg bytes / 30 毫秒`，不超過剩餘時間；遇到 502–504 或網路錯誤且剩餘 5 秒以上時重試一次 |
| 錄音上限 | 非即時與 Qwen3：縮短長停頓後 298 秒；串流重送：178 秒；串流錄音中不設上限（DashScope 自身的限制會以 task-failed 回傳） |

失敗處理：

| 失敗 | 錄音中 | 放開後 |
|---|---|---|
| `NotConfigured`、`Keychain` | 不送出，畫面沒有文字 | 退回本機 |
| `KeyRefused`、`RateLimited`、`TaskFailed` | 停止送出，已顯示的文字保留至錄音結束 | 不重送，退回本機 |
| `Timeout`、`Network`、`Http`、`InvalidResponse` | 同上 | 串流：整段重送一次，再失敗則退回；非即時：依 `send_with_retry` 處理 |
| `TooLong`、`Encoding` | — | 退回本機 |

- 空字串（DashScope 未聽到說話）不插入文字，也不退回本機（與 #60 相同，`answer` 回傳 `Ok("")`）。
- 退回時由 `qwen3::set_fallback` 記錄原因與時間，選擇器與 General 顯示黃字。
- 取消聽寫（沒有 `job`）：session 不再收到聲音，15 秒後結束；下一段錄音開始時也會丟棄該 session。已取消錄音中已送出的聲音不會被轉寫。

## 8. Log 與隱私

- 成功與失敗的 log 沿用 `fork::dropline::answer` 的兩行格式，`provider` 為 `model.log_name()`。串流另外記錄 `path`（`handoff` 或 `resend`）與送出的秒數。
- 不記錄：聽寫文字、即時文字、金鑰、主機、完整 URL、字典內容，以及 DashScope 的錯誤訊息（只記錄 `error_code`）。
- 金鑰只存在於鑰匙圈、`qwen3` 的記憶體狀態、HTTPS 的 `Authorization` header 與 Swift 端的 `URLRequest`。
- 錄音中的聲音只會送往使用者儲存的 DashScope 主機。選用串流模型時，即使後續取消，錄音期間的聲音也已送出（D1）。
- 測試資料加上 `qa-` 前綴；測試主機使用 `ws-qa1.cn-beijing.maas.aliyuncs.com`，不寫入真實的業務空間主機。

## 9. 設計稿

- 原檔：`docs/design/mac-qwen-audio-3-1.pen`（Page 1）。左欄淺色、右欄深色，共 12 個 frame：`Picker · Qwen 未新增`、`Picker · Qwen 表單`、`Picker · Qwen 串流使用中`、`Picker · Qwen 上次失敗`、`General · Qwen 串流使用中`、`General · Qwen 上次失敗`，各自包含 `· light` 與 `· dark`。
- 匯出圖檔：`docs/design/mac-qwen-audio-3-1/`（2 倍），檔名如 `picker-qwen-stream-in-use-dark.png`。
- 顏色變數沿用 #60 的設計稿（取自 `rune-theme-opencode`）；字型以 Inter 與 Noto Sans TC 替代（App 實際使用 Inter 與 PingFang TC）。實作一律使用既有元件與 `p.*` 顏色，不照抄設計稿數值。
- 金鑰無效的表單未另行繪製，與 #60 的 `Picker · Qwen3 金鑰無效` 相同，僅將名稱換成「Qwen（阿里雲百煉）」。
- HUD 的即時文字區未繪製：該區域為 upstream 既有畫面，本次僅更換文字來源。
- better-interface 檢查：淺色模式下的 `faint`（#808080）對白底約 3.9:1，低於小字的 4.5:1；這是 App 既有的 `p.faint()` token，#60 的主機灰字也使用它，本次不修改。

## 10. 單元測試

指令見第 12 節。測試資料加上 `qa-` 前綴，不連網。

`src/fork/qwen3/request.rs`（新增）：

1. `hotwords_weigh_every_word_five_without_duplicates`：`[" qa-甲 ", "QA-甲", "", "Dropline"]` → `{"qa-甲": 5, "Dropline": 5}`；空清單 → `None`；2,005 個不同的詞只保留前 2,000 個；65 個字元的詞略過。
2. `failures_that_a_resend_cannot_fix`：`resend_cannot_help` 對 `KeyRefused`、`RateLimited`、`TaskFailed`、`TooLong`、`Encoding`、`NotConfigured`、`Keychain` 為 true，對 `Timeout`、`Network`、`Http(500)`、`InvalidResponse` 為 false。
3. `a_task_failure_reads_with_its_code`：`TaskFailed("qa-code")` 的文字為「DashScope 錯誤（qa-code）」。

`src/fork/qwen3/batch.rs`：

4. `the_body_carries_the_audio_and_the_words`：解析 JSON：`model == "qwen-audio-3.1-asr-flash"`、`input.messages[0].role == "user"`、`content[0].input_audio.data` 以 `data:audio/ogg;base64,` 開頭且解碼後等於原 bytes、`parameters == {"format":"opus","sample_rate":"16000","keep_dialect":true,"vocabulary":{...}}`；沒有字典時不含 `vocabulary`；不含 `language_hints`、`vocabulary_id`、`disfluency_removal_enabled`。
5. `answers_are_trimmed_and_traditional`：`{"output":{"text":" 软件 Dropline \n"}}` → `軟件 Dropline`；`{"output":{"text":""}}` → `Ok("")`。
6. `statuses_map_to_failures`：涵蓋第 5.5 節表格每一列，包括 `{"code":"AUDIO_DURATION_TOO_LONG"}`、`{"code":"InvalidFile.AudioLengthError"}`、`{"message":"The audio is too long"}`、其他 400、401、403、429、500、非 JSON 的 200、缺 `output.text` 的 200。
7. 假 `Transport`（比照 `request.rs` 測試的寫法）：`a_batch_dictation_posts_once_to_the_saved_host`（URL 為 `https://ws-qa1.cn-beijing.maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation`、POST、bearer、`application/json`、timeout 等於 `timeout(ogg_bytes)`，且只送一次）；`a_gateway_error_is_sent_once_more`（502 再 200 → 回傳文字，送兩次）；`a_rate_limit_is_not_resent`（429 → `RateLimited`，只送一次）。

`src/fork/qwen3/stream.rs`：

8. `the_run_task_carries_every_parameter`：`format` 為 pcm 與 opus 各測一次；`sample_rate` 為數字 16000；`intermediate_result_enabled`、`heartbeat`、`keep_dialect` 為 true；`disfluency_removal_enabled` 為 false；`input` 為空物件；驗證 header 的 `action`、`task_id`、`streaming`；沒有字典時不含 `vocabulary`；不含 `language_hints`、`vocabulary_id`。
9. `the_finish_task_names_the_same_task`。
10. `frames_read_as_events`：`task-started`、`task-finished`、`task-failed`（含與不含 `error_code`）、`result-generated`（含 `sentence_end`、`heartbeat`、缺欄位）、非 JSON、未知事件。
11. `sentences_settle_in_order_and_skip_heartbeats`：id 1 中間句 → tentative；id 1 結束 → settled、tentative 清空；id 0 晚到時仍排在前面；heartbeat 回傳 false 且不改變內容。
12. `join_spaces_latin_words_only`：`["Hello", "world"]` → `Hello world`；`["你好", "world"]` → `你好world`；`["v3.6", "1"]` → `v3.6 1`；略過空字串。
13. `pcm16_clamps_and_rounds`：`[0.0, 1.0, -1.0, 2.0, 0.5]` → `0, 32767, -32767, 32767, 16384` 的 little-endian bytes。

`src/fork/qwen3/run.rs`（假 `Socket`：預先排好要回傳的 frame 或錯誤，並記錄送出的 text 與 binary）：

14. `audio_before_the_task_starts_waits_in_order`：先 `send` 兩段、再回傳 `task-started` → socket 依序收到 run-task 與兩段 binary。
15. `partials_come_out_traditional_once_per_change`：回傳 `result-generated`（「软件」中間句）→ `partial()` 為 `Partial { stable: "", tentative: "軟件" }`；再讀取一次為 `None`。
16. `finish_answers_with_the_settled_text`：兩句結束後呼叫 `finish()`、回傳 `task-finished` → `result` 為兩句 `join` 後的正體文字；最後送出的 text 為 finish-task。
17. `a_task_failure_is_the_result`：`task-failed`（`error_code: "qa-code"`）→ `Err(TaskFailed("qa-code"))`，且 `failed()` 為 true。
18. `no_start_within_ten_seconds_times_out`：使用可注入的時間，或將 `START_TIMEOUT` 改為可在測試中縮短的參數（`Run::start_with(open, start_timeout, idle)`，由 `start` 呼叫），50 毫秒內未收到 `task-started` → `Err(Timeout)`。
19. `an_idle_run_ends`：同上縮短 `idle`，沒有新指令 → 結果為 `Err(Timeout)`，執行緒結束。
20. `a_socket_failure_is_the_result`：`receive` 回傳 `Err(KeyRefused(401))` → `Err(KeyRefused(401))`。

`src/fork/qwen3/live.rs`（以 `OPEN_FOR_TEST` 換成假 socket）：

21. `feeding_sends_whole_chunks_of_new_audio`：`recorded` 依序為 1,000、2,000、4,000 個樣本 → 第一次不送出，第二次送出 2,000 個（4,000 bytes），第三次送出 2,000 個。
22. `a_new_recording_drops_the_old_session`：`id` 改變 → 舊的 run 被 cancel，新的 run 從第 0 個樣本開始送出。
23. `text_shows_only_when_asked_at_open`：`shows` 第一次為 false、之後為 true → 一律回傳 `None`。
24. `the_matching_clip_is_handed_off_with_its_tail`：feed 3,200 個樣本後，以 4,000 個樣本的 clip（前 3,200 個相同）呼叫 `finish` → socket 收到尾段 800 個樣本與 finish-task；`final_text` 採用 park 的結果，不開新 run。
25. `another_clip_is_resent`：clip 開頭不同 → 丟棄 session，`final_text` 開啟新的 run，其 run-task 的 `format` 為 `opus`。
26. `a_handoff_that_fails_retryably_is_resent_and_a_refusal_is_not`：park 的 run 回傳 `Network` → 重送；回傳 `KeyRefused(401)` → 直接回傳 `Err(KeyRefused(401))`，不開新 run。
27. `a_clip_past_the_resend_limit_is_too_long`：沒有 park、179 秒沒有停頓的 clip → 回傳 `Err(TooLong)`，不開 run。

`src/fork/qwen3.rs` 與 `store.rs`：

28. `models_round_trip_through_their_ids`：驗證 `Model::ALL` 的 `from_id(id())` 等於自身、`ALL` 的順序，以及三個 `title`。
29. `a_saved_file_without_a_model_reads_as_qwen3`：將 store 的解析抽成 `fn parse(bytes) -> Option<Provider>`；`{"host":"dashscope.aliyuncs.com","selected":true}` → `Model::Qwen3`；`"model":"qa-unknown"` → `Model::Qwen3`；`"model":"qwen-audio-3.1-asr-flash-message"` → `Model::Stream`。

`src/fork/dropline.rs`（新增，既有測試只改寫 `Cloud`）：

30. `the_selected_qwen_model_takes_the_clip`：`qwen3::select_for_test(true)` 搭配 `use_model_for_test(Model::Batch)` → `job().cloud == Cloud::Qwen(Model::Batch)`；改為 `Model::Stream` → `Cloud::Qwen(Model::Stream)`。測試結束前重設。
31. `a_stream_failure_names_the_model_in_history`：比照 `a_qwen3_failure_runs_the_local_model_once`，`Cloud::Qwen(Model::Stream)` → History 為「<本機模型>（Qwen-Audio 3.1 串流 失敗後改用）」。

`src/fork/dropline/live.rs`（新增）：

32. `while_the_stream_model_is_selected_the_capture_feeds_it_and_shows_its_words`：設定 `qwen3::select_for_test(true)`、`use_model_for_test(Model::Stream)`，並以 `OPEN_FOR_TEST` 注入會回傳一句 `result-generated` 的假 socket；比照既有測試餵入 1 秒聲音並呼叫 `begin_stream`；確認本機引擎未收到任何指令、假 socket 收到 binary，且在 Labs › Live text 的需求（以 `crate::dictation::live_text::demand()` 取得）存在時，`crate::dictation::live_text::current()` 為該句正體文字；capture 結束（`finish`）後 `current()` 為 `None`。
33. 既有的 `while_qwen3_is_selected_the_capture_opens_no_local_stream` 不修改，仍須通過。

互斥與存檔（`select_model`）會寫入資料夾，不撰寫單元測試，改由 QA 驗證。

## 11. Live 測試

### 11.1 寫法

標註 `#[test] #[ignore]`，名稱以 `live_qwen_audio_` 開頭，置於 `batch.rs` 與 `live.rs` 的測試模組中。缺少 `DASHSCOPE_API_KEY` 時印出一行 skip 後 return。讀取 `DASHSCOPE_API_KEY`、`DASHSCOPE_HOST`（預設 `dashscope.aliyuncs.com`）、`QWEN_LIVE_WAV`（16 kHz 單聲道 16-bit，以 `hound` 讀取）、`QWEN_LIVE_EXPECT`（預設「測試」）。只印出字數、耗時、路徑（handoff／resend）與狀態，不印出金鑰、文字內容以外的 DashScope 訊息。

1. `live_qwen_audio_batch_transcribes_a_recording`：`batch::transcribe` 使用真實的 `client::Http`，確認結果非空且包含 `QWEN_LIVE_EXPECT`。同時確認不傳送 `X-DashScope-SSE` 也會回傳 `output.text`。
2. `live_qwen_audio_stream_hands_off_while_recording`：使用真實的 bridge，`feed` 以即時速度送出 WAV（每 100 毫秒 1,600 個樣本，`shows: true`），至少收到一次 `Partial`；呼叫 `finish(clip, submitted)` 後 `final_text` 走 handoff，結果非空且包含預期文字。
3. `live_qwen_audio_stream_resends_a_whole_recording`：沒有 park，直接呼叫 `final_text`，走 resend，確認結果非空。
4. `live_qwen_audio_refuses_a_fake_key`：使用金鑰 `sk-qa-invalid`，串流回傳 `KeyRefused` 或 `TaskFailed`，非即時回傳 `KeyRefused`。

公用主機與北京業務空間主機各執行一次；PR 中只寫「公用主機」「業務空間主機」與結果，不寫主機名稱。

### 11.2 測試音檔

```sh
mkdir -p <scratch>
say -v Meijia "這是 Qwen 的測試錄音，我們今天用 Vercel 部署這個 branch。" -o <scratch>/qa-qwen.aiff
afconvert -f WAVE -d LEI16@16000 -c 1 <scratch>/qa-qwen.aiff <scratch>/qa-qwen-zh.wav
```

`say -o` 只寫入檔案，不播放聲音。

## 12. 驗證

### 12.1 環境

- 建置與 GUI 在 macOS 開發機上執行，每個 worktree 使用各自的 `CARGO_TARGET_DIR`；`RUSTUP_TOOLCHAIN=1.99.0`，`PATH` 須包含 `/opt/homebrew/bin`。
- 不動已安裝的 App、執行中的 Hex、`~/.hex-fork/` 與任何實機。

### 12.2 指令

```sh
export RUSTUP_TOOLCHAIN=1.99.0
scripts/check fork::qwen3
scripts/check fork::dropline
scripts/check dictation
scripts/check rune_ui
scripts/check                      # fmt、clippy、code-shape、全部 nextest；讀完整輸出
python3 scripts/code-shape.py --check
git diff origin/stable --stat
git diff origin/stable --stat -- ':!src/fork' ':!src/rune_ui/fork_dropline*' ':!FORK.md' ':!docs'
```

最後一行指令只能列出 `build.rs`（1 行）與 `src/dictation.rs`（6 行，§18 第 1 項）。

Live 測試（金鑰只放在環境變數中，不寫入檔案、指令紀錄或回報）：

```sh
QWEN_LIVE_WAV=<scratch>/qa-qwen-zh.wav scripts/check --run-ignored only live_qwen_audio
# 沒有 cargo-nextest 時：
QWEN_LIVE_WAV=<scratch>/qa-qwen-zh.wav cargo test --locked --bin hex live_qwen_audio -- --ignored --nocapture
```

### 12.3 GUI QA（Hex Test，獨立 QA subagent）

以 `HEX_TEST_BUILD=1` 建置 Hex Test，直接執行 `Hex Test.app/Contents/MacOS/hex`，設定 `HEX_APPLICATION_SUPPORT_DIR=<scratch>/qa-data`（CLI 亦帶入同一變數）。先選用並下載一個本機模型。截圖與 `docs/design/mac-qwen-audio-3-1/` 對照，淺色與深色皆須截圖。

1. 未新增：選擇器底部顯示「Qwen（阿里雲百煉）」與「新增…」。
2. 表單與金鑰無效：主機預填、金鑰遮蔽；輸入 `sk-qa-invalid` → 顯示「金鑰無效」，且 `<qa-data>/fork/dashscope-qwen3.json` 不存在。
3. 已儲存：真實金鑰透過剪貼簿貼上（`printf %s "$DASHSCOPE_API_KEY" | pbcopy`，⌘V，儲存後執行 `pbcopy < /dev/null`）。畫面出現服務列與三個模型列，皆顯示「使用」；JSON 為 `{"host":"dashscope.aliyuncs.com","selected":false,"model":"qwen3-asr-flash"}`。
4. 使用串流：點擊「Qwen-Audio 3.1 串流」的「使用」→ 選擇器關閉；General 顯示「Qwen-Audio 3.1 串流」，且「使用 Qwen 辨識」為開啟狀態；JSON 的 `model` 為串流的 id、`selected` 為 true。
5. 切換：關閉「使用 Qwen 辨識」→ 切回本機模型；再開啟 → 仍為串流；在選擇器改選非即時 → General 顯示「Qwen-Audio 3.1 非即時」；在選擇器改選本機模型 → Qwen 取消選用。
6. 非即時聽寫：以 `HEX_AUDIO_FIXTURE=<qa-qwen-zh.wav>` 啟動，執行 `hex dictation start --print`，播完後執行 `hex dictation stop --print` → 印出文字；History 的 Speech model 為「Qwen-Audio 3.1 非即時」。
7. 串流聽寫（`hex dictation start`，與快速鍵同一路徑，走交接）：同第 6 項但改選串流 → 印出文字；log 包含 `path=handoff`。local API `POST /dictations` 的 programmatic 錄音則走整段重送（`path=resend`）。
8. 串流聽寫（快速鍵，走交接）：開啟 Labs › Live text，以 fixture 啟動，用 `cua-driver` 按住 Hex Test 的聽寫快速鍵直到 fixture 播完再放開 → HUD 錄音中顯示正體文字（截圖）、插入文字，log 包含 `path=handoff`。此項無法執行時，報告須註明「未驗證」，交由擁有者在正式版確認。
9. 上次失敗：選用非即時，以 `say` 產生 300 秒以上、無停頓的國語 WAV 作為 fixture 聽寫一次 → 不送出請求、退回本機；使用中的模型列與 General 顯示黃字「剛才改用 <本機模型>：錄音超過上限」；History 為「<本機模型>（Qwen-Audio 3.1 非即時 失敗後改用）」。
10. 刪除：點擊服務列的「刪除」→「確定刪除？」→ 回到未新增狀態；JSON 與鑰匙圈項目（`security find-generic-password -s anomaly.hex.fork.dashscope -a <qa-data>`，不加 `-w`）皆已移除。

QA 結束後停止此次啟動的 Hex Test、刪除該 worktree 的 `target`，保留 QA 資料夾並寫入回報。

### 12.4 Goldens

fork 畫面只在 `ui.live()` 時繪製。由雲端 Linux subagent 執行 `cargo test --locked --bin hex rune_ui`（不加 `HEX_UPDATE_GOLDENS`），確認全數通過且無 golden 差異。有任何差異就停下交回。Linux 不編譯 Swift bridge（`build.rs` 於 macOS 檢查之後才呼叫），也不編譯 `src/fork`。

## 13. FORK.md

- upstream 表格新增一列：`build.rs` | `compile_swift_bridge("fork/dashscope_socket", "HEXForkDashScopeSocketBridge", &[], None);` after the screen text bridge (1 line) | Builds the Qwen streaming model's WebSocket bridge, `src/fork/dashscope_socket.swift`.
- `src/rune_ui/general.rs` 該列的用途改為「使用 Dropline 辨識、使用 Qwen 辨識」。
- 「Fork-only files」加入：`src/fork/dashscope_socket.swift`、`src/fork/qwen3/{batch,stream,run,socket,live}.rs`、`docs/design/mac-qwen-audio-3-1.pen` 與 `docs/design/mac-qwen-audio-3-1/`。
- 「Qwen3-ASR-Flash (DashScope)」一節更名為「Qwen (DashScope)」並改寫（English），內容涵蓋：三個模型與 id、共用的主機與金鑰、選擇器的服務列與模型列、General 的單一開關、`fork/dashscope-qwen3.json` 的 `model` 欄位（缺少時預設為 Qwen3）、串流的錄音中掛勾（`src/fork/dropline/live.rs` 經由 `dictation.rs` 的 `#[path]` 將文字寫入 `Recording.live_text`）、交接與重送、非即時請求、熱詞、失敗與退回，以及與 iOS 的差異（第 2.1 節）。
- 「Dropline private API › Mac」補上一句：`fork_dropline_live` 在選用 Qwen-Audio 3.1 串流時，也會將錄音交給 `fork::qwen3::live`。

## 14. 驗收標準

1. 第 3 節 11 項行為全部成立；第 12.3 節第 1–7、10 項有截圖或指令輸出，第 8、9 項有結果或註明未驗證原因。
2. 第 10 節 33 個單元測試與第 11 節 4 個 live 測試通過；`scripts/check` 全部通過。
3. 選用串流模型、按住快速鍵錄音且 Labs › Live text 開啟時，HUD 顯示 DashScope 的正體文字；放開後的最終文字來自同一個 task（log 為 `handoff`），未重送錄音。
4. 選用非即時模型時，單次聽寫只送出一個 HTTPS 請求（重試時為兩個），錄音中沒有任何連線。
5. 失敗、逾時或錄音過長時，插入本機模型對同一段錄音的文字並顯示原因；空字串不插入也不退回。
6. Dropline 與 Qwen3-ASR-Flash 的行為及既有測試不變；#60 存下的設定檔升級後仍為 Qwen3-ASR-Flash，選用狀態不變。
7. upstream 檔案只修改 `build.rs` 1 行與 `src/dictation.rs` 的 `take_partial`、`cancel` 掛勾（共 6 行）。
8. log、測試輸出、PR 與回報中皆無金鑰、業務空間主機、DashScope 錯誤訊息與聽寫文字。
9. golden 沒有變更。
10. FORK.md 已依第 13 節更新。

## 15. 實作者要停下交回的情況

- 同一個測試或問題連續修正 2 次仍失敗。
- 遇到計畫未涵蓋的設計決定，或程式碼位置、名稱與計畫不符（特別是第 5.10 節用到的 `Recording` 欄位）。
- 需要修改第 5.1 節「不改」清單中的檔案，或 upstream 改動超出 `build.rs` 1 行與 `src/dictation.rs` 的兩處掛勾。
- live 測試顯示事件格式與第 5.6 節不同（例如中間結果為差量而非整句），或非即時不傳送 `X-DashScope-SSE` 時未回傳 `output.text`。
- 出現任何 golden 變更。
- 擁有者在第 16 節選擇了標註「停下交回」的選項。

## 16. 需要擁有者決定

各項先依「推薦」實作。

### D1. 串流模型的即時文字

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 錄音中一律串流；Labs › Live text 開啟時才在 HUD 顯示 | 放開後最快取得文字（不必重送）；顯示規則與本機模型相同，不增加設定 | Live text 關閉時看不到文字；已取消的錄音也已送出聲音 |
| B. 僅在 Labs › Live text 開啟時串流；關閉時於放開後整段送出（比照 iOS 的「Show what I say」） | 不看文字時不在錄音中送出聲音 | Live text 關閉時，串流模型只是較慢的整段辨識 |
| C. 一律串流，也一律顯示，不看 Labs › Live text | 選用串流就看得到文字 | 與本機模型的規則不同；HUD 會出現未在 Labs 開啟的區塊 |

推薦 A。

改選時：選 B 時，`fork_dropline_live` 只在 `shows` 為 true 時呼叫 `stream(recording)`，其餘不變；選 C 時，`shows` 一律傳入 true。兩者都不必修改設計稿。

### D2. 選擇器的版面

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 一個服務列「Qwen（阿里雲百煉）」（主機、刪除）加上三個模型列（使用／使用中）（設計稿） | 一把金鑰對應一個「刪除」，語意清楚；三個模型地位相同 | 會改動 #60 的列（名稱與「使用」的位置） |
| B. 保留現有的「Qwen3-ASR-Flash」列不動，存好金鑰後在下方新增兩列 | 程式改動最少 | 刪除 Qwen3-ASR-Flash 會一併刪除另外兩個模型；未存金鑰時看不到新模型 |

推薦 A。

改選 B 時：停下交回，須重繪設計稿並修改第 5.11 節。

### D3. General 的開關

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 一個「使用 Qwen 辨識」，開啟時使用上次選擇的模型（設計稿） | 與 iOS 的「使用 Qwen 辨識」一致；General 只多一列 | 換模型須開啟選擇器 |
| B. 每個模型各設一個開關（共 4 個互斥開關） | 在 General 就能切換模型 | 4 個互相關閉的開關實際上是單選，容易造成誤解 |

推薦 A。

改選 B 時：`general_rows` 依 `Model::ALL` 各新增一列「使用 <模型名稱> 辨識」，key 為 `fork-qwen-switch-{stream|batch|qwen3}`，開啟時呼叫 `select_model(model)`、關閉時呼叫 `select(false)`；設計稿的 General frame 須補繪，因此先停下交回。

### D4. 「過濾語氣詞並潤色」

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 不做，串流一律傳送 `disfluency_removal_enabled: false` | 不增加控制項；與 iOS 預設相同；Hex 的 Output 之後仍會整理文字 | 無法讓 DashScope 先刪掉「嗯」「呃」 |
| B. 在串流模型列下方加上開關，存進 JSON | 與 iOS 一樣可切換 | 多出一個控制項與設定欄位；只對串流有效 |

推薦 A。

改選 B 時：停下交回，須補繪設計稿並新增設定欄位。

### D5. WebSocket 的實作方式

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 以 Swift bridge 封裝 `URLSessionWebSocketTask`（`build.rs` +1 行） | 與 iOS 同一套網路堆疊；走系統 proxy；比照 fork 既有的 screen text bridge 寫法；不動 `Cargo.lock` | 多一個 Swift 檔案與 FFI；只能在 macOS 測試 |
| B. 新增 `tungstenite` crate（`native-tls`） | 純 Rust，方便寫測試 | `Cargo.toml` +1 行、`Cargo.lock` 新增約 4 個 package，每天合併 upstream 時 `Cargo.lock` 容易衝突；不走系統 proxy |

推薦 A。

改選 B 時：`socket.rs` 改用 `tungstenite::client::connect_with_config`（`native-tls` feature），不寫 Swift 檔案、不修改 `build.rs`；將 `Cargo.toml` 與 `Cargo.lock` 列入允許的 upstream 改動並在 FORK.md 寫明；第 12.2 節的 diff 檢查改為允許這兩個檔案。

## 17. 風險與未驗證

| 項目 | 狀態 | 如何確認 |
|---|---|---|
| 非即時不傳送 `X-DashScope-SSE: disable` 也會回傳 JSON | DashScope 文件寫預設非 SSE；iOS 有傳送 | 第 11.1 節第 1 項 |
| Mac 送出的 PCM 與 iOS 相同、事件格式相同 | 同一模型與參數；Mac 尚未實測 | 第 11.1 節第 2 項 |
| Swift bridge 的接收迴圈與關閉 | 新程式碼 | 第 11.1 節第 2–4 項；QA 第 8 項 |
| 錄音中的 `feed` 不拖慢錄音迴圈 | 只做鎖定、轉換與 channel 送出；金鑰與連線都在 run 的執行緒執行 | 單元測試 32；QA 第 8 項 log 無錄音延遲警告 |
| 快速鍵錄音的交接（`head` 相等） | 依 `Recording::finish` 的程式碼推論：最終 clip 為錄音中 `recorded` 的前段 | 單元測試 24、32；QA 第 8 項 |
| Labs › Stop phrase 不會因雲端串流而觸發 | `report_live_text` 只讀取本機串流 | 已知限制，不處理 |
| 業務空間主機接受 WebSocket | iOS 已使用同一主機 | 第 11.1 節（業務空間主機那一輪） |
| 準確度與延遲，與 Qwen3-ASR-Flash、本機模型的比較 | 尚未測試 | 擁有者使用後回報 |

## 18. 實作後修訂（review 後）

實作與 review 後，下列各點以程式為準，與前文不同處以此節為準：

1. `fork::qwen3::live::feed(id, recorded) -> bool` 不再回傳文字也不收 `shows`；新增 `partial(id)` 取出該錄音 session 的新字（其他錄音的 session 不會被讀到）。`fork_dropline_live` 在 session 開啟時決定 `recording.show_live_text`，文字經 `src/dictation.rs` 的 `take_partial` 掛勾（4 行，upstream）交給 `report_live_text`，因此 HUD 與 Labs › Stop phrase 都讀得到。`fork_dropline_partial` 只在有人要字時才取字（Labs › Live text、Labs › Stop phrase 或 `live_text::demanded()`），與本機 engine 的條件相同。`DictationCapture::cancel` 的掛勾（2 行，upstream）在錄音被取消時結束該錄音的 session（`live::cancel(id)`），所以已排隊的音訊不會再送出，之後的 clip 也不會交接給它。upstream 只改 `build.rs` 1 行與 `dictation.rs` 6 行（`take_partial` 4 行、`cancel` 2 行）。已知限制：保留取消文字的 Labs 路徑（`audio.rs` 的 `CancelSpoken`）是 `finish_with_tail` 而非 `cancel`，session 要等下一段錄音或 15 秒 idle 才結束；程式啟動的 local API clip 若在 5 秒內以完全相同的前 16,000 個樣本開頭，才會接到它（真實麥克風音訊不會逐樣本重複），不另處理。第 10 節第 23 項改為 `the_words_heard_come_out_once_per_change`。
2. `Run::send` 以未被 socket 取走的位元組數為上限（2 MiB，約 1 分鐘 PCM）；超過時該 run 以 `Network("傳送落後")` 失敗，錄音不被阻塞，放開後整段重送。接收執行緒結束時喚醒送出執行緒，送出執行緒不再送出已排隊的音訊；失敗的 run 在正在進行的那一次 send 結束後即放開 socket（一次 send 最久 10 秒）。
3. 串流句子以 `cjk_spacing::join_pieces` 串接（中文後接拉丁字會補空格）；第 5.6 節的 `join` 取消，第 10 節第 12 項改為 `sentences_join_like_the_other_engines_do`。
4. 退回紀錄附上失敗的模型（`set_fallback(model, …)`、`last_fallback_for(model)`）：黃字顯示在失敗的那個模型列，直到該 Qwen 模型下一次成功回答或服務被刪除（本機或 Dropline 的聽寫成功不會清除）；General 只在使用中的模型就是失敗的模型時顯示。
5. 未知的 `model` id 讀成 Qwen3-ASR-Flash 並記錄一行警告。
6. 錄音中已收到無法重送的失敗時，session 暫存其失敗為答案（第 5.8 節 `finish` 的條件）。
7. 「失敗後重送」的 log 只在成功時記 `Qwen stream answered`。
