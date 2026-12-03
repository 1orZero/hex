# Hex Mac：Qwen3-ASR-Flash 雲端聽寫

2026-12-03，規劃。範圍為 `stable` 的 Mac App，基準 commit 為 `4bcc61bdc`（v3.5.2 加上 fork PR，含 #55）。設計稿為 `docs/design/mac-qwen3-asr-flash.pen`，匯出圖檔位於 `docs/design/mac-qwen3-asr-flash/`。

本計畫供實作 agent 使用。第 14 節各項先依「推薦」實作；若擁有者改選其他選項，則依該項的「改選時」調整。遇到計畫未涵蓋的設計決定，或同一問題連續修正 2 次仍失敗時，停下並交回撰寫計畫的模型，不要自行猜測。動工前必須取得擁有者核准的設計稿。

## 0. 已定案的決定（不重議）

擁有者於 2026-12-03 決定：

1. 做法比照 Mac 的 Dropline 私人 API（`src/fork/dropline.rs`、`src/rune_ui/fork_dropline.rs`，掛在 `src/rune_ui/picker.rs`）：在模型選擇器新增一個雲端項目；聽寫結束後整段錄音只送出一次；不顯示也不送出即時文字（與 #55 的 Dropline 相同）；雲端失敗時改由本機模型轉寫同一段錄音，並記錄失敗原因。
2. DashScope API 金鑰只在 App 設定中輸入一次，存進 App 自己的鑰匙圈，不讀取語音服務 App 的鑰匙圈。
3. App 將另外改名為「Hex Fork」（bundle ID `io.veraze.hex.mac`，資料夾不變），本計畫不處理改名。新增的介面文字不寫「Hex」。

不在範圍內：會議、Annotate、即時／串流 Qwen、Fun-ASR、iOS。

## 1. 結論

- 在模型選擇器底部的「自訂辨識服務」區段中，於 Dropline 列下方新增一列「Qwen3-ASR-Flash」。新增時填入主機與 API 金鑰；儲存前先以該金鑰呼叫一次免費的 `GET /compatible-mode/v1/models` 驗證，失敗時不儲存任何資料。
- 選用 Qwen3-ASR-Flash 時，聽寫結束後將整段錄音（縮短長停頓後的 24 kbit/s Ogg Opus）以單次 `POST https://<主機>/compatible-mode/v1/chat/completions`（model `qwen3-asr-flash`）送出。回傳文字轉為正體中文後取代本機文字，後續的修正、模式、轉換與貼上流程維持不變。
- Dropline、Qwen3-ASR-Flash 與本機模型三者互斥：同一次聽寫只走單一雲端服務。選用其中一個雲端服務時，另一個即取消選用；在選擇器或選單列改選本機模型時，兩個雲端服務皆取消選用。
- 程式重用 Dropline 的 seam：upstream 掛勾沿用現有的 `fork::dropline::*` 呼叫，由 `src/fork/dropline.rs` 依目前選用的服務分流。upstream 檔案的更動：`src/rune_ui.rs`（`poll` 加 1 行，見第 4.8 節）與 `src/rune_ui/general.rs` 中既有的 fork 掛勾從 4 行改為 2 行（第 14 節 D1 推薦選項 A；若選 B，只剩 `src/rune_ui.rs`）。`src/fork.rs` 是 fork 自己的檔案（加入 `pub mod qwen3;`），不算 upstream 改動，但會出現在 diff 輸出中。
- 視窗中的 fork 畫面在 scene 與測試裡不會繪製（`Ui::live()` 為 false），因此 golden 不變。

## 2. 參考來源

- iOS 參考實作：`ios-stable` 的 `ios/HEXShared/Fork/ForkDashScopeQwen3.swift`（#58 合併）、`ForkDashScopeClient.swift`（失敗原因、金鑰驗證）、`ForkDashScopeSettings.swift`（主機規則、鑰匙圈 service）。
- iOS 計畫：`ios-stable` 的 `docs/plans/ios-qwen-batch.md` 第 10 節（live 測試結果）、第 14 節與第 15 節。
- Mac Dropline：`src/fork/dropline.rs`、`src/fork/dropline/{client,audio,keychain,store,live}.rs`、`src/rune_ui/fork_dropline.rs`，以及 `FORK.md` 的「Dropline private API」一節。

### 2.1 沿用 iOS 的決定，以及 Mac 不同之處

| 項目 | iOS（#58） | Mac（本計畫） | 不同的原因 |
|---|---|---|---|
| Endpoint 與 body | `/compatible-mode/v1/chat/completions`，`stream: false`，`asr_options.enable_itn: true` | 相同 | — |
| 字典 | `system` 訊息，`content` 為 `[{type:"text", text}]`，以 `", "` 串接，最多 3,000 字元，超過時從後方截除整個詞；沒有詞時不送出 | 相同；詞彙來自 `crate::dictation::vocabulary::terms()`（與 Dropline 送出的詞相同） | Mac 沒有 iOS 的超級熱詞清單 |
| 語言 | 設定頁提供語言選單（自動、國語、粵語、英文） | 一律自動，不帶 `asr_options.language`（第 14 節 D2） | Mac 的 Hex 語言設定屬於本機模型；目前設為 `auto` |
| 錄音上限 | 縮短長停頓後 298 秒；Data URI 超過 10 MiB 視為過長 | 相同 | — |
| 短錄音與靜音 | 回覆僅含字典裡的詞（DVL 的 `isEcho`）視為沒有說話；空字串不插入，也不退回本機 | 相同。Mac 的 `shorten_pauses` 不會清空錄音（找不到語音時保留全部），因此不另設最短長度 | — |
| 逾時與重試 | 每次等待 `10 秒 + Ogg bytes / 30 毫秒`，不超過剩餘時間；502、503、504 與網路錯誤在剩餘 5 秒以上時重試一次；逾時、429、金鑰被拒與錄音過長均不重試 | 相同 | — |
| 整體時間預算 | App 25 秒、鍵盤 20 秒 | 25 秒（第 14 節 D3） | 沿用 iOS App 的設定值；Dropline 的 10 秒對 3 分鐘以上的錄音過短（iOS live 測試：189 秒錄音的 API 耗時 7.3 秒） |
| 輸出過長 | `finish_reason == "length"` 或 `completion_tokens >= 4095` 視為回應格式錯誤 | 相同 | — |
| 主機 | 只接受 `dashscope.aliyuncs.com` 或 `<workspace>.cn-beijing.maas.aliyuncs.com` | 相同 | — |
| 金鑰驗證 | `GET /compatible-mode/v1/models`，200 通過，401／403 回傳「金鑰無效」 | 相同 | — |
| 失敗原因文字 | 「逾時」「網路錯誤」等 | 相同，但網路錯誤附上 `crate::net::reason` 細節：「網路錯誤：…」 | 與 Mac Dropline 寫法一致 |
| DashScope 回傳的錯誤訊息 | 不寫入 log、設定頁或失敗原因 | 相同 | — |
| 鑰匙圈 | service `anomaly.hex.fork.dashscope`，account `api-key`，App Group | service `anomaly.hex.fork.dashscope`，account 為資料夾路徑 | 與 Mac Dropline 相同：Hex Test 使用獨立資料夾時，不會讀到或覆蓋正式版金鑰 |
| 繁體轉換 | `ForkDroplineClient.traditionalChinese` | `crate::fork::dropline::traditional` | 同一套規則的 Mac 實作 |

鑰匙圈 service 名稱雖含 `hex`，但屬於內部識別名稱，不出現在介面中；此處沿用 Dropline（`anomaly.hex.fork.dropline-private`）與 iOS 的命名，改名時不需更動。

## 3. 使用者看到的行為

括號內為設計稿的 frame 名稱，淺色與深色各一張。

