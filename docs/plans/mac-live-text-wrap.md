# Hex Mac：Live text 換行顯示全文

2026-12-06，DER-434，規劃。範圍為 `stable` 的 Mac App，基準為 `072da9921`。設計稿為 `docs/design/mac-live-text-wrap.pen`，匯出圖檔位於 `docs/design/mac-live-text-wrap/`（依設計稿同樣的尺寸與顏色以 Chrome 輸出，字型為 PingFang TC；與設計稿不同時以本計畫第 3 節的數值為準）。

這份計畫寫給負責實作的 agent。第 0 節已定案，直接照著實作。遇到計畫未涵蓋的設計決定，或同一個問題連續修正 2 次仍失敗時，停下並交回撰寫計畫的模型，不要自行猜測。

## 0. 已定案

Derek 於 2026-12-06 21:38 表示不必等他核准設計，各項皆採用推薦選項。

| # | 決定 | 未採用的選項與取捨 |
|---|---|---|
| L1 | 最多顯示 6 行，超過時裁掉最舊的行，最新的字始終留在最下方 | 4 行：遮住的畫面較少，但約 30 秒的中文就開始裁切；不設上限：真的「全部」顯示，但長時間聽寫會蓋住半個螢幕，還要動態調整 overlay 大小 |
| L2 | 不新增設定：Labs › Live text 開啟時即換行 | 新增「換行顯示」開關：可切回單行，但會多出一個設定欄位與 CLI key，且單行模式正是目前被抱怨的行為 |
| L3 | 只在 macOS 生效 | 三個 OS 都改：fork 只發布 Mac 版，且 Windows 與 Linux 的放置路徑（`overlay.place`）不同，需另外驗證 |

## 1. 現況：怎麼被截斷

- upstream 是否有設定：沒有。v3.6.1 與 upstream `dev`（2026-12-06 抓取）的 `src/rune_ui/live_text.rs` 相同，Labs 也沒有相關選項（只有 Live text 與 Faster live text），因此需要修改程式。
- `src/rune_ui/live_text.rs`：overlay 固定為 `SIZE = (560.0, 44.0)`，裡面的 plate 高 `PLATE_H = 32.0`、最寬 552、左右 padding 14，實際上只有一行，寬度約 524 pt。
- `view` 將 `stable` 與 `tentative` 繪製成同一列的兩個文字元素：`stable` 用 `.truncate_head()`（過長時開頭變成「…」，保留最新的字），`tentative` 用 `.truncate()`（過長時結尾變成「…」）。結果一行內只看得到最後約 12 個英文字或 40 個中文字，前面全部變成「…」。
- 本機模型與 Qwen-Audio 3.1 串流走同一條路徑：兩者都會將目前為止的整段文字送出為 `Partial { stable, tentative }`（本機模型來自 `transcription::engine`，Qwen 來自 `fork::qwen3::run` 的 `Sentences`：`stable` 是已結束的句子，`tentative` 是正在說的句子），再經 `dictation::live_text` 交給 plate。因此這次修改對兩者的行為相同。非即時與 Qwen3-ASR-Flash 錄音時沒有文字，plate 不出現，與目前相同。

## 2. 結論

- 文字改為會換行的段落（Rune 的 `rich()`，`stable` 用 `text` 色、`tentative` 用 `faint` 色），最多 6 行。plate 隨行數長高：1 行 32 pt（與目前相同），6 行 132 pt。
- 超過 6 行時，段落底部對齊、頂端裁切，最新的字一定看得到。
- overlay 改為 560 × 144，從靠近 HUD 的那一側開始繪製：HUD 在上方時 plate 往下長，在下方時往上長。plate 頂端（或底端）與 HUD 的距離與目前相同。
- 失敗通知（Labs › Failure notices 與 Confirm long cancels）仍維持一行，位置緊貼 HUD，與目前相同。
- fork 程式碼放在新檔案 `src/rune_ui/fork_live_text.rs`，以 `live_text` 的子模組載入，因此能使用 `live_text` 的私有項目。upstream 只修改 `src/rune_ui/live_text.rs` 約 10 行（見第 4 節）。
- live text 不在任何 golden scene 中，goldens 不變。

## 3. 尺寸

| 常數 | 值 | 來源 |
|---|---|---|
| `WIDTH` | 560.0 | 與 upstream `SIZE.0` 相同 |
| `LINE_H` | 20.0 | `rune-theme-opencode` 的 `ty.ui`（Inter 13 pt，行高 20） |
| `LINES` | 6 | L1 |
| `PLATE_PY` | 6.0 | 一行時 20 + 6 × 2 = 32，等於 upstream `PLATE_H` |
| `PAD` | 6.0 | 與 upstream `PAD = (44 − 32) / 2` 相同 |
| `MAX_PLATE_H` | `LINES as f32 * LINE_H + 2.0 * PLATE_PY` = 132 | |
| `SIZE` | `(WIDTH, MAX_PLATE_H + 2.0 * PAD)` = (560, 144) | |

