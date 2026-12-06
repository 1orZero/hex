# Hex Mac：Qwen 設定與 iOS 一致

2026-12-06，DER-434，規劃。範圍為 `stable` 的 Mac App，基準為 `072da9921`（v3.6.1 加上 fork PR，含 #66 的 Qwen-Audio 3.1）。設計稿為 `docs/design/mac-qwen-settings.pen`，匯出圖檔位於 `docs/design/mac-qwen-settings/`。

這份計畫寫給負責實作的 agent。第 0 節的決定已定案，依此實作。遇到計畫未涵蓋的設計決定，或同一個問題連續修正 2 次仍失敗時，停下並交回撰寫計畫的模型，不要自行猜測。

## 0. 已定案

Derek 於 2026-12-06 21:38 表示不必等他核准設計，各項採用推薦選項。下表一併附上未採用的選項與取捨。

| # | 決定 | 未採用的選項與取捨 |
|---|---|---|
| Q1 | 設定放在模型選擇器的 Qwen 區塊：服務列新增「設定」按鈕，按下後在三個模型列下方展開設定面板 | 放在 General「使用 Qwen 辨識」下方：不必開啟選擇器，但 General 會多出 6 列，且 Dropline 的設定也在選擇器中；另開設定視窗：空間最大，但須新增視窗與路由 |
| Q2 | 「過濾語氣詞並潤色」只在目前的 Qwen 模型為串流時顯示，與 iOS 相同 | 一律顯示並在標籤加上「（串流）」：選取其他模型時也能預先設定，但會多出一段說明文字 |
| Q3 | 語言選項與 iOS 相同：自動、國語、粵語、英文；採用分段控制項 | 下拉式選單：與 iOS 外觀相同，但選擇器的 `section` 未傳入選單層，須修改 upstream 的 `picker.rs` |
| Q4 | 主機可在面板中修改，按 Enter 或「儲存」後以已存金鑰重新驗證 | 維持現況（刪除後重新新增）：程式改動最少，但與 iOS 不一致，更換主機時須重新輸入金鑰 |
| Q5 | 預編譯熱詞 ID 只去除前後空白，不檢查格式，與 iOS 相同 | 以 `^vocab-[A-Za-z0-9-]+$` 檢查：能提早攔下打錯的 ID，但 DashScope 未公開格式保證，可能誤擋合法 ID |
| Q6 | 超級熱詞與預編譯熱詞 ID 每次輸入都立即存檔 | 按 Enter 或收起面板時才存檔：寫檔次數較少，但關閉選擇器時會遺失輸入內容 |

不在本次範圍內：iOS、會議、Annotate、`/transcriptions`、`/streams`、Dropline、修改金鑰（仍須刪除後重新新增），以及 upstream 的 `desktop::i18n`。介面文字固定使用台灣正體中文，與 #60、#66 相同。

## 1. 結論

- Mac 補上 iOS 已有的 5 個設定：語言、過濾語氣詞並潤色、超級熱詞、預編譯熱詞 ID 與主機，並加上唯讀的「字典 N 個詞」。三個 Qwen 模型共用同一組設定，與 iOS 相同。
- 各設定帶入請求的方式比照 iOS（見第 3 節）。串流與非即時模型使用 `parameters`，Qwen3-ASR-Flash 使用 `asr_options` 與 system message。
- 設定儲存於既有的 `fork/dashscope-qwen3.json`，新增 4 個欄位，全部加上 `#[serde(default)]`。舊檔可照常讀取，舊版 App 讀取新檔時會忽略新欄位。
- 不修改任何 upstream 檔案。新程式放在兩個新檔案：`src/fork/qwen3/settings.rs` 與 `src/rune_ui/fork_dropline/qwen3_settings.rs`。
- 面板只在 `ui.live()` 時繪製，scene 與測試中不繪製，goldens 維持不變。

## 2. iOS 參考