1. **未新增**（`Picker · Qwen3 未新增`）：在選擇器「All speech models」捲動到底部，「自訂辨識服務」下方依序為 Dropline 列（不變）、一條分隔線、「Qwen3-ASR-Flash」與「新增…」按鈕，不附說明文字。
2. **表單**（`Picker · Qwen3 表單`）：點擊「新增…」後，該列切換為表單，包含名稱、「主機」欄位（預填 `dashscope.aliyuncs.com`）、「API 金鑰」欄位（遮蔽輸入，placeholder `sk-…`）、「取消」與「儲存」。在金鑰欄位按 Return 等同於點擊「儲存」。
3. **驗證中**：點擊「儲存」後，按鈕變為「驗證中…」並停用，「取消」同步停用。驗證於背景執行緒執行，介面不會卡住。（設計稿未另繪此狀態，文字與 Dropline 相同。）
4. **驗證失敗**（`Picker · Qwen3 金鑰無效`）：表單保留原本輸入，按鈕下方以紅字（`p.danger()`）顯示原因（見第 6.2 節），不儲存任何資料。
5. **已儲存、未使用**：該列顯示服務名稱，下方為一行灰字（`p.faint()`）「<主機> · 失敗時改用 <本機模型>」，右側為「刪除」與「使用」。金鑰儲存後不再顯示，連遮蔽片段也不顯示；若要更換金鑰，需先刪除再新增（與 Dropline 相同）。儲存後不會自動選用。
6. **使用中**（`Picker · Qwen3 使用中`）：點擊「使用」後即選用 Qwen3-ASR-Flash 並關閉選擇器。右側「使用」改為藍點加「使用中」；原本使用中的本機模型改顯示灰點加「失敗時改用」；Dropline 列若已設定，則顯示「使用」。
7. **上次失敗**（`Picker · Qwen3 上次失敗`）：最近一次 Qwen3 聽寫退回本機時，灰字下方多出一行黃字（`p.warning()`）「<多久前>改用 <本機模型>：<原因>」，例如「3 分鐘前改用 Qwen3-ASR 0.6B：逾時」。下一次 Qwen3 成功時該行消失。此狀態僅存於記憶體，重新啟動 App 後不保留（與 Dropline 相同）。
8. **刪除**：點擊「刪除」後變為紅色的「確定刪除？」，再次點擊才刪除金鑰與設定檔。若正在使用中，刪除後切回本機模型。
9. **General**（`General · Qwen3 使用中`、`General · Qwen3 上次失敗`）：Speech model 列的值顯示「Qwen3-ASR-Flash」，下方為灰字「失敗時改用 <本機模型>」，或上次失敗時的黃字。下方列出各個已設定雲端服務的開關：「使用 Dropline 辨識」（已設定 Dropline 時）與「使用 Qwen3-ASR-Flash 辨識」（已設定 Qwen3 時）。開啟其中一個會關閉另一個；關閉後回到本機模型（第 14 節 D1）。
10. **聽寫**：選用 Qwen3-ASR-Flash 時，錄音期間不開啟本機串流、不顯示即時文字，也不送出任何請求（與 Dropline 相同，Labs › Live text 僅對本機模型有效）。放開後送出一次請求，成功時插入回傳文字。
11. **History**：Speech model 欄位顯示「Qwen3-ASR-Flash」；退回本機時顯示「<本機模型>（Qwen3-ASR-Flash 失敗後改用）」，例如「Qwen3-ASR 0.6B（Qwen3-ASR-Flash 失敗後改用）」。Inference 時間為 Qwen3 請求耗時；退回時為 Qwen3 嘗試加上本機轉寫的總時間。
12. **其他地方不變**：會議、Annotate、`/transcriptions` 與 `/streams` 維持使用本機模型（會議僅依 Dropline 是否選用決定）。從選單列改選本機模型時，兩個雲端服務皆取消選用。`hex settings` 沒有對應 key，因為設定不寫入 `settings.json`（與 Dropline 相同）。

## 4. 程式結構

### 4.1 檔案總表

| 檔案 | 新增或修改 | 內容 |
|---|---|---|
| `src/fork.rs` | 修改（fork 檔） | 加入 `pub mod qwen3;`，依字母順序放在 `pub mod meeting_seam;` 之後 |
| `src/fork/qwen3.rs` | 新增 | 服務狀態、選用、儲存、刪除與聽寫入口（4.2） |
| `src/fork/qwen3/request.rs` | 新增 | 主機規則、body、回應判讀、重試、金鑰驗證、base64，以及單元測試與 live 測試（4.3） |
| `src/fork/qwen3/store.rs` | 新增 | `fork/dashscope-qwen3.json` 讀寫（4.6） |
| `src/fork/dropline.rs` | 修改（fork 檔） | 依選用服務分流、互斥與 History 名稱（4.4、4.5） |
| `src/fork/dropline/client.rs` | 修改（fork 檔） | 可見度改為 `pub(crate)`；`Failure` 新增 `Qwen3(String)` |
| `src/fork/dropline/audio.rs`、`src/fork/dropline/audio/opus.rs` | 修改（fork 檔） | `shorten_pauses`、`ogg_opus` 改為 `pub(crate)` |
| `src/fork/dropline/keychain.rs` | 修改（fork 檔） | `read`／`write`／`delete` 新增 `service` 參數 |
| `src/fork/dropline/live.rs` | 修改（fork 檔） | 改為檢查 `cloud_selected()`；新增一個測試 |
| `src/rune_ui/fork_dropline.rs` | 修改（fork 檔） | General 名稱、狀態與開關；區段內加入 Qwen3 列（4.7） |
| `src/rune_ui/fork_dropline/qwen3.rs` | 新增 | Qwen3 列、表單、儲存與刪除（4.7） |
| `src/rune_ui/general.rs` | 修改（upstream 檔，既有 fork 掛勾） | 將 4 行的 `if let Some(row) = …general_row…` 改為 2 行的 `rows.extend(…general_rows…)`（4.8，D1 選 A 時） |
| `FORK.md` | 修改 | 第 11 節 |
| `docs/design/mac-qwen3-asr-flash.pen`、`docs/design/mac-qwen3-asr-flash/*.png` | 已在本計畫分支 | 設計稿 |

不改：`Cargo.toml`、`Cargo.lock`（不新增套件，base64 自行實作約 15 行）、`src/parakeet.rs`、`src/dictation.rs`、`src/dictation/modes/output.rs`、`src/rune_ui/picker*.rs`、`src/macos_rune.rs`、`scripts/*-exceptions.txt`、labs、`site/`、`docs/features/`。新檔置於 `src/rune_ui/fork_dropline/` 子資料夾，因此 `src/rune_ui` 的檔案數維持 62。

### 4.2 `src/fork/qwen3.rs`

整個檔案僅在 macOS 編譯（`src/fork.rs` 由 `main.rs` 內的 macOS `mod fork;` 引入）。模組文件說明：將 DashScope 的 Qwen3-ASR-Flash 作為雲端聽寫服務；聽寫結束後整段錄音一次送出；失敗時由本機模型轉寫同一段錄音。

```rust
mod request;
mod store;

pub const NAME: &str = "Qwen3-ASR-Flash";
pub const DEFAULT_HOST: &str = "dashscope.aliyuncs.com";
const KEYCHAIN_SERVICE: &str = "anomaly.hex.fork.dashscope";
/// The model takes 5 minutes; a clip stops short of that at 298 s.
const MAX_KEPT_SECONDS: usize = 298;
/// The whole wait for one dictation, the one retry included.
const DICTATE_BUDGET: Duration = Duration::from_secs(25);

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Provider { pub host: String, pub selected: bool }

pub fn provider() -> Option<Provider>;
pub fn selected() -> bool;               // 測試時讀 thread-local，與 dropline::selected 相同寫法
#[cfg(test)] pub(crate) fn select_for_test(selected: bool);
pub fn last_fallback() -> Option<crate::fork::dropline::Fallback>;
pub(crate) fn set_fallback(fallback: Option<crate::fork::dropline::Fallback>);
pub fn select(selected: bool) -> Result<(), String>;   // 4.5
pub fn deselect();                                     // 選用中才取消；失敗只寫 warn log
pub fn save(host: &str, key: &str) -> Result<(), String>; // 阻塞網路，UI 從背景執行緒呼叫
pub fn delete() -> Result<(), String>;
pub(crate) fn transcribe(samples: &[f32], vocabulary: &[String]) -> Result<String, request::Failure>;
```