測試要斷言 `Paint::new(false, 2.0).k.ty.ui.line_height == LINE_H`，當 Rune 主題變更行高時測試會先失敗。

## 4. upstream 掛勾（`src/rune_ui/live_text.rs`）

只新增呼叫，不更動既有邏輯與既有測試。

1. 檔案開頭的 `use` 之後加入：

```rust
#[path = "fork_live_text.rs"]
mod fork;
```

2. `struct Plate` 最後新增一個欄位（`Default` 為 `false`，因此 upstream 測試建立的 `Plate` 仍為一行）：

```rust
    /// Fork: the words wrap onto several lines (`fork`).
    wrap: bool,
```

3. `install`：`size: SIZE,` 改為 `size: fork::overlay_size(SIZE),`；`app.overlay(spec, Plate::default())` 改為 `app.overlay(spec, Plate { wrap: fork::enabled(), ..Plate::default() })`。
4. `Spot::apply`：`overlay.set_placement(Some(self.placement()));` 改為 `overlay.set_placement(Some(fork::placement(self).unwrap_or_else(|| self.placement())));`。非 macOS 的 `overlay.place` 分支保持不動。
5. `view`：在 `let p = Paint::new(...);` 的下一行加入：

```rust
    if plate_state.wrap {
        return fork::view(plate_state, &p, fork::grows_down());
    }
```

`Spot::placement`、`SIZE`、`PAD`、`PLATE_H`、upstream 的 `view` 其餘部分與所有測試皆不更動。`a_spot_places_the_plate_just_past_the_hud` 測試對象為 `Spot::placement`，不受影響；`a_long_line_stays_inside_the_overlay_on_one_line` 使用 `Plate::default()`（`wrap: false`），仍維持一行。

## 5. 新檔 `src/rune_ui/fork_live_text.rs`

```rust
//! Fork (macOS): the live text plate wraps the dictation's words onto up to
//! LINES lines instead of one, so a long dictation shows its whole latest
//! stretch. The plate starts at the HUD and grows away from it; past LINES
//! lines the oldest are cut off at the top. Failure notices stay one line.

use std::sync::atomic::{AtomicBool, Ordering};

use rune::{Anim, Cx, El, OverlayPlacement, col, rich};
use rune::Span;

use super::{Plate, Spot};
use crate::rune_ui::controls::Paint;
```

函式：

- `pub(super) fn enabled() -> bool { cfg!(target_os = "macos") }`
- `pub(super) fn overlay_size(upstream: (f32, f32)) -> (f32, f32)`：`enabled()` 時回傳 `SIZE`，否則回傳 `upstream`。
- `static GROWS_DOWN: AtomicBool = AtomicBool::new(true);`，`pub(super) fn grows_down() -> bool`。
- `pub(super) fn placement(spot: Spot) -> Option<OverlayPlacement>`：`!enabled()` 時回傳 `None`，否則記錄方向並回傳：
  - `Spot::Edge(edge, margin)` → `OverlayPlacement::Edge { edge, margin: margin - PAD, align: rune::Align::Center, inset: 0.0 }`；`grows_down = edge != ScreenEdge::Bottom`。
  - `Spot::Global { x, y, below }` → `OverlayPlacement::Rect { x: x - WIDTH / 2.0, y: if below { y - PAD } else { y - SIZE.1 + PAD }, width: WIDTH, height: SIZE.1 }`；`grows_down = below`。
  - `placement` 與 `view` 都在 App 執行緒上執行，且 `apply` 一定在同一次 overlay update 中、`show` 之前呼叫，因此下一次繪製讀到的方向即為這次放置的方向。
- `pub(super) fn paragraph(stable: &str, tentative: &str) -> (String, usize)`：回傳 `(段落文字, tentative 起點的 byte 位置)`。以 `crate::transcription::cjk_spacing::join_pieces([stable, tentative])` 串接（中文之間不加空格，拉丁字之間補一個空格；Qwen 的 `tentative` 沒有開頭空格，本機模型有，兩者結果一致）。tentative 起點 = `段落長度 − tentative.trim().len()`；`tentative` 為空白時等於段落長度。
  實作時依 PR 審查修正：函式多一個 `sentences: bool`。選用 Qwen-Audio 3.1 串流時（macOS，`fork::dropline::cloud()`）為 `true`，用 `join_pieces` 串接；本機模型的 `tentative` 是解碼文字的延續（詞中、標點前沒有空格），為 `false`，直接接在 `stable` 之後。`tentative` 起點的算法不變。