來源皆位於 `ios-stable`：`ios/HEXMobile/Fork/ForkDashScopePage.swift`（頁面）、`ios/HEXShared/Fork/ForkDashScopeSettings.swift`（儲存與解析）、`ForkDashScopeVocabulary.swift`（詞表與權重）、`ForkDashScopeRequests.swift`（串流）、`ForkDashScopeBatch.swift`（非即時）與 `ForkDashScopeQwen3.swift`（Qwen3-ASR-Flash）。

| iOS | 值 | 預設 |
|---|---|---|
| `ForkDashScopeLanguage` | `auto` 自動、`zh` 國語、`yue` 粵語、`en` 英文；`streamHint` 只有 `zh` 與 `en` 有值 | `auto` |
| `disfluencyRemoval` | Bool，頁面只在模型為串流時顯示 | `false` |
| `superWordsText` | 原文字串；以 `,`、`，`、`、` 或換行分隔，去除空白、忽略大小寫去重，並依序保留前 50 個 | 空字串 |
| `vocabularyID` | 讀取時去除前後空白 | 空字串 |
| `host` | 北京區域主機，修改時以金鑰重新驗證 | `dashscope.aliyuncs.com` |
| 字典 | 超級熱詞與詞表合併去重後的數量 | — |

## 3. 每個設定對各模型的行為

「詞表」指 `crate::dictation::vocabulary::terms()`（目前已送出的 Hex 字典）。「合併詞表」指超級熱詞在前、詞表在後，並以小寫去重。

| 設定 | 串流 `qwen-audio-3.1-asr-flash-message` | 非即時 `qwen-audio-3.1-asr-flash` | Qwen3-ASR-Flash |
|---|---|---|---|
| 語言 | `parameters.language_hints: ["zh"]` 或 `["en"]`；自動與粵語不送 | 同串流 | `asr_options.language`：`"zh"`、`"yue"`、`"en"`；自動不送 |
| 過濾語氣詞並潤色 | `parameters.disfluency_removal_enabled` 等於設定值 | 不送 | 不送 |
| 超級熱詞 | 將合併詞表帶入 `parameters.vocabulary`，超級熱詞權重為 50，其餘為 5 | 同串流 | 將合併詞表帶入 system message（`request::terms`，超級熱詞排在最前面） |
| 預編譯熱詞 ID | 非空時送出 `parameters.vocabulary_id`，`vocabulary` 照常送出 | 同串流 | 不送（模型不支援） |
| 主機 | 三個模型共用 | 共用 | 共用 |

串流失敗後的整段重送（`live::resend`，`format: "opus"`）沿用同一組參數。設定在每個 session 開啟時讀取一次；錄音中修改設定，下一次聽寫才會生效。

## 4. 儲存

檔案：`<Application Support>/hex/fork/dashscope-qwen3.json`（`store.rs`），金鑰仍儲存在鑰匙圈。

`Saved` 新增以下欄位，全部置於既有欄位之後：

```rust
#[serde(default)]
language: Option<String>,        // "zh" | "yue" | "en"；None 或 "auto" 表示自動
#[serde(default)]
disfluency_removal: bool,
#[serde(default)]
super_words: String,             // 使用者輸入的原文
#[serde(default)]
vocabulary_id: String,           // 使用者輸入的原文
```

- 讀取：缺少欄位時使用預設值；無法辨識 `language` 時視為自動，並記錄 `tracing::warn!(id, "unknown Qwen language in the settings file; using auto")`。
- 寫入：一律寫出 4 個欄位；`language` 為自動時寫入 `None`（JSON 的 `null`）。
- 刪除服務（`delete`）時移除整個檔案，設定一併清除，與 iOS 的 `clear()` 相同。
- 相容性：未使用 `deny_unknown_fields`，舊版 App 讀取新檔時會忽略新欄位；舊版 App 存檔時會遺失新欄位，這點可以接受。