- 狀態：`static STATE: Mutex<State>`，`State { loaded, provider: Option<Provider>, key: Option<String>, fallback: Option<Fallback> }`，首次讀取時從 `store::load()` 載入，寫法比照 `dropline::state()`。
- `save(host, key)` 依序執行：
  1. `host = request::normalized_host(host)`；若 `request::is_beijing(&host)` 不成立，回傳「這不是北京區域的 DashScope 主機」。
  2. 若 `key.trim()` 為空或含空白，回傳「API 金鑰不能是空的或含空白」。
  3. 呼叫 `request::check_key(&client::Http, &host, key)`，失敗時回傳驗證錯誤訊息（第 6.2 節）。
  4. 依 `dropline::save` 順序：先讀取舊金鑰，再呼叫 `keychain::write(KEYCHAIN_SERVICE, &account, key)` 與 `store::save`；若 `store::save` 失敗，還原或刪除鑰匙圈中的值，並回傳「無法儲存設定：<錯誤>」。`selected` 保留原值（新增時為 false）。
  5. 更新記憶體狀態：寫入 provider、key，並設 `fallback = None`。
- `delete()`：依序執行 `store::remove`、清空記憶體狀態與 `keychain::delete(KEYCHAIN_SERVICE, &account)`；錯誤訊息比照 Dropline：「無法刪除設定：…」。
- `transcribe(samples, vocabulary)` 依序執行：
  1. `credentials()`：主機取自 provider；金鑰優先讀取記憶體，沒有時才讀取鑰匙圈並快取（讀取鑰匙圈時不持有 `STATE`，與 `dropline::credentials` 相同）。缺少 provider 或金鑰時回傳 `NotConfigured`，鑰匙圈讀取失敗則回傳 `Keychain(detail)`。
  2. `kept = dropline::audio::shorten_pauses(samples)`；若 `kept.len() > MAX_KEPT_SECONDS * 16_000`，直接回傳 `TooLong`，不送出請求。
  3. `ogg = dropline::audio::ogg_opus(&kept)`，錯誤轉為 `Encoding(detail)`。
  4. `terms = request::terms(vocabulary)`；`body = request::body(&ogg, terms.as_deref())?`（Data URI 超過 10 MiB 時回傳 `TooLong`）。
  5. 呼叫 `request::recognize(&client::Http, &host, &key, body, ogg.len(), terms.as_deref(), Instant::now() + DICTATE_BUDGET)`。
- 鑰匙圈 account 使用 `crate::fork::dropline::keychain_account()`（改為 `pub(crate)`）。

### 4.3 `src/fork/qwen3/request.rs`

由純函式與一個重試迴圈組成，全部可用假的 `Transport` 測試。

```rust
pub(super) const MODEL: &str = "qwen3-asr-flash";
const PATH: &str = "/compatible-mode/v1/chat/completions";
const MODELS_PATH: &str = "/compatible-mode/v1/models";
const MAX_URI_BYTES: usize = 10 * 1_048_576;
const MAX_TERM_CHARS: usize = 3_000;
const MAX_COMPLETION_TOKENS: u64 = 4_095;
const RETRY_FLOOR: Duration = Duration::from_secs(5);
const CHECK_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Failure { NotConfigured, Keychain(String), KeyRefused(u16), RateLimited,
    Http(u16), Timeout, Network(String), InvalidResponse, TooLong, Encoding(String) }
impl fmt::Display for Failure { … }   // 文字見第 6.1 節
impl Failure { fn retryable(&self) -> bool }  // Http(502|503|504) 與 Network(_) 為 true

pub(super) fn normalized_host(text: &str) -> String;  // trim、轉小寫、去掉 https:// http:// wss:// ws://、去掉第一個 / 之後
pub(super) fn is_beijing(host: &str) -> bool;         // dashscope.aliyuncs.com 或 [a-z0-9-]+.cn-beijing.maas.aliyuncs.com，整段比對
pub(super) fn terms(vocabulary: &[String]) -> Option<String>;
pub(super) fn body(ogg: &[u8], terms: Option<&str>) -> Result<Vec<u8>, Failure>;
pub(super) fn timeout(bytes: usize) -> Duration;      // 10 s + bytes / 30 ms
pub(super) fn is_echo(text: &str, terms: &str) -> bool;
pub(super) fn answer(status: u16, body: &[u8], terms: Option<&str>) -> Result<String, Failure>;
pub(super) fn recognize(transport: &dyn Transport, host: &str, key: &str, body: Vec<u8>,
    ogg_bytes: usize, terms: Option<&str>, deadline: Instant) -> Result<String, Failure>;
pub(super) fn check_key(transport: &dyn Transport, host: &str, key: &str) -> Result<(), String>;
fn base64(bytes: &[u8]) -> String;                    // 標準字母表，補 =
```

`Transport`、`Request` 與 `Response` 沿用 `crate::fork::dropline::client`（改為 `pub(crate)`）。`is_beijing` 不使用 regex 套件：去掉結尾 `.cn-beijing.maas.aliyuncs.com` 後，剩餘字串非空且只含 `a-z0-9-`，或整段等於 `dashscope.aliyuncs.com`。

**請求**（`recognize` 每次嘗試送出）：

```http
POST https://<host>/compatible-mode/v1/chat/completions
Authorization: Bearer <key>
Content-Type: application/json
```

```json
{
  "model": "qwen3-asr-flash",
  "messages": [
    {"role": "system", "content": [{"type": "text", "text": "qa-詞一, Dropline"}]},
    {"role": "user", "content": [{"type": "input_audio", "input_audio": {"data": "data:audio/ogg;base64,T2dnUw..."}}]}
  ],
  "stream": false,
  "asr_options": {"enable_itn": true}
}
```

- 以 `serde_json::json!` 組合 body。沒有字典詞時省略整個 `system` 訊息，且不帶 `asr_options.language`（D2）。
- `terms`：每個詞先 trim 並略過空字串；依序串接，從第二個詞起於前面加上 `", "`；若加入後超過 3,000 個字元（`chars().count()`）便停止，不截斷單一詞彙；結果為空時回傳 `None`。
- `body`：Data URI 格式為 `"data:audio/ogg;base64," + base64(ogg)`，長度（bytes）超過 `MAX_URI_BYTES` 時回傳 `TooLong`。

**重試**（`recognize`）：最多嘗試兩次。每次計算 `wait = min(timeout(ogg_bytes), deadline - now)`；`wait` 為 0 時直接回傳 `Timeout`。送出的 `Request` 使用 `timeout: wait`。`Transport` 回傳 `client::Failure::Timeout` 時轉為 `Timeout`，`client::Failure::Network(d)` 轉為 `Network(d)`，其餘 `client::Failure` 轉為 `Network(failure.to_string())`。僅在第一次結果符合 `retryable()` 且剩餘時間不少於 `RETRY_FLOOR` 時送出第二次，兩次 body 相同。

**回應**（`answer`）：

