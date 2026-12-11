# ClaudeDesktopU

把 **Claude Desktop（Code 分頁）的所有 session** 從一台 Windows 電腦搬到另一台 Windows 電腦或 Mac。專案路徑不同也能搬：腳本會改寫路徑，並在新電腦建立對應的專案資料夾。

> ⚠️ 匯出的遷移包含有**完整的對話紀錄與 memory**，請當成私人資料保管，**不要 commit 到任何 repo**。本 repo 的 `.gitignore` 已排除預設的包名稱。

## 搬了什麼

Claude Desktop 的 session 分兩處存放，兩處都要搬：

| 內容 | Windows 位置 | Mac 位置 |
| --- | --- | --- |
| 對話紀錄、memory、CLAUDE.md、rules、agents、skills、settings | `%USERPROFILE%\.claude\` | `~/.claude/` |
| Desktop 側欄的 session 清單 | `%APPDATA%\Claude\claude-code-sessions\` | `~/Library/Application Support/Claude/claude-code-sessions/` |

對話紀錄放在 `.claude/projects/<編碼後的路徑>/<session id>.jsonl`。資料夾名稱是把專案絕對路徑中英數字以外的字元都換成 `-`，例如 `D:\testApk\app` 會變成 `D--testApk-app`。側欄清單的每個 `local_*.json` 都記錄了 `cwd`（專案路徑）和 `cliSessionId`。所以路徑一變，兩邊都要改寫。

Desktop 新版的 session 清單還會在其他欄位記錄路徑，例如 `folderPlace.realPath`、`gitAnchors.gitRoot`、`gitAnchorsFolderRealpath`，以及 `shellFolders` 陣列。匯入時，session 清單裡凡是整個值就是一個路徑的欄位都會一起改寫；路徑若只出現在一段文字中間，例如摘要，則保持原樣。對話紀錄只改寫 `cwd` 和 `originCwd`。

**不會搬的東西：**
- 登入憑證：新電腦請重新登入。
- 專案的程式碼：請自己複製或 `git clone`。
- 執行期的暫存資料。
- `~/.claude.json` 裡「已信任此資料夾」的紀錄：新電腦第一次開各專案時會再問一次。
- claude.ai 連接器（Gmail、Docs 等）：用同一個帳號登入後會自動出現，不用搬。

## Windows → Windows

```powershell
# 舊電腦（先完全關閉 Claude Desktop，含系統匣）
.\windows\Export-ClaudeSessions.ps1 -Out D:\claude-migrate

# 新電腦（安裝 Claude Desktop、用同一個帳號登入一次後關閉）
# 先預覽路徑對應：
D:\claude-migrate\Import-ClaudeSessions.ps1 -From D:\claude-migrate `
  -Remap @{ 'D:\'='C:\OldD\'; 'E:\'='C:\OldE\'; 'C:\Users\OldName\'='C:\Users\NewName\' } -DryRun
# 確認無誤後，拿掉 -DryRun 正式執行
```

- `-Remap` 是「舊路徑開頭 → 新路徑開頭」，最長的開頭優先。新電腦的路徑跟舊電腦一樣的話，可以省略。
- 匯入前會先把新電腦原有的設定備份到 `<.claude 的上一層>\claude-backup-<時間>`。新電腦的登入憑證會保留。
- 對應到不存在的磁碟時，會列出問題並中止，不會寫入任何東西。

## Windows → Mac

```powershell
# Windows 舊電腦：-MacUser 填 Mac 的帳號名稱
.\mac\Export-ClaudeSessions-ForMac.ps1 -MacUser bob -Out D:\claude-mac-pkg
```

- 預設路徑對應：`C:\Users\<目前帳號>\` 對應到 `/Users/bob/`，其他磁碟 `X:\` 對應到 `/Users/bob/WinX/`。可以用 `-Remap @{ 'E:\Projects\'='/Users/bob/Projects/' }` 覆寫。
- 路徑轉換在 Windows 端就完成了，Mac 上不用安裝 PowerShell。

把整個包複製到 Mac。先安裝 Claude Desktop、登入一次、按 Cmd+Q 結束，然後執行：

```bash
bash ~/Downloads/claude-mac-pkg/install-on-mac.sh --dry-run   # 預覽
bash ~/Downloads/claude-mac-pkg/install-on-mac.sh             # 正式還原
```

包裡的 `README-MAC.md` 會自動列出需要手動確認的項目，例如：
- 含 Windows 路徑或 PowerShell 指令的 rules、skills。
- `settings.json` 被自動修改的地方：status line 改成 Mac 路徑、`python` 改成 `python3`。

## 測試

| 腳本 | 環境 | 涵蓋情境 |
| --- | --- | --- |
| `tests/test-windows.ps1` | Windows、PowerShell 7 | 相同路徑匯入、改路徑並與既有資料合併、`-DryRun`、不存在的磁碟、重跑第二次（共 18 項） |
| `tests/test-mac.sh` | WSL Ubuntu，以 root 執行（模擬家目錄為 `/Users/testuser` 的 Mac） | 帳號不符、未安裝 Desktop、Claude 執行中、`--dry-run`、正式還原、重跑第二次、bash 3.2 相容性（共 19 項） |

```powershell
# Windows 測試：只寫入 %TEMP%\cmt，測完可刪除
.\tests\test-windows.ps1
```

```powershell
# Mac 模擬測試：先產生 MacUser=testuser 的包，再交給 WSL 執行
.\mac\Export-ClaudeSessions-ForMac.ps1 -MacUser testuser -Out $env:TEMP\macpkg
wsl -d <發行版名稱> -u root -- bash -c "tr -d '\r' < /mnt/<tests 路徑>/test-mac.sh > /tmp/t.sh && bash /tmp/t.sh /mnt/<macpkg 路徑>"
```

注意：
- `test-windows.ps1` 的「相同路徑」情境，會在本機補建舊 session 用到、但目前已不存在的專案資料夾（空資料夾），測完會自動刪除。
- `test-mac.sh` 會在 WSL 裡建立並刪除 `testuser`、`otheruser` 兩個使用者，並暫時放置 `ditto`、`xattr` 的替身指令。

## 已知限制

- **以下都是從檔案結構推論的，官方文件沒有記載**：資料夾命名規則、Desktop 的 session 清單位置與格式。Claude Desktop 改版後可能失效。
- **Mac 端沒有在真的 macOS 上驗證過**，只在 WSL 模擬，`ditto`、`xattr` 用替身代替。另外，Mac 上的 session 清單位置是從 Windows 版推論的。
- 路徑編碼後超過 200 字元時，Claude 可能改用帶雜湊的資料夾名，這類 session 可能對不上，腳本會發出警告。
- 已經被 Claude 自動清除對話紀錄的 session，在側欄可能還有標題，但打不開內容。
- 部分公司電腦的防毒或 EDR 會讓批次改名資料夾卡住，所以腳本一律用 `robocopy` 複製，不用改名。

建議遷移後先打開兩三個 session 確認正常。