## 5. 程式改動

### 5.1 新檔 `src/fork/qwen3/settings.rs`

在 `src/fork/qwen3.rs` 加入 `mod settings;` 與 `pub use settings::{Language, Settings, word_count};`。

```rust
//! Qwen's recognition settings, shared by its three models: the language,
//! filler removal (the streaming model only), the super words, and a
//! precompiled vocabulary ID. Saved with the service (`store`).

pub const MAX_SUPER_WORDS: usize = 50;
pub(super) const SUPER_WEIGHT: u64 = 50;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Language { #[default] Auto, Zh, Yue, En }

impl Language {
    pub const ALL: [Language; 4] = [Self::Auto, Self::Zh, Self::Yue, Self::En];
    pub fn title(self) -> &'static str   // "自動" "國語" "粵語" "英文"
    pub(super) fn id(self) -> Option<&'static str>          // None, "zh", "yue", "en"
    pub(super) fn from_id(id: &str) -> Option<Self>         // "auto" → Auto
    pub(super) fn stream_hint(self) -> Option<&'static str> // Zh → "zh", En → "en", else None
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Settings {
    pub language: Language,
    pub disfluency_removal: bool,
    pub super_words: String,
    pub vocabulary_id: String,
}

impl Settings {
    /// Split on , ， 、 and newlines; trimmed; case-insensitive duplicates
    /// dropped; the first MAX_SUPER_WORDS in order.
    pub fn super_words(&self) -> Vec<String>
    /// The trimmed ID, or None when blank.
    pub(super) fn vocabulary_id(&self) -> Option<&str>
}

/// The super words first, then `vocabulary`; trimmed, blank and
/// case-insensitive duplicates dropped.
pub(super) fn words(settings: &Settings, vocabulary: &[String]) -> Vec<String>

/// How many words DashScope gets, for the panel's 字典 row.
pub fn word_count(settings: &Settings, vocabulary: &[String]) -> usize
```

### 5.2 `src/fork/qwen3.rs`

- `Provider` 新增 `pub settings: Settings`（仍 derive `Clone, Debug, PartialEq, Eq`）。
- `save(host, key)` 建立 `Provider` 時保留既有設定：`map_or((false, Model::Qwen3, Settings::default()), |p| (p.selected, p.model, p.settings.clone()))`。
- 將「這不是北京區域的 DashScope 主機」抽成 `const HOST_ERROR: &str`，供 `save` 與新函式共用。
- 新增：

```rust
/// `text` as a bare host, as the service saves it (the panel compares it with the saved host).
pub fn normalized_host(text: &str) -> String

/// The saved settings, or the defaults without a service.
pub fn settings() -> Settings

/// Saves `settings` with the service; "沒有設定 Qwen" without one.
pub fn set_settings(settings: Settings) -> Result<(), String>
// 用 save_provider(Provider { settings, ..provider })

/// Moves the service to `host` once the saved key works there. Runs off the
/// UI thread (it reads DashScope's models list).
pub fn update_host(host: &str) -> Result<(), String>
// 1. normalized_host；不是北京區域 → Err(HOST_ERROR)
// 2. 與已存主機相同 → Ok(())
// 3. credentials() 取金鑰（錯誤以 Failure 的 to_string() 回傳）
// 4. request::check_key(&client::Http, &host, &key)?
// 5. save_provider(Provider { host, ..provider })；清掉 state.fallback
```

- `transcribe_qwen3`：`let settings = settings(); let words = settings::words(&settings, vocabulary); let terms = request::terms(&words); let body = request::body(&ogg, terms.as_deref(), settings.language.id())?;`。其餘不變（`recognize` 的 echo 判斷仍使用同一個 `terms`）。

### 5.3 `src/fork/qwen3/store.rs`

依第 4 節新增欄位；`parse` 填入 `settings`，`save` 寫出 `provider.settings`。

### 5.4 請求