| 情況 | 結果 |
|---|---|
| 200，`choices[0].message.content` 為字串 | trim 後：若 `terms` 有值且 `is_echo` 成立則回傳 `Ok("")`；否則回傳 `Ok(crate::fork::dropline::traditional(trimmed))` |
| 200，`choices[0].finish_reason == "length"` 或 `usage.completion_tokens >= 4095` | `InvalidResponse`（優先於上一列判斷） |
| 200，非 JSON 或缺少 `content` | `InvalidResponse` |
| 400，`error.code` 或頂層 `code` 為 `InvalidFile.AudioLengthError` 或 `AUDIO_DURATION_TOO_LONG`，或 `error.message`／`message` 轉小寫後含 `too long` | `TooLong` |
| 其他 400 | `Http(400)` |
| 401、403 | `KeyRefused(status)` |
| 429 | `RateLimited` |
| 其他 | `Http(status)` |

DashScope 的 `message` 僅供判斷使用，不放進 `Failure`、log 或畫面。

**`is_echo`**（比照 iOS）：`terms` 以 `", "` 切分；回覆以 `, ， 、 ; ； \n` 切分。每段去除前後空白與標點並轉為小寫，捨棄空段。段數少於 2 或多於詞數時不算 echo；恰好 2 段時，必須等於字典前兩個詞才算 echo；3 段以上時，只要等於字典中任一段連續詞彙即算 echo。

**金鑰驗證**（`check_key`）：以 Bearer key 送出 `GET https://<host>/compatible-mode/v1/models`，`timeout: CHECK_TIMEOUT`。200 回傳 `Ok`；401、403 回傳「金鑰無效」；其他狀態碼、逾時與網路錯誤皆回傳「無法連線到 DashScope，請稍後再試」。

### 4.4 `src/fork/dropline.rs`：依選用的服務分流

upstream 掛勾（`parakeet.rs` 的 `job`／`local`／`wait`、`output.rs` 的 `history_model`、`capture_actions.rs` 的 `prepare`、`macos_rune.rs` 的 `deselect`）均不更動，只修改它們呼叫的 fork 函式：

1. 新增：

   ```rust
   /// Which cloud service a dictation's clip goes to.
   #[derive(Clone, Copy, Debug, PartialEq, Eq)]
   pub enum Cloud { Dropline, Qwen3 }

   impl Cloud {
       /// The name the picker, General, and History show.
       fn name(self) -> &'static str { match self { Self::Dropline => NAME, Self::Qwen3 => crate::fork::qwen3::NAME } }
       /// The name in History's fallback note: "（Dropline 失敗後改用）".
       fn short(self) -> &'static str { match self { Self::Dropline => "Dropline", Self::Qwen3 => crate::fork::qwen3::NAME } }
       fn log_name(self) -> &'static str { match self { Self::Dropline => "dropline-private", Self::Qwen3 => "dashscope-qwen3" } }
   }

   /// The cloud service dictation uses, if any.
   pub fn cloud() -> Option<Cloud> {
       if selected() { Some(Cloud::Dropline) } else if crate::fork::qwen3::selected() { Some(Cloud::Qwen3) } else { None }
   }
   pub fn cloud_selected() -> bool { cloud().is_some() }
   ```

2. `selected()` 維持僅代表 Dropline。會議（`dropline::meeting`）與 `prepare()` 繼續只檢查 `selected()`，因此選用 Qwen3 時會議維持使用本機模型，也不會預先建立 Dropline session。
3. `Job` 新增欄位 `cloud: Cloud`。`job()` 改為 `let Some(cloud) = cloud() else { return None };`；僅 `Cloud::Dropline` 取用 `state().prepared`，Qwen3 的 `session` 填 `new_session()`（不實際使用）。
4. `local()` 不變：有 `Job` 時延後本機轉寫。
5. `transcribe(job)` 開頭依 `job.cloud` 分流：`Cloud::Qwen3` 呼叫 `crate::fork::qwen3::transcribe(&job.samples, &job.vocabulary).map_err(|failure| client::Failure::Qwen3(failure.to_string()))`；`Cloud::Dropline` 走既有邏輯。
6. `client::Failure` 末尾新增 `Qwen3(String)`，`Display` 原樣輸出字串；`is_authorization` 不計入此變體。
7. `answer()` 簽章不變。內部將 `NAME` 改為 `job.cloud.name()`，`"（Dropline 失敗後改用）"` 改為 `format!("{model}（{} 失敗後改用）", job.cloud.short())`，log 的 `provider = "dropline-private"` 改為 `provider = job.cloud.log_name()`，log 訊息改為 `"transcribed dictation in the cloud"` 與 `"cloud transcription failed; using the local model"`。
8. `wait()` 改為依服務記錄退回狀態：

   ```rust
   pub fn wait(job: Option<Job>, local: Local) -> Result<Transcribed, String> {
       let cloud = job.as_ref().map(|job| job.cloud);
       answer(job, local, transcribe, move |fallback| match cloud {
           Some(Cloud::Qwen3) => crate::fork::qwen3::set_fallback(fallback),
           _ => state().fallback = fallback,
       })
   }
   ```

9. 測試用的 `qa_job()` 補上 `cloud: Cloud::Dropline`，既有測試斷言不變。
10. 模組文件第一段補上一句：此模組同時作為雲端聽寫的分流點，選用 Qwen3-ASR-Flash 時，由 `job` 與 `wait` 將錄音交給 `crate::fork::qwen3`。

### 4.5 互斥

- `dropline::select(true)`：開頭先呼叫 `crate::fork::qwen3::deselect()`。
- `qwen3::select(true)`：若 `dropline::selected()` 為 true，開頭先呼叫 `crate::fork::dropline::select(false)`；若回傳錯誤即原樣回傳，不變更 Qwen3 狀態。
- `select(false)`：兩邊均只修改自身狀態。
- `dropline::deselect()`（在選擇器或選單列選用本機模型時皆會呼叫）：在既有程式後加上 `crate::fork::qwen3::deselect();`。
- `qwen3::select`：沒有 provider 時回傳「沒有設定 Qwen3-ASR-Flash」；儲存失敗時回傳「無法儲存設定：…」。

### 4.6 儲存與鑰匙圈

- `src/fork/qwen3/store.rs`：比照 `dropline/store.rs`，路徑為 `<資料夾>/fork/dashscope-qwen3.json`，內容為 `{"host": "...", "selected": false}`，使用 `crate::app_paths::create_private_dir` 與 `crate::durable::write`。無法解析的檔案寫入 warn log，並視為未設定。
- `src/fork/dropline/keychain.rs`：`read(service, account)`、`write(service, account, secret)` 與 `delete(service, account)` 新增 `service` 參數；`SERVICE` 常數移至 `dropline.rs` 並更名為 `KEYCHAIN_SERVICE`，值維持不變。`dropline.rs` 內 4 處呼叫補上第一個參數。模組文件改為「一個 generic password：service 由呼叫端給，account 是資料夾路徑」。錯誤文字「讀不到鑰匙圈的 token」維持不變（供 Dropline 使用）；Qwen3 的 `Keychain(detail)` 顯示「讀不到鑰匙圈的金鑰：<detail>」。
- `dropline.rs`：`mod audio;`、`mod client;`、`mod keychain;` 改為 `pub(crate) mod …`；`keychain_account()` 改為 `pub(crate)`。`client.rs` 的 `Failure`、`Request`、`Response`、`Transport`、`Http` 從 `pub(super)` 改為 `pub(crate)`。`audio.rs` 的 `shorten_pauses` 與 `pub(super) use opus::ogg_opus`、`opus.rs` 的 `ogg_opus` 皆改為 `pub(crate)`。其餘項目可見度維持不變。
- 設定與金鑰均不寫入 `settings.json`，因此不需要 `hex settings` key，也不必執行 `scripts/check labs control::settings`。

### 4.7 視窗

`src/rune_ui/fork_dropline.rs`：