- `pub(super) fn view(state: &Plate, p: &Paint, down: bool) -> El`：
  1. 外層：`col().key("live-text").w_full().h_full().items_center().px(4.0).py(PAD).hover_motion_within(Anim::INSTANT, Anim::INSTANT)`；`!down` 時再加 `.justify_end()`。
  2. `state.failure` 有值時：沿用 upstream 的一行寫法，將 `text(failure).key("failure").truncate().font(p.k.ty.ui).color(p.danger())` 放入 `super::plate(p, line)` 後回傳。
  3. `stable` 與 `tentative` 皆為空白時：直接回傳外層。
  4. 段落：`let (content, at) = paragraph(..)`；spans 為 `[0, at)` 使用 `p.text()`、`[at, len)` 使用 `p.faint()`（長度為 0 的 span 不加入）；`rich(content, spans).key("words").font(p.k.ty.ui).color(p.text())`；`super::is_right_to_left(stable, tentative)` 時加上 `.align(rune::Align::End)`。
  5. 視窗：`col().key("window").max_h(LINES as f32 * LINE_H).justify_end().clip_rounded(0.0).child(words)`。
  6. plate：`col().key("plate").max_w(WIDTH - 8.0).px(14.0).py(PLATE_PY).radius(PLATE_H / 2.0).fill(c.bg_base).border(p.hair, c.border_base).child(window)`（顏色與 upstream `plate()` 相同；`PLATE_H` 使用 upstream 的常數）。
  7. 回傳 `root.child(plate)`。

如果測試 1（見第 7 節）發現段落被壓縮至視窗高度，而非向上超出頂端（Rune 的 flex 收縮），停下並交回，不要自行改為捲動區或手動切字。

## 6. 行為

| 情境 | 結果 |
|---|---|
| 一行內的短句 | 與目前相同：32 pt 的膠囊，置中且緊貼 HUD |
| 2–6 行 | plate 長高，所有文字都看得到；tentative 的文字以淡色接在最後 |
| 超過 6 行 | plate 高度停在 132 pt；最舊的行從頂端裁切，最新的行留在底部 |
| HUD 在螢幕上方（macOS 預設，`Global { below: true }`） | plate 頂端緊貼 HUD，往下長 |
| HUD 在下方（`Global { below: false }` 或 `Edge(Bottom, _)`） | plate 底端緊貼 HUD，往上長 |
| 失敗通知 | 一行、緊貼 HUD，與目前相同 |
| 本機串流模型 | 同上 |
| Qwen-Audio 3.1 串流 | 同上；已結束的句子是一般色，正在說的句子是淡色 |
| 非即時與 Qwen3-ASR-Flash | 錄音中沒有文字，plate 不出現 |
| Labs › Live text 關閉 | 與目前相同，不出現 |

overlay 為 click-through（`interactive: false`），變高後多出的透明區域不會擋住滑鼠。

## 7. 測試

測試寫在 `fork_live_text.rs` 的 `#[cfg(test)] mod tests`。runtime 沿用 upstream 的 `runtime_plate` 寫法，但改用 fork 的 `SIZE` 與兩個測試用 view：`fn view_down(s: &Plate, cx: &mut Cx<Plate>) -> El` 與 `view_up`，內部呼叫 `fork::view(s, &Paint::new(cx.system_dark(), cx.env().scale), true/false)`；`Plate` 設定 `wrap: true`。