- `src/fork/qwen3/request.rs`
  - 新增 `pub(super) fn weighted_hotwords(words: &[String], super_words: &[String]) -> Option<Map<String, Value>>`：規則與 `hotwords` 相同（去除空白、略過超過 64 字的詞、最多 2,000 個、小寫去重），屬於 `super_words`（以小寫比對）的詞權重為 `SUPER_WEIGHT`，其餘為 `HOTWORD_WEIGHT`。`hotwords(vocabulary)` 改為呼叫 `weighted_hotwords(vocabulary, &[])`，既有測試維持不變。
  - `body(ogg, terms)` 改為 `body(ogg, terms, language: Option<&str>)`：`asr_options` 為 `{"enable_itn": true}`，`language` 有值時加入 `"language"`。既有呼叫處與測試補上 `None`，斷言維持不變。
- `src/fork/qwen3/stream.rs`：`run_task(task_id, format, hotwords, settings: &Settings)`。將 `disfluency_removal_enabled` 改為 `settings.disfluency_removal`；`settings.vocabulary_id()` 有值時加入 `vocabulary_id`；`settings.language.stream_hint()` 有值時加入 `language_hints: [hint]`。既有測試補上 `&Settings::default()`，斷言維持不變。
- `src/fork/qwen3/live.rs` 的 `open`：在 closure 內（run 的執行緒）讀取 `super::settings()`，以 `settings::words(&settings, &vocabulary)` 與 `settings.super_words()` 計算 `weighted_hotwords`，再呼叫 `run_task(..., &settings)`。測試用的 `OPEN_FOR_TEST` 維持不變。
- `src/fork/qwen3/batch.rs`：`body(ogg, hotwords, settings: &Settings)` 加入 `vocabulary_id` 與 `language_hints`（規則同串流，不送出 `disfluency_removal_enabled`）。`transcribe` 與 `send_clip` 讀取 `super::settings()`，並改用 `weighted_hotwords`。

### 5.5 介面

- `src/rune_ui/fork_dropline.rs`：在 `mod qwen3;` 下一行加入 `mod qwen3_settings;`（fork 檔案）。
- `src/rune_ui/fork_dropline/qwen3.rs`：
  - `Form` 新增 `settings: Option<super::qwen3_settings::Panel>`；`None` 表示收合。
  - `provider_row` 的 `actions` 在「刪除」左側加入「設定」按鈕（見第 6 節）。
  - `provider_row` 在三個模型列之後，當 `form.settings` 為 `Some` 時加入 `super::qwen3_settings::view(ui, p, provider)`。
  - `Form::finish_save` 同時呼叫 `Panel::finish_host`（見第 6 節），讓 `fork_dropline::poll` 能重繪主機驗證結果。
- 新檔案 `src/rune_ui/fork_dropline/qwen3_settings.rs`：

```rust
//! Qwen's settings panel in the picker (macOS): the language, filler
//! removal for the streaming model, the super words, a precompiled
//! vocabulary ID, and the host, as on the iPhone.

#[derive(Default)]
pub(super) struct Panel {
    super_words: TextEdit,
    vocabulary_id: TextEdit,
    host: TextEdit,
    /// The host check running off the UI thread, then its outcome.
    checking: Option<Outcome>,
    host_error: Option<String>,
    word_count: usize,
}

impl Panel {
    pub(super) fn open(provider: &Provider) -> Self  // 從 provider.settings 與 host 填入；word_count 用 vocabulary::terms()
    pub(super) fn finish_host(&mut self) -> bool      // 照 Form::finish_save 的寫法：成功時 host 換成已存的主機並清錯誤；失敗時 host_error = Some(錯誤)
}

pub(super) fn view(ui: &Ui, p: Paint, provider: &Provider) -> El
```

## 6. 介面規格