- 檔案頂端（`#[cfg(not(target_os = "macos"))] mod other` 之前）加入 `#[cfg(target_os = "macos")] mod qwen3;`，對應檔案為 `src/rune_ui/fork_dropline/qwen3.rs`；`macos` 模組透過 `super::qwen3` 取用。
- `Form` 新增欄位 `qwen3: super::qwen3::Form`（`Default`）；`rune_ui.rs` 不需修改。
- `in_use(ui)`：改為 `ui.live() && dropline::cloud_selected()`。
- `model_name`：依 `dropline::cloud()` 回傳 `dropline::NAME` 或 `qwen3::NAME`，未選用時回傳原名稱。
- `status`：依 `dropline::cloud()` 取得 `dropline::last_fallback()` 或 `qwen3::last_fallback()`，其餘邏輯不變。
- `general_row` 更名為 `general_rows(ui, p) -> Vec<CardRow>`：`!ui.live()` 時回傳空 Vec。Dropline 已設定時保留現有的「使用 Dropline 辨識」開關（不變）；Qwen3 已設定時另加「使用 Qwen3-ASR-Flash 辨識」，key 為 `fork-qwen3-switch`，圖示為 `GLOBE`，不附說明文字，切換時呼叫 `qwen3::select(!on)`。Qwen3 錯誤前綴為 `"無法切換 Qwen3-ASR-Flash："`；任一開關切換成功時，皆清除以任一前綴開頭的 `ui.error`。
- `section`：`body` 之後加上一條分隔線 `el().key("fork-providers-sep").h(p.hair).w_full().fill(p.k.c.border_weak).a11y_hidden()`（與 `picker/list.rs` 分隔線一致），再接 `super::qwen3::body(ui, p)`。Dropline 的 `form.error` 列維持在區段最末。
- `use_dropline` 與 Dropline 刪除邏輯不變（互斥於 `dropline::select` 處理）。

`src/rune_ui/fork_dropline/qwen3.rs`（僅限 macOS）：

- `pub(super) struct Form { adding, host: TextEdit, key: TextEdit, saving: Option<Outcome>, error: Option<String>, confirm_delete }`，寫法比照 Dropline 的 `Form`（`saving()`、`save_error()`）。
- `pub(super) fn body(ui: &Ui, p: Paint) -> El`：有 provider 時顯示 `provider_row`；`form.adding` 時顯示 `form_view`；其餘情況顯示 `add_row`。`form.error`（選用或刪除失敗）以紅字附於該列下方。
- `add_row`：key 為 `fork-qwen3-add`；名稱為 `qwen3::NAME`；按鈕為「新增…」（`ButtonKind::Secondary`，key `fork-qwen3-new`），點擊時 `host` 預填 `DEFAULT_HOST`。
- `form_view`：key 為 `fork-qwen3-form`；欄位列寫法比照 Dropline（標籤寬 96，`p.k.ty.small`、`p.muted()`）。「主機」為 `TextInput`，placeholder `DEFAULT_HOST`，key `fork-qwen3-host`。「API 金鑰」為 `TextInput::secure()`，placeholder `sk-…`，`on_submit` 呼叫儲存，key `fork-qwen3-key`。按鈕為「取消」（`ButtonVariant::Neutral`，key `fork-qwen3-cancel`）與「儲存」／「驗證中…」（`ButtonVariant::Contrast`，key `fork-qwen3-save`），儲存中兩者皆停用。
- `save`：比照 Dropline 的 `save`，執行緒名稱為 `hex-qwen3-save`，呼叫 `qwen3::save(&host, &key)`。成功後清空表單：`ui.fork_dropline.qwen3 = Form::default()`（不讓金鑰留在記憶體的表單中）。成功與否於下一次畫面更新時讀取 `saving` 結果判斷；成功時 `qwen3::provider()` 已有值，畫面自動切換為 `provider_row`。
- `provider_row`：key 為 `fork-qwen3-provider`，role 為 `listitem`，label 為 `qwen3::NAME`。灰字顯示「<host> · 失敗時改用 <本機模型>」；若有 `qwen3::last_fallback()` 則補上黃字，重用 `fork_dropline` 的 `fallback_line`（改為 `pub(super)` 或移至兩模組共用位置）。右側為「刪除」（`ButtonVariant::Ghost`，key `fork-qwen3-delete`）→「確定刪除？」（`ButtonKind::Danger`），以及「使用」（`ButtonVariant::Neutral`，key `fork-qwen3-use`）或藍點加「使用中」。點擊「使用」時呼叫 `qwen3::select(true)`，成功後呼叫 `picker::close(ui)`。
- `local_name`、`line`、`name` 等小函式若需共用，在 `fork_dropline.rs` 改為 `pub(super)`，不要複製。
- 所有文字皆取自第 5 節字串，不經 `desktop::i18n`（與 Dropline 區段相同，fork 介面文字固定使用台灣正體中文）。

### 4.8 upstream 掛勾

僅於 D1 選 A 時修改，位置在 `src/rune_ui/general.rs` 的 `basics`，Speech model 列的 `rows.push(icon_described_row(… "transcription" …))` 之後：

```rust
// 原本（fork 既有的 4 行）
#[cfg(target_os = "macos")]
if let Some(row) = super::fork_dropline::general_row(ui, p) {
    rows.push(row.into());
}
// 改成（2 行）
#[cfg(target_os = "macos")]
rows.extend(super::fork_dropline::general_rows(ui, p));
```

回傳多列（`CardRow`）而非包進單一 `col`，是因為 `card` 會在每兩列之間插入分隔線（`controls.rs` 的 `card`），放進 `col` 會少一條分隔線。其餘 upstream 檔案不更動（實作後經擁有者決定，另在 `src/rune_ui.rs` 的 `poll` 加入 1 行 `changed |= fork_dropline::poll(ui);` 掛勾（該檔已在 1,500 行上限，所以不加 cfg，非 macOS 的 `poll` 回傳 false），讓背景儲存結束後重繪表單並清除金鑰副本）。完成後執行 `git diff origin/stable --stat -- ':!src/fork' ':!src/rune_ui/fork_dropline*' ':!FORK.md' ':!docs'`，輸出只能出現 `src/fork.rs`、`src/rune_ui.rs` 與 `src/rune_ui/general.rs`（D1 選 B 時不含 `general.rs`）。

## 5. 介面文字

| 位置 | 文字 |
|---|---|
| 服務名稱（選擇器、General 的值、History） | `Qwen3-ASR-Flash` |
| 新增按鈕 | `新增…` |
| 欄位標籤 | `主機`、`API 金鑰` |
| 欄位 placeholder | `dashscope.aliyuncs.com`、`sk-…` |
| 按鈕 | `取消`、`儲存`、`驗證中…`、`刪除`、`確定刪除？`、`使用` |
| 狀態 | `使用中`；本機模型的 `失敗時改用`（既有） |
| 灰字 | `<host> · 失敗時改用 <本機模型>` |
| 黃字（上次失敗） | `<剛才｜N 分鐘前｜N 小時前>改用 <本機模型>：<原因>`（既有的 `fallback_line`） |
| General 開關 | `使用 Qwen3-ASR-Flash 辨識` |
| History 退回 | `<本機模型>（Qwen3-ASR-Flash 失敗後改用）` |

依擁有者的規則，標題、列與按鈕下方均不加說明文字。

## 6. 錯誤文字

### 6.1 聽寫失敗原因（`request::Failure` 的 `Display`，顯示在黃字與 General）

| Failure | 文字 | 何時 |
|---|---|---|
| `NotConfigured` | 找不到 API 金鑰 | 沒有 provider 或鑰匙圈沒有金鑰 |
| `Keychain(d)` | 讀不到鑰匙圈的金鑰：{d} | 鑰匙圈讀取錯誤 |
| `KeyRefused(s)` | 金鑰被拒（HTTP {s}） | 401、403 |
| `RateLimited` | 請求太頻繁（HTTP 429） | 429 |
| `Http(s)` | HTTP {s} | 其他狀態碼 |
| `Timeout` | 逾時 | 單次等待或總預算用完 |
| `Network(d)` | 網路錯誤：{d} | 無法連線、TLS 或讀取失敗 |
| `InvalidResponse` | 回應格式錯誤 | 非 JSON、缺少 content 或輸出用盡 |
| `TooLong` | 錄音超過上限 | 縮短長停頓後超過 298 秒、Data URI 超過 10 MiB 或伺服器回報過長 |
| `Encoding(d)` | 編碼失敗：{d} | Opus 編碼錯誤 |