1. `a_long_dictation_keeps_its_newest_line_in_view`：將 upstream `LONG` 重複 4 次。plate 高度為 `MAX_PLATE_H`（誤差 0.5）；`words` 底端 ≤ `window` 底端 + 0.5；`words` 頂端 < `window` 頂端（超出的舊行在上方）。
2. `a_short_line_is_the_same_pill_as_before`：使用 `SHORT`。plate 高 32、寬 < `WIDTH / 2`、水平置中；往下長時 plate 頂端 = `PAD`，往上長時 plate 底端 = `SIZE.1 − PAD`。
3. `a_few_lines_grow_the_plate_without_cutting`：約 3 行的文字。plate 高度 = `words` 高度 + 12，`words` 頂端 ≥ `window` 頂端。
4. `the_paragraph_joins_like_the_transcript`：`("So the plan", " is to")` → `("So the plan is to", 12)`；`("今天", "天氣")` → `("今天天氣", 6)`；`("Hello.", "World")` → `("Hello. World", 7)`；`("so", "")` → `("so", 2)`。
5. `a_failure_notice_stays_one_line_beside_the_hud`：`failure` 有值時包含 `failure`、不含 `words`；plate 高 32，往下長時頂端 = `PAD`。
6. `placement_starts_at_the_hud_and_grows_away_from_it`（只在 macOS 編譯或以 `enabled()` 判斷）：`Global { x: 700, y: 100, below: true }` → `Rect { x: 420, y: 94, width: 560, height: 144 }` 且 `grows_down()` 為真；`below: false` → `y = 100 − 144 + 6` 且 `grows_down()` 為假；`Edge(Bottom, 50)` → `margin 44` 且 `grows_down()` 為假。
7. `the_overlay_fits_six_lines_of_the_ui_font`：`LINE_H` 等於主題的 `ty.ui.line_height`。
8. `snapshots`（`#[ignore]`，設定 `HEX_LIVE_TEXT_SNAPS`）：沿用 upstream 的 `snapshots` 寫法，輸出 `fork-live-text-{short,three,overflow,tentative,up}-{light,dark}.png`，用來與設計稿比對。

upstream 的 live_text 測試不更動，全部照常通過。

## 8. 驗收標準

1. 開啟 Labs › Live text，使用本機串流模型說一段約 1 分鐘的話：plate 逐漸長到 6 行，之後最舊的行從上方消失，最新的字始終留在最下方，任何時候都不出現「…」。
2. 改用 Qwen-Audio 3.1 串流說同樣的話：行為相同；已結束的句子是一般色，正在說的句子是淡色。
3. 短句仍維持一行膠囊，位置與目前相同。
4. 觸發一則失敗通知：一行、緊貼 HUD。
5. `git diff origin/stable --stat` 顯示的 upstream 程式檔案只有 `src/rune_ui/live_text.rs`（約 10 行），其餘程式與文件皆為 fork 專屬：`src/rune_ui/fork_live_text.rs`、`FORK.md`，以及本功能的計畫與設計檔（`docs/plans/`、`docs/design/`）。
6. `scripts/check` 全部通過；snapshot 圖檔與設計稿一致。

## 9. 指令

```sh
scripts/check rune_ui::live_text
scripts/check
HEX_LIVE_TEXT_SNAPS=/tmp/qa-live-text cargo test --locked --bin hex rune_ui::live_text::fork -- --ignored snapshots
git diff origin/stable --stat
```

macOS 建置與 Hex Test 依 crew 規則在指定的 Mac 上執行，並使用自己的 Rust target 目錄與 `HEX_APPLICATION_SUPPORT_DIR`。

## 10. Goldens

live text 的 overlay 不在 `src/rune_ui/scenes.rs` 的任何 scene 中，因此不必重新產生 goldens。實作者仍要在 Linux 執行一次 `cargo test --locked --bin hex rune_ui`，確認 upstream 的 live text 測試與 goldens 皆通過（Linux 上 `enabled()` 為 `false`，執行的是 upstream 的一行版本）。

## 11. FORK.md

在 upstream 掛勾表新增一列 `src/rune_ui/live_text.rs`，記錄第 4 節的 5 處掛勾、行數與用途。在 fork 檔案清單加入 `src/rune_ui/fork_live_text.rs`、`docs/design/mac-live-text-wrap.pen`、`docs/design/mac-live-text-wrap/` 與 `docs/plans/mac-live-text-wrap.md`。新增一小節「Live text wraps (macOS)」，說明第 6 節的行為。每日合併 upstream 時，若 `live_text.rs` 的 `view`、`install` 或 `Spot::apply` 發生衝突，先保留 upstream 的版本，再把這 5 處掛勾加回去。

## 12. 風險

| 項目 | 狀態 | 如何確認 |
|---|---|---|
| `justify_end` 搭配內容超出高度時，Rune（Taffy）讓段落向上超出而非壓縮 | 依 CSS flex 規則推論，Rune 尚未實測 | 測試 1；若不成立則停下交回 |
| `rich()` 段落在 plate 寬度內換行，且短句保持緊貼 | `rich` 預設 `wrap`，plate 設有 `max_w` | 測試 2、3 |
| 每次 partial 都重新排版 6 行文字的成本 | 與一行相近；Faster live text 更新較頻繁 | 開啟 Faster live text 時，確認 `hex dev dashboard` 沒有掉格警告 |
| overlay 變大後 prewarm 與 GPU surface 隨之變大 | 560 × 144 @2x，尺寸仍小；隱藏時會 `release_gpu_when_hidden` | 不需額外處理 |
| upstream 日後修改 live text 的版面 | 掛勾集中在 5 處 | 每日合併時依第 11 節處理 |