對照設計稿 `Picker · Qwen 設定收合`、`Picker · Qwen 設定展開 · 串流` 與 `Picker · Qwen 設定展開 · Qwen3-ASR-Flash`（淺色與深色）。

服務列：

- 「設定」：`Button::new(if open { "收起" } else { "設定" }).variant(ButtonVariant::Neutral).build_small_push(p.k)`，key 為 `fork-qwen-settings`，置於 `actions` 第一位。按下時切換 `form.settings`：開啟時設為 `Panel::open(&provider)`，收起時設為 `None`，同時設定 `confirm_delete = false`。
- `use_model` 與 `delete` 既有的 `Form::default()` 會一併收起面板，不須另外處理。

面板（`view`）：

- 外層 `col().key("fork-qwen-settings-panel").pl(16.0).pt(8.0).pb(4.0).gap(6.0)`。
- 內層 `col().key("rows").radius(8.0).border(p.hair, p.k.c.border_weak)`；每列為 `row().px(12.0).py(8.0).gap(12.0).center_y()`，除最後一列外都加上底線（`border_sides([0, 0, p.hair, 0], p.k.c.border_weak)`，或與 `fork-providers-sep` 相同的分隔元素）。
- 每列左側為標籤：`text(label).font(p.k.ty.ui).color(p.muted()).w(120.0)`；右側控制項套用 `grow(1.0).shrink()`（分段控制項與數字不套用 grow）。

| 列 | key | 控制項 | 行為 |
|---|---|---|---|
| 語言 | `fork-qwen-language` | `controls::segmented(p, key, &["自動","國語","粵語","英文"], index, pick)` | 選取後立即呼叫 `set_settings`；失敗時寫入 `form.error` |
| 過濾語氣詞並潤色 | `fork-qwen-filler` | 以 `controls::pressable_row` 包覆整列，右側放 `controls::row_switch(p, on)` | 只在 `provider.model == Model::Stream` 時顯示；按下後立即呼叫 `set_settings` |
| 字典 | `fork-qwen-word-count` | `text(format!("{} 個詞", panel.word_count)).color(p.muted())` | 唯讀 |
| 超級熱詞 | `fork-qwen-super-words` | `TextInput`，placeholder「逗號分隔，最多 50 個」 | `on_change` 時呼叫 `set_settings`（儲存原文）並重新計算 `word_count` |
| 預編譯熱詞 ID | `fork-qwen-vocabulary-id` | `TextInput`，placeholder「vocab-…」 | `on_change` 時呼叫 `set_settings`（儲存原文） |
| 主機 | `fork-qwen-host` | `TextInput`，placeholder `DEFAULT_HOST` | 正規化後若與已存主機不同，右側顯示 `Button::new(if checking { "驗證中…" } else { "儲存" })`（Neutral、small push、key 為 `fork-qwen-host-save`，驗證中 disabled）；Enter 與按鈕都在背景執行緒呼叫 `update_host`，執行緒名稱為 `hex-qwen-host`，寫法比照 `qwen3.rs` 的 `save` |

- 主機錯誤訊息顯示在面板下方：`line(p, "fork-qwen-host-error", error, p.danger())`；發生錯誤時，主機欄位加上 `TextInput::invalid(true)`（紅色邊框，與設計稿相同）。使用者再次修改主機文字時，清除 `host_error`。
- 每個 `TextInput` 都設定 `.label(<列名>)`，讓 AccessKit 可讀取；分段控制項設定 `.label("語言")`。
- 不加副標題或說明文字。

## 7. 驗證規則

| 欄位 | 規則 | 錯誤訊息 |
|---|---|---|
| 主機 | 經 `normalized_host` 處理後必須符合 `is_beijing`；再以已存金鑰讀取 models list | 「這不是北京區域的 DashScope 主機」；連線或金鑰錯誤沿用 `check_key` 的訊息 |
| 超級熱詞 | 不限制輸入；送出時依 `Settings::super_words` 解析，第 51 個以後忽略；超過 64 字的詞於 `weighted_hotwords` 略過 | 無 |
| 預編譯熱詞 ID | 不限制輸入；送出時去除前後空白，若為空白則不送出 | 無（2026-12-06 實測：串流與非即時對不存在的 ID 不回錯誤，直接忽略） |
| 語言、過濾語氣詞 | 固定選項 | 無 |