### 6.2 儲存失敗（表單下的紅字）

| 情況 | 文字 |
|---|---|
| 主機不是北京區域 | 這不是北京區域的 DashScope 主機 |
| 金鑰空白或含空白 | API 金鑰不能是空的或含空白 |
| 驗證回傳 401、403 | 金鑰無效 |
| 驗證回傳其他狀態碼、逾時或網路錯誤 | 無法連線到 DashScope，請稍後再試 |
| 鑰匙圈寫入失敗 | 無法存進鑰匙圈（{status}）（既有的 `keychain::write` 文字） |
| 設定檔寫入失敗 | 無法儲存設定：{error} |
| 選用失敗（列下的紅字） | 沒有設定 Qwen3-ASR-Flash／無法儲存設定：{error} |
| General 開關失敗（窗格錯誤） | 無法切換 Qwen3-ASR-Flash：{error} |

「金鑰無效」未說明修正方式，因為該提示直接顯示在金鑰欄位下方，與 iOS 一致；若需改為「金鑰無效，請重新輸入」，請擁有者指示。

## 7. Log 與隱私

- 成功：`tracing::info!(provider = "dashscope-qwen3", finish_ms, audio_ms, chars, …)`；失敗：`tracing::warn!(provider = "dashscope-qwen3", %reason, …)`（`answer()` 既有兩行改為依服務寫入）。
- 不記錄：聽寫文字、金鑰、主機、完整 URL、DashScope 錯誤訊息與字典內容。
- 金鑰僅存在於鑰匙圈、`qwen3` 記憶體狀態與送出的 `Authorization` header；表單儲存成功後立即清空。
- 測試資料一律加上 `qa-` 前綴；測試主機使用 `ws-qa1.cn-beijing.maas.aliyuncs.com`，不寫入業務空間主機。

## 8. 設計稿

- 原檔：`docs/design/mac-qwen3-asr-flash.pen`（Pen.app，Page 1）。左欄淺色、右欄深色，共 14 個 frame：`Picker · Qwen3 未新增`、`Picker · Qwen3 表單`、`Picker · Qwen3 金鑰無效`、`Picker · Qwen3 使用中`、`Picker · Qwen3 上次失敗`、`General · Qwen3 使用中`、`General · Qwen3 上次失敗`，各有 `· light` 與 `· dark`。
- 匯出圖檔：`docs/design/mac-qwen3-asr-flash/`，檔名如 `picker-qwen3-in-use-dark.png`（2 倍）。
- 顏色取自 `rune-theme-opencode` 的 token（由 goldens 取樣並與 `theme.json` 核對）；字型以 Inter 與 Noto Sans TC 替代（App 實際使用 Inter 與系統 PingFang TC）。實作一律採用既有元件（`button`、`Button`、`TextInput`、`status_dot`、`icon_toggle_row`、`group_label`）與 `p.*` 顏色，不照抄設計稿數值；設計稿中的開關顏色與欄位外框僅為示意，以既有元件為準。
- 本機模型列的文字與檔案大小僅供示意，不在修改範圍內。

## 9. 單元測試

指令列於第 10 節。測試資料均加 `qa-` 前綴。

`src/fork/qwen3/request.rs`：

1. `hosts_are_normalized_and_only_beijing_is_accepted`：`" HTTPS://WS-QA1.cn-beijing.maas.aliyuncs.com/x "` → `ws-qa1.cn-beijing.maas.aliyuncs.com`；接受 `dashscope.aliyuncs.com` 與 `ws-qa1.cn-beijing.maas.aliyuncs.com`；拒絕 `dashscope-intl.aliyuncs.com`、`ws-qa1.cn-hangzhou.maas.aliyuncs.com`、`.cn-beijing.maas.aliyuncs.com`、`qa.example.com`、`ws_qa.cn-beijing.maas.aliyuncs.com`。
2. `terms_join_whole_words_up_to_three_thousand_characters`：`["qa-甲", " ", "Dropline"]` → `"qa-甲, Dropline"`；空清單 → `None`；總長超過 3,000 字元的詞串只保留上限內的前段，且最後一個詞維持完整。
3. `the_body_carries_the_words_and_the_audio`：解析 JSON：`model`、`stream == false`、`asr_options == {"enable_itn": true}`（不含 `language`）、`messages[0]` 為 `system` 且 `content == [{"type":"text","text":…}]`、`messages[1].content[0].input_audio.data` 以 `data:audio/ogg;base64,` 開頭，base64 解碼後等於原始 bytes（測試內自寫解碼器，或比對已知向量）。
4. `the_body_leaves_out_the_system_message_without_words`。
5. `a_data_uri_over_ten_mebibytes_is_too_long`：約 7.9 MB 的 bytes → `TooLong`；10 KB → `Ok`。
6. `base64_matches_known_vectors`：`""`、`"f"` → `"Zg=="`、`"fo"` → `"Zm8="`、`"foo"` → `"Zm9v"`、`"foobar"` → `"Zm9vYmFy"`。
7. `the_timeout_grows_with_the_audio`：0 → 10 s；30,000 → 11 s；900,000 → 40 s。
8. `answers_are_trimmed_and_traditional`：`{"choices":[{"message":{"content":"  软件 Dropline \n"},"finish_reason":"stop"}],"usage":{"completion_tokens":5}}` → `軟件 Dropline`。
9. `a_reply_that_used_up_the_output_is_invalid`：`finish_reason: "length"`、`completion_tokens: 4095`、缺少 `content` 或非 JSON，皆回傳 `InvalidResponse`。
10. `statuses_map_to_failures`：涵蓋第 4.3 節表格每一列，包含 `{"code":"AUDIO_DURATION_TOO_LONG"}`、`{"error":{"code":"InvalidFile.AudioLengthError"}}`、`{"message":"The audio is too long"}`、其他 400、401、403、429 與 500。
11. `an_echo_of_the_words_is_no_speech`：字典 `"qa-甲, qa-乙, qa-丙, iPhone, iPad"`：`"qa-甲，qa-乙"` → `Ok("")`；`"iPhone, iPad"` → 原文；`"qa-乙、qa-丙、iPhone"` → `Ok("")`；`"qa-甲"` → 原文；無字典時一律回傳原文。
12. 使用假的 `Transport`（比照 `client.rs` 測試的 `Script` 自寫一份，記錄 method、url、bearer、content type 與 timeout）：
    - `a_dictation_posts_once_to_the_saved_host`：200 → 文字；僅送出 1 次；URL `https://ws-qa1.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions`；POST；bearer `sk-qa-key`；`application/json`；timeout 等於 `timeout(ogg_bytes)`。
    - `a_gateway_error_or_network_failure_is_sent_once_more`：502 再 200 → 文字，送出 2 次；`Network` 再 200 → 送出 2 次。
    - `refusals_timeouts_and_rate_limits_are_not_resent`：401、429、`client::Failure::Timeout` 各只送出 1 次，結果分別為 `KeyRefused(401)`、`RateLimited`、`Timeout`。
    - `no_retry_with_less_than_five_seconds_left`：deadline 為現在加 4 秒，502 → `Http(502)`，送出 1 次。
    - `a_past_deadline_sends_nothing`：deadline 已過 → `Timeout`，送出 0 次。
13. `the_key_check_reads_the_models_list`：URL 為 `/compatible-mode/v1/models`、GET；200 → `Ok`；401、403 → 「金鑰無效」；500 與網路錯誤 → 「無法連線到 DashScope，請稍後再試」。
14. `failure_reasons_read_as_settings_shows_them`：驗證第 6.1 節每一列文字。

