# Mac 版改名為 Hex Fork：建置、替換與驗收

基準：`1orzero/hex` 的 `stable@4bcc61bdc`（v3.5.2）。完成後，Mac 只安裝 `/Applications/Hex Fork.app`，顯示名稱與套件名稱都是 **Hex Fork**，主程式的 plist 與簽章識別碼都是 `io.veraze.hex.mac`。舊的 `/Applications/Hex.app` 要備份，不留別名或相容用的空殼。這次不改 iOS、上游發行流程、視窗內的 Hex 文案，也不搬資料。

## 身分盤點：哪些要改，哪些要留下

| 對象與來源 | 實作決定 |
| --- | --- |
| `app/Info.plist`、`scripts/build-app.sh` | 只改產物的 `CFBundleIdentifier`、`CFBundleName`、`CFBundleDisplayName`、`CFBundleURLTypes:0:CFBundleURLName`（同主 ID）。保留 `CFBundleExecutable=hex`：`src/main.rs` 依執行檔名稱分派無參數啟動。保持 tag 版號、build number、icon、用途說明與 entitlement。 |
| 連結與檔案格式 | 保留 `hex://`，既有連結仍交給唯一安裝的 App；`src/rune_ui/story_link.rs` 與接收端不改。保留匯出的 `anomaly.hex.annotation`、`com.apple.package` 與副檔名 `.hexannotation`：這是文件型別，不是 App 身分。不把正式版改成測試用的 `hex-test://`。 |
| Capture 與獨立 Service | `Contents/MacOS/scrawl-helper` 的檔名與搜尋位置不變；將內嵌 plist 的名稱改為 Hex Fork，識別碼與簽章 ID 都改為 `io.veraze.hex.mac.scrawl-helper`。`crates/capture/build.rs` 在編譯時嵌入 plist；只重簽不會改動內嵌資料。`app/ServiceInfo.plist` 的 `anomaly.hex.service`、`hex-service` 屬於 `scripts/build-service-app.sh` 另建的 HEX Service.app，不在 nightly 產物內，不改。獨立 Scrawl 的 `dev.kitlangton.scrawl` 也不改。 |
| Hex Microphone（HAL） | `macos/HexMicrophoneDriver/`、`src/audio/hex_microphone.rs`、`app/driver-requirement.txt` 是驅動程式的契約：保留 `anomaly.hex.microphone.driver`、裝置與 sink UID、系統安裝位置。執行時先找自己的 `Contents/Library`、`Resources`；最後寫死的 `/Applications/Hex.app` 是備援，不是新安裝位置。fork build 的備援應指向新套件，不可意外選到官方 App。上游 stable 的安裝前與權限提升後檢查要求 Anomaly 的 Developer ID（Team `5NZ4Q7NXJ4`）；現行 fork 會以 Apple Development 重簽 driver，**原本就不能用它通過該安裝檢查**。改名不修這個既有限制，不更換已安裝 driver、不放寬 requirement、不走 cache 或重新啟動 `coreaudiod`。這不妨礙一般麥克風聽寫。 |
| 更新 | 原樣保留 `app/update-requirement.txt`：它驗證的是經公證的官方 `anomaly.hex` 更新檔，不是 fork 的簽章。`src/updater/macos.rs` 的官方目標、官方 ZIP 裡的 Hex.app 與標準 defaults 的 `DisableUpdates` 都不改。fork 不檢查、下載或套用更新，驗收條件為 `status --json` 的 `.update == "unavailable"`。暫存／備份不可用 `.Hex-update-*` 命名：`finish_on_launch` 會清理這個前綴，即使更新已關閉。 |
| 資料與政策 | `src/app_paths.rs` 根據資料目錄與編譯期的 `HEX_TEST_BUILD` 選擇 `hex` 或 `hex-test`，不讀 bundle ID 或顯示名稱。正式版不設 test flag、不覆寫 `HEX_APPLICATION_SUPPORT_DIR`；settings、History、模型、詞彙、Dropline 的 endpoint、控制端 discovery 與執行個體鎖繼續用 `~/Library/Application Support/hex`，轉換仍讀 `~/.config/hex`。不動會議匯出路徑或 onboarding 標記。`src/policy.rs` 明確讀 `anomaly.hex` domain 的六個強制設定，保留該 domain，不能因改名而解除管理政策。 |
| 鑰匙圈 | `src/fork/dropline/{keychain.rs,store.rs}` 與 `src/fork/dropline.rs`：login Keychain 的 generic password，service 是 `anomaly.hex.fork.dropline-private`，account 是 support 路徑，不含 App ID。不改 service/account、不加 access group。[Apple TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains) 與 [TN2206](https://developer.apple.com/library/archive/technotes/tn2206/_index.html)：查到同一筆不等於有權讀；既有項目的 ACL 可能綁定舊的 designated requirement（DR）。即使同 Team，新的 identifier 也不符合舊 DR。使用者 可在確認系統提示來自新 App 後授權；若讀取失敗，在 Dropline 設定中重新輸入 bearer。若既有 ACL 連更新也拒絕，停下請 使用者 在「鑰匙圈存取」核對該筆權限；不自動刪除、匯出、改 ACL 或顯示金鑰。 |
| 視窗、會議與 CLI | `src/fork/screen_text.swift::excludedProcesses` 會依套件 ID 排除 Hex 視窗（另排除自身 PID）；`src/microphone_activity.rs::is_hex_bundle` 防止會議錄到 Hex 自己。兩者保留舊版與 Hex Test 的排除條件，新增 fork 主 ID 與其 scrawl-helper 的精確比對，不用任意包含「hex」的比對。Annotate 的 `src/capture_host/own_windows.rs` 用視窗 ID；`src/dictation/context.rs::frontmost_other_application` 比對 PID，不改。CLI 的 `start` 先找資料目錄中的服務，再以執行檔所屬的 `.app` 啟動；只有散裝執行檔的 `open -b` 備援要認得 fork。權限修復平常用 `NSBundle.mainBundle`；找不到 bundle 時才用預設 ID。不要把 `anomaly.hex` 加進 legacy 清單；那份清單還用於終止舊行程與重設權限。 |
| 登入時開啟 | `src/desktop/login_item.rs` 用 [SMAppService.mainApp](https://developer.apple.com/documentation/servicemanagement/smappservice/mainapp) 查詢、註冊、取消註冊**目前這個 App**；狀態不在 `settings.json`。`src/macos_rune/control.rs::launch_at_login` 經由執行中的 App 操作。新行程不能代舊行程取消。不要改 ServiceInfo、刪 LaunchAgents 或重設整個登入項目資料庫。 |

## 建置與程式掛點

1. 在 `fork/daily.sh` 集中設定 `mac_id=io.veraze.hex.mac`、`mac_name='Hex Fork'`。這是固定要安裝的產品，不提供可指向其他 App 的安裝參數。比照 `fork/lib/ios.sh::ios_rewrite_identity` 在建置時改身分，但 Mac 只改指定欄位，不對原始碼樹做全域取代。`fork/lib/mac.sh` 分開儲存舊路徑、新路徑與待簽產物路徑，所有含空格的引數都加引號。
2. 在 `fork/lib/mac.sh` 新增 `mac_rewrite_identity`。先把 `packaging/macos/scrawl-helper-Info.plist` 複製到本 worktree 的 `target/fork/`，用 `plutil` 改該副本的 ID 與名稱。給 `scripts/build-app.sh` 的唯一必要介面：將現有 `SCRAWL_HELPER_PLIST` 指派改為有傳入路徑就採用，否則沿用原樣板；現有 Cargo `env_args` 清單加入 `HEX_FORK_MAC_BUNDLE_ID` 與 `SCRAWL_HELPER_PLIST`，讓不轉傳環境變數的 Cargo wrapper 也能讀取。由 fork 呼叫時傳入副本與主 ID，維持 `HEX_RELEASE_UNSIGNED=1 HEX_BUILD_CHANNEL=stable`、tag 的 `HEX_VERSION`。不設 `HEX_TEST_BUILD` 或 `HEX_LOCAL_BUILD`。原腳本仍可產生原名的 ad-hoc Hex.app。
3. 原腳本成功後，在 worktree 的 `target/app/` 建立名為 `Hex Fork.app` 的產物；只處理確認位在該輸出目錄的目標。用上述函式改**產物**的主 plist，保留 `LSEnvironment.HEX_DISABLE_UPDATES=1`、`HexForkCommit=$candidate`。不改 Git 追蹤的 plist。先簽巢狀程式，最後簽主套件：helper 明訂新 helper identifier，driver 沿用 driver ID，主套件明訂新主 ID 並沿用 `.github/release/hex.entitlements`。現有 `mac_sign` 的 `--preserve-metadata=identifier,entitlements` 不能原樣用在主程式或 helper，否則會留下舊簽章 ID。正式版仍只用 `mac_identity` 選出的 Apple Development、Team `67A6AV33K9`；ad-hoc 只供測試，絕不能安裝。
4. 擴充 `mac_verify`：核對檔名、上表 plist 欄位、helper 內嵌 plist 與 codesign ID、主程式 codesign ID、DR 非空、每個 Mach-O 的 Team、預期 entitlement、版號與 commit；最後執行 `codesign --verify --deep --strict`。安裝用的 staging 副本也驗證一次；驗證未通過就不碰現有 App。上游 `scripts/install-app.sh` 的 allowlist、停止方式與 `scripts/validate-app.sh` 的正式發行檢查不是 fork 安裝途徑，全部不改。
5. 將執行期差異集中在新檔 `src/fork/mac_identity.rs`，在 `src/fork.rs` 註冊；由同一個編譯期 `option_env!("HEX_FORK_MAC_BUNDLE_ID")` 辨識 fork 正式建置，無此值就走原行為。僅在 `src/control/cli/launch.rs` 的非 test 散裝備援、`src/desktop/onboarding.rs::default_mac_bundle_id`、`src/microphone_activity.rs::is_hex_bundle`、`src/audio/hex_microphone.rs::driver_candidate_paths` 引入上述差異。Swift 的視窗排除從執行中 `Bundle.main.bundleIdentifier` 加入父 ID 與 helper，保留現有排除。另在 `src/updater.rs::Updater::start` 的 unavailable 判斷納入 fork 正式建置：直接從 shell 啟動主程式不會收到 LaunchServices 的 `LSEnvironment`，不能只靠 plist 關更新。不提高權限、不改簽章驗證、不改跨平台預設，也不要用 `src/app_paths.rs::app_name()` 改 UI。
6. 更新 `FORK.md` 的 Mac 安裝、CLI、排程、退出碼、權限操作與所有上游掛點；字典範例也要改引號。保留歷史 ADR、upstream 的 SDK／Service／DMG／release 腳本、測試與文件範例本來指涉的官方 App。不改 iOS 原始碼、`fork/lib/ios.sh` 或 iPhone 的 App Group；該腳本的 `ios_vocabulary` 預設使用 `$mac_app/Contents/MacOS/hex` 並呼叫無參數的 `mac_running`，穩定狀態下兩者必須指向新 App。

## 一次性替換與之後的 nightly

**先辨識狀態，才決定能不能換。** 在 `fork/lib/mac.sh` 保留 exit 40（忙碌）、41（需 使用者 同意變更身分）、42（安裝失敗）。用固定路徑、plist ID、簽章 ID、Team 與 DR 辨識 App，不能只看檔名。路徑為符號連結、讀不到身分、兩套同時存在或上次切換未收尾，都以 42 停下；即使有 `--allow-identity-change` 也不刪。

| 安裝當下 | 處理 |
| --- | --- |
| 尚未切換，只有舊 App，舊 App 的 plist 與簽章 ID 都是 `anomaly.hex` | 舊／新 DR 必然不同。無人工旗標回 41，不退出 App、不改登入項目。只有 使用者 在場並明確允許時才走下列流程；已知 fork 應有 `HexForkCommit` 與預期 Team，不符者列為未知來源，不自動替換。 |
| 只有新 App | 目的地的 plist 與簽章 ID 必須都是 `io.veraze.hex.mac`。同 DR 才做一般更新；不同 DR 回 41，經 使用者 同意後才備份並換簽。一般更新不重新註冊登入、不重設 TCC。 |
| 已切換卻只有舊 App，或曾安裝但兩個路徑都不存在 | 停下回 42，交由人員檢查是否還原或重裝了官方版；不得把它當成第一次切換。全新機器兩者皆無且沒有既有安裝狀態時，才沿用首次安裝新 App 的流程。 |

在 `daily.sh` 決定 `mac_needed` 時，一併檢查實際路徑與身分、`HexForkCommit`、安裝紀錄，不能因為 SHA 已相同而略過舊 App、異常組合或未完成的切換。切換成功才另外記下新 ID（`state/mac-identity`）；原有 `state/mac-installed` 仍是 commit，不改既有格式。

1. **交接到新腳本。** 部署者 在合併實作 PR 之前先暫停 nightly，確認沒有進行中的工作、未提交的修改或未處理的 merge，再讓專用 clone 指向已核准且已合併的 `origin/stable`。不能由舊版 `daily.sh` 跑到一半才同步：它開頭已載入舊版函式，可能以舊身分安裝新 commit。新增 `fork/daily.sh --install-mac-current --allow-identity-change` 作為有人在場時的入口：沿用鎖、日誌、`git_repo`、`release_of`、建置與安裝函式；確認乾淨的 HEAD 等於已核對的 `origin/stable`，從已包含的正式 tag 決定版號。此模式不合併、不 push、不執行 iOS sync/build/install/vocabulary，不加入排程。與 `--continue`、`--continue-ios`、`--no-push`、`--force` 互斥，不以 `--force` 代替。
2. **在更動舊 App 之前完成 staging。** 在與目的地相同的檔案系統上，建立本次唯一、不可覆寫的暫存目錄（非 `.app` 結尾），用 `ditto` 放入新 bundle 並核對完整身分。另在 `$home/backup/mac-$run_id/` 建立目錄（owner-only，不覆寫既有備份）。記錄原路徑、版本、commit、DR、原本是否執行，以及後面查到的登入狀態；不記錄設定或金鑰。保留足夠的還原資訊，意外中斷時下一晚必須停止，不可把只剩 staging 或備份誤判成全新安裝。
3. **用舊的行程處理舊的登入項目。** CLI 與 GUI 共用 discovery 檔；只用明確的舊 CLI 路徑並確認服務行程的執行檔就是舊路徑。只讀 `local-api.json` 的數字 pid（不輸出檔案或 bearer），以系統回報的實際執行檔路徑核對，不用 pgrep 的模糊比對代替。服務運作中卻無法辨識、或另有實例時就停。若舊 App 原本關閉，只在這次有人在場的切換中以明確路徑暫時開啟，並記下最後要關回去。由 `hex launch-at-login --json` 記下 on、off 或 waiting for approval（目前回覆在 `message` 欄位，不要假設有布林欄位）；無法辨識就不改。沿用 `idle_wait`（預設 600 秒）與 15 秒輪詢。修改 `mac_busy_reason`：先排除非 idle 會議、正處理的聽寫和 pending jobs，再判斷 listener 是否停用；停用不代表佇列是空的。無法確定閒置就不退出。原為 on 或等待核准時，用舊 CLI `launch-at-login off`，再查一次確認為 off；原為 off 就保留。緊接著用舊 CLI `quit`，不帶 `--force`；被拒絕就保護原狀態、繼續等候或回 40。確認舊 PID 已結束。把 `mac_running`、忙碌檢查、quit/wait 改成可指定來源路徑；不要用模糊比對「hex」的 `pkill`。
4. **備份再換檔。** 把已確認的舊 bundle 移到該次備份目錄的 `Hex.app.backup`（不以 `.app` 結尾，避免變成另一個可啟動的 URL handler），確認完整、可還原、舊路徑已空，再以 rename 將 staging 內的新 App 就位。備份與 Applications 不同檔案系統時，在變動前停下；不得把跨檔案系統的部分複製當成完成。任何 `mkdir`、`ditto`、`mv` 或驗簽失敗都立即停止，不可沿用現有的「備份命令失敗後繼續 rm -rf」或刪除舊備份。**切換不執行 `tccutil reset All anomaly.hex`，也不 reset 新 ID**：新 ID 本來就沒有舊授權；保留舊 TCC 供還原。日後同 ID 換簽若有殘留，由 使用者 在「隱私權與安全性」處理該項服務，不做全域清除。
5. **只從新路徑啟動。** 核對 PID／執行路徑、新 CLI 可連線、簽章／commit 正確及 updater 為 unavailable。舊登入狀態為 on 或等待核准時，用新 CLI `launch-at-login on`；off 則確認新註冊也為 off。若回報 waiting for approval，請 使用者 到「系統設定 → 一般 → 登入項目」核准後重查，不得當成 on；也不要趁重跑時開啟原本關閉的登入設定。核對完畢，原先關閉的 App 以相同閒置規則關回去。只有最後驗證成功才寫入安裝狀態。既有 60 秒內無回應只印警告的分支要改為非零退出。一般更新只在原本執行時重開，不因這次切換而改變往後的操作。
6. **失敗與還原。** 以該次紀錄區分「已取消舊登入」、「已備份」、「新 App 已啟動」等階段。若尚未移動檔案，還原曾更動的舊登入狀態與開關狀態。若已移動，先確認兩個路徑與備份仍是本次版本；若新 App 有登入註冊，用它自己取消，閒置退出後把新 App 移到同次備份的另一個非 `.app` 路徑，再將舊備份還原為原名、驗簽，以舊 App 還原登入註冊及原本執行狀態。遇到忙碌、未知檔案或還原失敗，保留檔案與紀錄，以 42 說明停在哪一步，請 使用者 處理。pending approval 不能靠還原保證授權。不要還原資料目錄或鑰匙圈。

## 外部相依與上線順序

`fork/vocabulary.py` 的預設 CLI 改成 `/Applications/Hex Fork.app/Contents/MacOS/hex`，保留 `HEX_FORK_HEX` 優先；Python 以單一 argv 傳路徑。`src/dictation/context.rs::application_names` 取前景 App 的 `localizedName`，History 的 `application` 因而會同時有舊的 Hex 與新的 Hex Fork。不要改寫 History。讓 `plan`、`apply` 的 `--exclude-app` 可重複（argparse append，預設空清單），將排除名稱以 casefold 建成集合，列的 application 經 casefold 後是集合成員才排除，再做 30 天計數。未傳入參數時不排除，單一參數的行為不變。輸出 `usage.excluded_apps` 列出完整清單；保留舊欄位 `excluded_app`（恰一個時為該字串，其餘為 `null`）。不用把兩個名稱做成永遠生效的 Python 隱藏預設。

**外部使用端（由部署者另行更新，不在本 PR 修改）。** 確認設定與轉換檔若已有連結，切換後仍原樣保留。更新仍引用舊 CLI 的轉換、字典同步與說明；含空格的新路徑須作為單一參數傳入。轉換檔或載入的模組如有變更，使用者須在 Output 重新核准，不直接改信任檔。已停用的外部 OCR 不因更名重新啟用。若另行維護此備援，更新它的路徑條件和視窗排除 ID，不改服務 label 或授權。只有在使用者確認後才調整指向舊 CLI 的外部連結，不建立相容 App。

**部署者更新 nightly prompt。** 先暫停排程，等新版腳本部署、有人在場完成替換，並修正啟用中的外部腳本後，套用以下文字再恢復。不改 trigger、iPhone 步驟或排程的自動授權範圍。

1. 在候選詞第 2 條，把 `/Applications/Hex.app/Contents/MacOS/hex history` 換成 `"/Applications/Hex Fork.app/Contents/MacOS/hex" history`，其餘參數不變；加上一句「比對候選詞時，略過 dictations 的 app 或 history 的 application 等於 Hex 或 Hex Fork 的列（不分大小寫）。」這也涵蓋未經 plan 過濾的 dictations 輸出與 30 天補查。
2. 將所有 `--exclude-app Hex` 換成 `--exclude-app Hex --exclude-app "Hex Fork"`，包括無新增詞的說明、帶 `--add` 的實際 shell 命令及 plan/apply 說明。將「不算 Hex app 裡的練習聽寫」及「不把 Hex app 裡的練習聽寫算進次數」統一為「排除前景 App 為 Hex 或 Hex Fork 的練習聽寫」。
3. 退出碼表的 41 整列改為：「41｜首次從 /Applications/Hex.app（anomaly.hex）切換到 /Applications/Hex Fork.app（io.veraze.hex.mac），或已安裝的 Hex Fork.app 與新版本簽章身分不同。｜不可自行加入 --allow-identity-change。通知 使用者與部署者；只有 使用者 在場並確認來源時，才執行 `~/.hex-fork/repo/fork/daily.sh --install-mac-current --allow-identity-change`。依系統提示授權麥克風、輔助使用、輸入監控與螢幕錄製；若 Dropline 無法讀取鑰匙圈，請 使用者 在 App 內重新輸入 bearer。」42 補一句「雙路徑衝突、未知身分或切換未完成時，保留兩者及備份；不要刪檔重試。」
4. 在字典步驟前加上：「若新 CLI 不存在，不執行本次字典步驟；記錄尚未切換並繼續第 3 步，勿以未驗證的舊路徑執行寫入。」這樣不會在首次 41 之前先因路徑不存在而中斷或消耗字典進度。

## 驗收

**獨立 macOS 驗收，不需要使用者在場。** 只在新的 stable 實作 worktree 測試，使用該 worktree 自己的 target，不用 `~/.hex-fork`、`/Applications`、真實 History、個人設定、憑證或手機。不可把完整 `daily.sh --no-push` 當作隔離測試。實作者新增下列兩支 fork 測試腳本：

```sh
bash -n fork/daily.sh && bash -n fork/lib/mac.sh
bash fork/test_mac_install.sh
python3 fork/test_vocabulary.py
scripts/test-app-identity.sh
scripts/check microphone_activity::tests control::cli::launch desktop::onboarding
bash fork/test_mac_bundle.sh
```

- `test_mac_install.sh` 在 `mktemp -d` 建立含空格的假 Applications、state、backup，使用假 CLI 與可控的行程／簽章／開啟／登入操作。涵蓋首次未授權回 41 且零副作用；使用者 同意後舊登入 on、off、waiting 與原本關閉；忙碌 40、待處理工作、quit 拒絕；陌生 ID、符號連結、兩套並存、讀不到 DR 或服務屬於另一行程時拒絕；備份／移檔／啟動／登入失敗和中斷後還原；同 SHA 舊路徑仍要切換，第二次同 DR 時不變更權限／登入。檢查順序、備份未被覆寫、失敗不更新 state，且不呼叫真實的 `open`、`tccutil`、`security`、`devicectl` 或 `launchctl`。
- 在 `fork/test_vocabulary.py` 以假 CLI 注入 Hex、hEX fOrK、其他 App、缺少 `application` 與名稱僅相似的列。對 `plan` 和 `apply` 確認排除兩個名稱後，只有其餘列計入次數；另測單一參數與無參數。加入 fork 身分的 Rust 測試涵蓋 CLI/TCC 的 fork、test、無旗標備援及會議排除，既有 upstream 預設仍通過。若要測含 fork 編譯旗標的目標，測試要明確區分傳入的 ID 與無旗標，不更改 upstream 測試所驗證的契約。
- `test_mac_bundle.sh` 在獨立的 macOS worktree 用真實 `scripts/build-app.sh`：`unset CARGO_TARGET_DIR`，用可用的 Rust ≥1.97、含 macOS 26 或更新 SDK 的 Xcode；透過與 nightly 相同的 helper plist、`HEX_FORK_MAC_BUNDLE_ID=io.veraze.hex.mac HEX_RELEASE_UNSIGNED=1 HEX_BUILD_CHANNEL=stable HEX_VERSION=3.5.2` 和 rewrite/sign 函式，只在 target 對產物 ad-hoc 簽署。測試模式不查 Keychain，正式安裝驗證仍必須拒絕 ad-hoc。從 worktree 根目錄執行以下檢查並驗證輸出值，不啟動 GUI：
```sh
app="$PWD/target/app/Hex Fork.app"
plutil -lint "$app/Contents/Info.plist"
for key in CFBundleIdentifier CFBundleName CFBundleDisplayName CFBundleExecutable \
  CFBundleShortVersionString CFBundleVersion CFBundleURLTypes.0.CFBundleURLName \
  CFBundleURLTypes.0.CFBundleURLSchemes.0 UTExportedTypeDeclarations.0.UTTypeIdentifier \
  LSEnvironment.HEX_DISABLE_UPDATES HexForkCommit; do
  plutil -extract "$key" raw "$app/Contents/Info.plist" || exit 1
done
codesign --verify --deep --strict "$app"
codesign -dv "$app" 2>&1
codesign -dv "$app/Contents/MacOS/scrawl-helper" 2>&1
xcrun otool -XP "$app/Contents/MacOS/scrawl-helper" | plutil -p -
codesign -d --entitlements :- "$app"
"$app/Contents/MacOS/hex" --version
```
  內嵌 plist 以 macOS 工具解碼後檢查兩個欄位（不要把測試版外層簽章當成 plist 證據）。另比對 driver 的 plist ID 與簽章 ID、`hex 3.5.2`、build number 30502、實際 commit，確認 Git 追蹤的 plist 和正式版驗證腳本沒有被改寫。無 GUI、無 TCC、無系統驅動程式安裝。不同 tag 時用 `release_of` 對應的版號與 build number。

**只在目標 Mac 正式切換時驗收。** 使用者 在場並授權後才執行安裝。驗證新路徑、Team、DR、實際執行路徑、舊 App 備份及原登入狀態。開啟需要的功能，讓 **Hex Fork** 重新取得麥克風、輔助使用、輸入監控與螢幕錄製權限；macOS 要求時退出再開。使用會議、日曆、相機或 Apple Events 時，系統也可能個別詢問。不要只看 `.permissions.ready` 就宣告四項皆通過。用一段 `qa-` 聽寫確認錄音、快速鍵與貼上；以有權限的螢幕文字或 Annotate 確認錄製；確認會議來源不列入自己、既有 `hex://` 路由開啟的是新 App。以功能驗證 Dropline 能使用原憑證，不印出 token、端點、詞彙或逐字稿。核對原設定／模型、History 舊資料可見、詞彙數量、轉換可執行，及使用者檔案連結未變。登入／登出只在 使用者 方便時檢查；未實測的項目要個別註明。

**待決事項：無。** 驅動程式安裝仍受原簽章條件限制；讓 fork 安裝自己的系統驅動程式是另一個安全決策，不是這次改名的前提。外部設定的修改權、正式替換與系統授權屬於部署步驟，不是實作階段的授權。若上游改變打包內容、相同問題連修兩次仍失敗，或需要上述範圍以外的設計，停下並交回計畫負責人。