## 8. 單元測試

依 repo 慣例寫在各檔案的 `#[cfg(test)] mod tests`，測試資料加上 `qa-` 前綴。

`settings.rs`：

1. `super_words_split_on_every_separator_and_keep_the_first_fifty`：`"qa-甲, qa-乙，qa-丙、qa-丁\nQA-甲"` → 4 個；55 個詞只保留前 50 個。
2. `a_blank_vocabulary_id_is_none`：`"  "` → `None`；`" vocab-qa "` → `Some("vocab-qa")`。
3. `words_put_the_super_words_first_without_duplicates`。
4. `languages_map_to_each_models_field`：`stream_hint` 只有 `Zh` 與 `En` 有值；`Yue` 的 `id` 為 `"yue"`；`from_id("auto") == Some(Auto)`。

`store.rs`：

5. 既有的 `a_saved_file_without_a_model_reads_as_qwen3` 維持不變。
6. `a_file_from_before_the_settings_reads_with_the_defaults`：只有 `host`、`selected`、`model` 的 JSON → `Settings::default()`。
7. `settings_round_trip_through_the_file`：將 `Saved` 序列化後再 `parse`，4 個欄位都相同；`"language":"qa-xx"` 會讀成 `Auto`。

`request.rs`：

8. `super_words_weigh_fifty_and_the_rest_five`。
9. `qwen3_sends_the_language_only_when_it_is_not_auto`：`body(.., Some("yue"))` 的 `asr_options.language == "yue"`；傳入 `None` 時不含 `language`。

`stream.rs`：

10. `the_run_task_carries_the_settings`：`Zh`、filler on、ID `vocab-qa` → `language_hints == ["zh"]`、`disfluency_removal_enabled == true`、`vocabulary_id == "vocab-qa"`；`Yue` 時不含 `language_hints`。

`batch.rs`：

11. `the_batch_body_carries_the_language_and_the_vocabulary_id_but_never_filler_removal`。

`qwen3.rs`：

12. `a_new_host_must_be_in_beijing`：`update_host("qa.example.com")` 回傳 `HOST_ERROR`，不連網。
13. `saving_the_key_again_keeps_the_settings`：若現有測試架構能在不寫入真實鑰匙圈的情況下測試 `save`，就補上；若無法做到則略過，並在 PR 中說明。

`qwen3_settings.rs`：

14. `the_host_check_redraws_once_with_its_outcome`：比照 `qwen3.rs` 的三個 `saving` 測試寫法，測試 `Panel::finish_host` 的成功、失敗與執行中狀態。

## 9. Live 測試（有金鑰時）

比照 `request.rs` 與 `live_env.rs` 既有的 ignored live 測試寫法，各新增一個 `#[ignore]` 測試，沒有 `DASHSCOPE_API_KEY` 時印出 skip 後結束：

- `live_stream_accepts_the_settings`：串流送出 `language_hints: ["zh"]`、`disfluency_removal_enabled: true` 與一個超級熱詞，DashScope 回應 `task-started` 並回傳文字。
- `live_batch_accepts_the_language_hint`：非即時送出 `language_hints: ["zh"]`，回傳 200。
- `live_qwen3_accepts_the_language`：Qwen3-ASR-Flash 送出 `asr_options.language: "zh"`，回傳 200。

預編譯熱詞 ID 需要使用者自己的 `vocab-…`，因此不撰寫 live 測試。

## 10. 驗收標準