`src/fork/qwen3.rs`：

15. `saving_checks_the_host_and_the_key_before_the_network`：非北京主機、空白金鑰與含空白金鑰均在送出任何網路請求前回傳第 6.2 節對應文字（`save` 第 1、2 步位於 `check_key` 之前，因此測試不連網）。
16. `tests_never_read_the_saved_selection`：比照 `dropline` 同名測試。

`src/fork/dropline.rs`（新增，既有測試不改）：

17. `a_qwen3_answer_never_runs_the_local_model`：比照 `a_dropline_answer_never_runs_the_local_model`，job 的 `cloud` 為 `Cloud::Qwen3`，`history_model(submitted) == Some("Qwen3-ASR-Flash")`。
18. `a_qwen3_failure_runs_the_local_model_once`：比照 `a_dropline_failure_runs_the_local_model_once`，失敗為 `client::Failure::Qwen3("逾時".into())`；退回原因為「逾時」；`history_model == Some(format!("{model}（Qwen3-ASR-Flash 失敗後改用）"))`。
19. `the_selected_cloud_takes_the_clip`：兩者均未選 → `job()` 為 `None`；`qwen3::select_for_test(true)` → `job().cloud == Cloud::Qwen3`；再設 `dropline::select_for_test(true)` → `Cloud::Dropline`。測試結束前將兩者重設為 false。

`src/fork/dropline/live.rs`：

20. `while_qwen3_is_selected_the_capture_opens_no_local_stream`：比照既有測試，改用 `crate::fork::qwen3::select_for_test(true)`。

互斥邏輯（4.5）會寫入資料夾內的檔案，不寫單元測試，改由第 10.4 節 QA 驗證。

**live 測試**（`request.rs`，`#[test] #[ignore]`，名稱以 `live_qwen3_` 開頭）：缺少 `DASHSCOPE_API_KEY` 時直接 return 並印出一行 skip。讀取 `DASHSCOPE_API_KEY`、`DASHSCOPE_HOST`（預設 `dashscope.aliyuncs.com`）與 `QWEN3_LIVE_WAV`（16 kHz 單聲道 16-bit WAV，以 `hound` 讀取）。輸出僅印出文字長度、耗時與狀態，不印出金鑰與 DashScope 訊息。

- `live_qwen3_transcribes_a_recording`：`shorten_pauses` → `ogg_opus` → `body` → `recognize(&client::Http, …)`，結果非空，且包含 `QWEN3_LIVE_EXPECT`（預設「測試」）。
- `live_qwen3_accepts_the_key_and_refuses_a_fake_one`：`check_key` 使用真金鑰 → `Ok`；使用 `sk-qa-invalid` → 「金鑰無效」。
- `live_qwen3_reads_the_words_from_the_system_message`：同一段錄音帶入字典 `["qa-珺珺", "Dropline"]`，回應為 200 且非 `InvalidResponse`（確認伺服器接受 `content` 陣列格式）。

## 10. 驗證

### 10.1 環境

- 建置與 GUI 均於 macOS 開發機執行，使用各自 worktree 的 `CARGO_TARGET_DIR`，設定 `RUSTUP_TOOLCHAIN=1.99.0`，且 `PATH` 需含 `/opt/homebrew/bin`。單元測試與 live 測試也可在另一台 Mac 執行（使用使用者層級的 `~/.cargo`）。
- 不動已安裝的 App、執行中的 Hex、`~/.hex-fork/` 與任何實機。

### 10.2 指令

```sh
export RUSTUP_TOOLCHAIN=1.99.0
scripts/check fork::qwen3
scripts/check fork::dropline
scripts/check rune_ui
scripts/check                      # fmt、clippy、code-shape、全部 nextest；讀完整輸出
python3 scripts/code-shape.py --check
git diff origin/stable --stat
git diff origin/stable --stat -- ':!src/fork' ':!src/rune_ui/fork_dropline*' ':!FORK.md' ':!docs'
```

輸出只能列出 `src/fork.rs`（fork 檔）、`src/rune_ui.rs` 與 `src/rune_ui/general.rs`（D1 選 A）；D1 選 B 時不含 `general.rs`。

### 10.3 Live 測試（金鑰由測試者提供）

```sh
mkdir -p <scratch>
say -v Meijia "這是 Qwen 的測試錄音，今天天氣很好。" -o <scratch>/qa-qwen3.aiff
afconvert -f WAVE -d LEI16@16000 -c 1 <scratch>/qa-qwen3.aiff <scratch>/qa-qwen3-zh.wav
# 金鑰只放在環境變數，不寫進檔案、指令記錄或回報
# 有 cargo-nextest 時：
QWEN3_LIVE_WAV=<scratch>/qa-qwen3-zh.wav \
  scripts/check --run-ignored only live_qwen3
# 沒有時：
QWEN3_LIVE_WAV=<scratch>/qa-qwen3-zh.wav \
  cargo test --locked --bin hex live_qwen3 -- --ignored --nocapture
```

`DASHSCOPE_API_KEY` 與 `DASHSCOPE_HOST` 由測試者注入環境變數，指令中不展開。公用主機與北京業務空間主機各執行一次；PR 只記錄「公用主機」「業務空間主機」與結果，不寫入主機名稱。

### 10.4 GUI QA（macOS 開發機的 Hex Test，獨立 QA）

以 `HEX_TEST_BUILD=1` 建置 Hex Test，直接執行 `Hex Test.app/Contents/MacOS/hex`，設定 `HEX_APPLICATION_SUPPORT_DIR=<scratch>/qa-data`（CLI 亦帶入同一變數）。Hex Test 先選用並下載一個本機模型（退回本機測試用）。截圖與 `docs/design/mac-qwen3-asr-flash/` 圖檔對照，淺色與深色皆截。

1. 未新增：在選擇器 › All speech models 捲動到底部，確認顯示「Qwen3-ASR-Flash」與「新增…」。
2. 表單：主機預填 `dashscope.aliyuncs.com`，金鑰欄位為遮蔽輸入。
3. 主機錯誤：主機填入 `dashscope-intl.aliyuncs.com` → 顯示「這不是北京區域的 DashScope 主機」。
4. 金鑰無效：金鑰填入 `sk-qa-invalid` → 顯示「金鑰無效」，`<qa-data>/fork/dashscope-qwen3.json` 不存在，且 `security find-generic-password -s anomaly.hex.fork.dashscope -a <qa-data>`（不加 `-w`）查無項目。
5. 已儲存：以真金鑰儲存。先將金鑰從環境變數複製到剪貼簿再貼上（`printf %s "$DASHSCOPE_API_KEY" | pbcopy`，於金鑰欄位按 ⌘V，儲存後執行 `pbcopy < /dev/null`），不要用打字工具輸入，避免金鑰留在工具紀錄中。完成後確認 `dashscope-qwen3.json` 內容為 `{"host":"dashscope.aliyuncs.com","selected":false}`，且鑰匙圈已有該項目（不加 `-w`）。
6. 使用中：點擊「使用」→ 選擇器關閉；General 的 Speech model 顯示「Qwen3-ASR-Flash」與「失敗時改用 <本機模型>」；本機模型列顯示「失敗時改用」。
7. 切換：關閉 General 的「使用 Qwen3-ASR-Flash 辨識」→ 回到本機模型；重新開啟 → 恢復使用中；在選擇器改選本機模型 → Qwen3 取消選用（`selected:false`）。由於 QA 資料夾沒有 Dropline token，無法新增 Dropline，Dropline 與 Qwen3 互斥切換由擁有者在正式版確認（第 15 節）。
8. 聽寫成功：以 `HEX_AUDIO_FIXTURE=<qa-qwen3-zh.wav>` 啟動 Hex Test，執行 `hex dictation start --print`，待錄音播放完畢後執行 `hex dictation stop --print` → 印出 Qwen3 文字，且錄音期間畫面無即時文字。接著以不加 `--print` 的 start/stop 對 TextEdit 聽寫一次 → History 的 Speech model 顯示「Qwen3-ASR-Flash」。
9. 上次失敗：以 `say` 產生 300 秒以上、無停頓的國語 WAV 作為 fixture 聽寫一次 → 不送出請求、退回本機；選擇器與 General 均出現黃字「剛才改用 <本機模型>：錄音超過上限」；History 顯示「<本機模型>（Qwen3-ASR-Flash 失敗後改用）」。
10. 刪除：點擊「刪除」→「確定刪除？」→ 回到未新增狀態；JSON 與鑰匙圈項目均已移除；若刪除時正在使用，General 切回本機模型名稱。

QA 結束後停止自己的 Hex Test，刪除該 worktree 的 `target`，保留 QA 資料夾並寫入回報。

### 10.5 Goldens

Qwen3 的畫面僅在 `ui.live()` 為 true 時繪製，scene 與測試不繪製，因此 golden 不會改變。由雲端 Linux subagent 執行 `cargo test --locked --bin hex rune_ui`（不加 `HEX_UPDATE_GOLDENS`），確認全數通過且無 golden 差異。只要有任何 golden 變更，即停下交回，因為這表示 fork 畫面漏進 scene。

## 11. FORK.md

- 上方表格：將 `src/rune_ui/general.rs` 的 `basics` 列改寫掛勾內容（`rows.extend(super::fork_dropline::general_rows(ui, p));`，2 行），用途改為「General 每個已設定雲端服務的開關（使用 Dropline 辨識、使用 Qwen3-ASR-Flash 辨識）」。表格前段落將「Qwen3-ASR-Flash（見 "Qwen3-ASR-Flash (DashScope)"）」加入掛勾所屬功能清單，並註明其沿用 Dropline 掛勾。其餘列不變（掛勾位置未改）。
- 「Fork-only files」加入：`src/fork/qwen3.rs`、`src/fork/qwen3/`、`src/rune_ui/fork_dropline/qwen3.rs`、`docs/design/mac-qwen3-asr-flash.pen` 與 `docs/design/mac-qwen3-asr-flash/`。
- 新增「Qwen3-ASR-Flash (DashScope)」一節（English，寫法比照 Dropline 一節）：說明功能、請求格式、上限與重試、互斥邏輯、儲存位置（`fork/dashscope-qwen3.json`、鑰匙圈 service `anomaly.hex.fork.dashscope`、account 為資料夾路徑）、History 名稱，以及與 iOS 的差異（第 2.1 節）。
- 「Dropline private API › Mac」一節補上一句：`fork::dropline` 的 `job`／`wait` 同時是 Qwen3-ASR-Flash 的分流點，live text 與「失敗時改用」皆以是否選用任一雲端服務為準。

## 12. 驗收標準

1. 第 3 節 12 項行為全數成立，第 10.4 節 10 項 QA 均有截圖或指令輸出。
2. 第 9 節 20 個單元測試與 3 個 live 測試全數通過；`scripts/check` 全部通過。
3. 選用 Qwen3-ASR-Flash 時，單次聽寫只送出一個 HTTPS 請求（重試時兩個），錄音期間無任何請求、無本機串流、無即時文字。
4. 失敗、逾時或錄音過長時，插入本機模型對同一段錄音的轉寫文字並顯示原因；空字串與 echo 不插入也不退回；取消聽寫不送出請求。
5. Dropline 的行為與既有測試維持不變；選用 Qwen3 時會議維持使用本機模型。
6. upstream 檔案改動僅限第 4.8 節的 `src/rune_ui/general.rs`（D1 選 A）與 `src/rune_ui.rs` 的 `poll` 1 行。
7. log、測試輸出、PR 與回報中不含金鑰、業務空間主機名稱、DashScope 錯誤訊息與聽寫文字。
8. golden 未變更。
9. FORK.md 已依第 11 節更新。

## 13. 實作者要停下交回的情況

- 同一測試或問題連續修正 2 次仍失敗。
- 遇到計畫未涵蓋的設計決定，或程式碼與計畫描述的位置、名稱不符。
- 需要修改第 4.1 節「不改」清單內的檔案，或 upstream 改動超出第 4.8 節與 `src/rune_ui.rs` `poll` 掛勾的範圍。
- live 測試顯示業務空間主機不接受 `/compatible-mode/v1/models` 或 `/compatible-mode/v1/chat/completions`。
- 任何 golden 發生變更。

## 14. 需要擁有者決定

各項先依「推薦」實作。

### D1. General 的開關

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 每個已設定的雲端服務各設一個開關（「使用 Dropline 辨識」「使用 Qwen3-ASR-Flash 辨識」），開啟其中一個會關閉另一個 | 與 Dropline 一致；在 General 即可切換，不需開啟選擇器 | upstream 的 `general.rs` 需修改既有的 fork 掛勾（4 行改為 2 行） |
| B. 只保留 Dropline 開關，Qwen3 僅能在選擇器切換 | upstream 0 行改動 | Qwen3 與 Dropline 的切換方式不一致 |

推薦 A。擁有者已決定「比照 Dropline」，A 是唯一能讓兩者操作一致的做法；修改對象為 fork 既有掛勾，不會增加 upstream merge 的衝突位置。

改選 B 時：略過第 4.8 節；`general_row` 維持原名與原行為；設計稿的 General frame 移除「使用 Qwen3-ASR-Flash 辨識」一列並重新匯出；FORK.md 不改 `general.rs` 一列。

### D2. 語言

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 一律自動，不帶 `asr_options.language` | 不增加設定項目；Hex 語言設定目前為 `auto` | 粵語或英文時無法強制指定 |
| B. Qwen3 列新增語言選單（自動、國語、粵語、英文），與 iOS 相同 | 可強制指定語言 | 多一個控制項與一個設定欄位，且需補繪設計稿 |

推薦 A。

改選 B 時：停下交回，因需補繪設計稿與新增設定欄位。

### D3. 一次聽寫最多等多久

| 選項 | 優點 | 缺點 |
|---|---|---|
| A. 25 秒（與 iOS App 相同） | 3 分鐘以上的錄音也來得及（iOS 實測 189 秒錄音的 API 耗時 7.3 秒） | 網路卡住時，最多多等 25 秒才改用本機 |
| B. 10 秒（與 Mac Dropline 相同） | 卡住時較快改用本機 | 長錄音容易逾時退回 |

推薦 A。

改選 B 時：將 `DICTATE_BUDGET` 改為 10 秒；第 9 節不受影響。

## 15. 未驗證的事

| 項目 | 狀態 | 如何確認 |
|---|---|---|
| 業務空間主機接受 `/compatible-mode/v1/models` 驗證金鑰 | iOS #53 起採用同一驗證方式；Mac 尚未測試 | 第 10.3 節 live 測試 |
| Mac 的 Opus 編碼送交 Qwen3 的結果與 iOS 相同 | 兩邊皆為 24 kbit/s Ogg Opus，Mac 使用 macOS 編碼器 | 第 10.3 節 live 測試 |
| 正式版的 Dropline 與 Qwen3 互斥切換 | QA 資料夾沒有 Dropline token，無法新增 Dropline | 由擁有者於正式版確認：選擇器點擊 Qwen3 的「使用」後，Dropline 顯示「使用」；General 的兩個開關只會有一個開啟 |
| 改名為 Hex Fork 後的鑰匙圈存取 | 新 bundle ID 首次讀取舊 App 建立的項目時，macOS 可能詢問一次（Dropline 項目亦同） | 於改名該 thread 驗證 |
| 準確度、延遲與本機 Qwen3-ASR 的比較 | 尚未實測 | 由擁有者使用後回報 |