1. 開啟選擇器後，Qwen 服務列顯示「設定」；按下後，三個模型列下方展開設定面板，按鈕變成「收起」。
2. 目前模型為串流時顯示「過濾語氣詞並潤色」，為非即時或 Qwen3-ASR-Flash 時不顯示。
3. 修改語言、切換過濾語氣詞、輸入超級熱詞與 ID 後，關閉 App 再重新開啟，設定都保留；`fork/dashscope-qwen3.json` 包含對應欄位。
4. 以 #66 版本留下的舊設定檔啟動時，三個模型可照常使用，設定都是預設值。
5. 主機欄位輸入非北京主機後按 Enter，面板下方顯示「這不是北京區域的 DashScope 主機」，已存主機維持不變；輸入北京主機後按「儲存」，驗證成功後服務列下方的主機文字會更新。
6. 第 3 節的每個欄位都出現在請求中（以單元測試 10、11、9 驗證；有金鑰時以第 9 節的 live 測試確認 DashScope 接受）。
7. `git diff origin/stable --stat` 只包含 fork 檔案（`src/fork/**`、`src/rune_ui/fork_dropline*`、`FORK.md`），沒有 upstream 檔案。
8. `scripts/check` 全部通過。

## 11. 指令

```sh
scripts/check fork::qwen3
scripts/check rune_ui::fork_dropline
scripts/check                                   # 交付前完整跑一次
git diff origin/stable --stat
# 有金鑰時（不要印出金鑰）
DASHSCOPE_API_KEY=… QWEN_LIVE_WAV=… QWEN3_LIVE_WAV=… cargo test --locked --bin hex fork::qwen3 -- --ignored live_
```

macOS 建置依 crew 規則在指定的 Mac 上執行，Rust target 目錄使用本 worktree 自己的目錄，Hex Test 使用自己的 `HEX_APPLICATION_SUPPORT_DIR`。

## 12. Goldens

面板只在 `ui.live()` 時繪製，不會出現在 scene 中，因此不必重新產生 goldens。實作者仍須在 Linux 執行一次 `cargo test --locked --bin hex rune_ui`，確認沒有 golden 失敗。

## 13. FORK.md

在「Qwen (DashScope)」一節補上：設定面板的位置、各設定對應各模型的欄位（第 3 節表格的精簡版）、`dashscope-qwen3.json` 新增的 4 個欄位與相容性，以及新增的兩個檔案。檔案清單（`FORK.md:111–115`）加入 `src/fork/qwen3/settings.rs`、`src/rune_ui/fork_dropline/qwen3_settings.rs`、`docs/design/mac-qwen-settings.pen`、`docs/design/mac-qwen-settings/` 與 `docs/plans/mac-qwen-settings.md`。「與 iOS 的差異」若提到 Mac 缺少語言、過濾語氣詞或超級熱詞，一併更新為一致。

## 14. 風險

| 項目 | 狀態 | 如何確認 |
|---|---|---|
| 非即時模型接受 `language_hints` 與 `vocabulary_id` | iOS 已送出相同欄位；Mac 尚未實測 | 第 9 節 live 測試 |
| Qwen3-ASR-Flash 的 `asr_options.language` 接受 `yue` | 2026-12-06 實測：`yue` 回傳 200，未知值 `qa-xx` 回傳 400 | 已確認 |
| 每次輸入都寫入一次 JSON | 檔案很小，`durable::write` 為原子寫入 | 單元測試 7；手動輸入時查看日誌，確認沒有寫檔錯誤 |
| `word_count` 每次輸入都讀取 `vocabulary::terms()` | 只在超級熱詞變更時呼叫 | 輸入時沒有明顯延遲 |
| 錯誤的預編譯熱詞 ID 不會導致退回本機模型 | 2026-12-06 以不存在的 `vocab-qa-fake-0000` 實測：串流與非即時照常回傳文字，DashScope 忽略該 ID | 無需處理；ID 是否有效須由使用者以自己的 ID 聽寫確認 |
