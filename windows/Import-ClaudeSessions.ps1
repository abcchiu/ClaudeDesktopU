<#
.SYNOPSIS
  在【新電腦】還原 Export-ClaudeSessions.ps1 的打包，並可把舊路徑改寫成新電腦的路徑。
.DESCRIPTION
  -Remap 用「前綴對應」改寫路徑，最長的前綴優先。例如舊電腦有 D:、E:，新電腦只有 C:：
    -Remap @{ 'D:\' = 'C:\OldD\'; 'E:\' = 'C:\OldE\'; 'C:\Users\OldName\' = 'C:\Users\NewName\' }
  腳本會：
    1. 備份新電腦現有的 .claude 與 claude-code-sessions
    2. 還原檔案，projects\<資料夾> 依新路徑換名（用複製，不用改名）
    3. 改寫 session metadata 與 transcript 內的 "cwd" / "originCwd" 欄位
    4. 為每個 session 用到的路徑建立資料夾（如果還不存在）
  先加 -DryRun 只看對應結果，不做任何變更。
.EXAMPLE
  .\Import-ClaudeSessions.ps1 -From E:\claude-migrate -Remap @{ 'D:\'='C:\OldD\' } -DryRun
#>
param(
    [Parameter(Mandatory)][string]$From,
    [hashtable]$Remap = @{},
    [switch]$DryRun,
    [switch]$SkipProcessCheck,   # 略過「Claude 是否執行中」檢查（僅供測試）
    [string]$ClaudeHome = "$env:USERPROFILE\.claude",
    [string]$SessionsDir = "$env:APPDATA\Claude\claude-code-sessions"
)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Convert-SessionPath([string]$p) {
    foreach ($k in ($Remap.Keys | Sort-Object Length -Descending)) {
        if ($p.StartsWith($k, [StringComparison]::OrdinalIgnoreCase)) { return $Remap[$k] + $p.Substring($k.Length) }
        if ($p -ieq $k.TrimEnd('\')) { return $Remap[$k].TrimEnd('\') }
    }
    return $p
}
function Get-EncodedName([string]$p) { $p -replace '[^a-zA-Z0-9]', '-' }

# 改寫 JSON 文字中的 "cwd":"..." 與 "originCwd":"..."，其他內容不動
$cwdRegex = [regex]'"(cwd|originCwd)":"((?:[^"\\]|\\.)*)"'
function Update-CwdFields([string]$text) {
    if ($Remap.Count -eq 0) { return $text }
    # 先換成佔位符再換回新路徑，避免新路徑又被較短的前綴重複改寫
    $tokens = @{}; $i = 0
    foreach ($k in ($Remap.Keys | Sort-Object Length -Descending)) {
        $ek = $k -replace '\\', '\\'
        $ev = $Remap[$k] -replace '\\', '\\'
        $tokA = "@@REMAP_A$i@@"; $tokB = "@@REMAP_B$i@@"; $i++
        $tokens[$tokA] = $ev.TrimEnd('\') + '"'
        $tokens[$tokB] = $ev
        foreach ($field in 'cwd', 'originCwd') {
            $pre = '"' + $field + '":"'
            $text = [regex]::Replace($text, [regex]::Escape($pre + $ek.TrimEnd('\') + '"'), $pre + $tokA, 'IgnoreCase')
            $text = [regex]::Replace($text, [regex]::Escape($pre + $ek), $pre + $tokB, 'IgnoreCase')
        }
    }
    foreach ($t in $tokens.Keys) { $text = $text.Replace($t, $tokens[$t]) }
    $text
}

# session 清單用：改寫所有「整個字串值以舊路徑開頭」的欄位，不限欄位名
# （cwd、folderPlace.realPath、gitAnchors.gitRoot、shellFolders 陣列元素等）；字串中間出現的路徑不動
function Update-PathValues([string]$text) {
    if ($Remap.Count -eq 0) { return $text }
    $tokens = @{}; $i = 0
    foreach ($k in ($Remap.Keys | Sort-Object Length -Descending)) {
        $ek = [regex]::Escape(($k -replace '\\', '\\').TrimEnd('\'))
        $ev = $Remap[$k] -replace '\\', '\\'
        $tokA = "@@REMAP_A$i@@"; $tokB = "@@REMAP_B$i@@"; $i++
        $tokens[$tokA] = $ev.TrimEnd('\') + '"'
        $tokens[$tokB] = $ev
        $lead = '(?<=[:\[,]\s*")'
        $text = [regex]::Replace($text, $lead + $ek + '"', $tokA, 'IgnoreCase')
        $text = [regex]::Replace($text, $lead + $ek + '\\\\', $tokB, 'IgnoreCase')
    }
    foreach ($t in $tokens.Keys) { $text = $text.Replace($t, $tokens[$t]) }
    $text
}

# --- 檢查 ---
foreach ($d in "$From\dot-claude", "$From\claude-code-sessions") {
    if (-not (Test-Path $d)) { throw "找不到 $d，請確認 -From 指向 Export 產生的資料夾。" }
}
# 轉成完整長路徑（相對路徑、8.3 短檔名如 COCO_C~1 都會導致後面的路徑對不上）
$From = (Get-Item -LiteralPath $From).FullName.TrimEnd('\')
if (-not $DryRun -and -not $SkipProcessCheck -and (Get-Process -Name 'claude' -ErrorAction SilentlyContinue)) {
    throw '請先完全關閉 Claude Desktop（含系統匣）再執行。'
}

# --- 路徑對應計畫 ---
$metaFiles = Get-ChildItem "$From\claude-code-sessions" -Recurse -File -Filter 'local_*.json'
$oldPaths = $metaFiles | ForEach-Object { try { (Get-Content $_.FullName -Raw | ConvertFrom-Json).cwd } catch { } } |
    Where-Object { $_ } | Sort-Object -Unique
$plan = foreach ($p in $oldPaths) {
    $n = Convert-SessionPath $p
    $drive = [IO.Path]::GetPathRoot($n)
    [pscustomobject]@{ OldPath = $p; NewPath = $n; DriveOK = (Test-Path $drive); TooLong = ((Get-EncodedName $n).Length -gt 200) }
}
$plan | Format-Table -AutoSize
$badDrive = @($plan | Where-Object { -not $_.DriveOK })
if ($badDrive.Count) {
    Write-Warning ("以下 {0} 個路徑的磁碟在這台電腦不存在，請用 -Remap 對應到存在的磁碟：" -f $badDrive.Count)
    $badDrive | ForEach-Object { Write-Warning "  $($_.NewPath)" }
}
if (@($plan | Where-Object TooLong).Count) {
    Write-Warning '有路徑編碼後超過 200 字元，Claude 可能改用帶雜湊的資料夾名，這類 session 可能無法對應。'
}
if ($DryRun) { Write-Host '[DryRun] 未做任何變更。'; return }
if ($badDrive.Count) { throw '仍有不存在的磁碟，已中止。' }

# --- 1. 備份新電腦現況 ---
$bk = "$(Split-Path $ClaudeHome)\claude-backup-$(Get-Date -Format yyyyMMdd-HHmmss)"
New-Item -ItemType Directory -Force $bk | Out-Null
if (Test-Path $ClaudeHome)  { robocopy $ClaudeHome "$bk\dot-claude" /E /R:2 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null }
if (Test-Path $SessionsDir) { robocopy $SessionsDir "$bk\claude-code-sessions" /E /R:2 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null }
Write-Host "已備份新電腦原有設定到 $bk"

# --- 2. 還原 .claude（projects 以外的部分；保留新電腦的 .credentials.json）---
# 不使用資料夾搬移/改名：企業防毒可能讓改名卡住，一律改用複製
$rc = '/E', '/R:2', '/W:1', '/NFL', '/NDL', '/NJH', '/NJS', '/NP'
$srcProj = "$From\dot-claude\projects"
robocopy "$From\dot-claude" $ClaudeHome @rc /XD $srcProj /XF .credentials.json | Out-Null
if ($LASTEXITCODE -ge 8) { throw "還原 .claude 失敗 (robocopy exit $LASTEXITCODE)" }

# --- 3. 還原 projects\<編碼資料夾>：依新路徑換資料夾名，並改寫 transcript 的 cwd ---
$dirMap = @{}
foreach ($p in $oldPaths) { $dirMap[(Get-EncodedName $p)] = Get-EncodedName (Convert-SessionPath $p) }
$renamed = 0
if (Test-Path $srcProj) {
    foreach ($dir in Get-ChildItem $srcProj -Directory) {
        $target = $dirMap[$dir.Name]
        if (-not $target) {
            # 不在 session 清單裡的資料夾：從 transcript 的 cwd 推回原路徑
            $first = Get-ChildItem $dir.FullName -Filter '*.jsonl' -File | Select-Object -First 1
            if ($first) {
                $m = $cwdRegex.Match([IO.File]::ReadAllText($first.FullName, $utf8))
                if ($m.Success) {
                    $orig = $m.Groups[2].Value -replace '\\\\', '\'
                    if ((Get-EncodedName $orig) -eq $dir.Name) { $target = Get-EncodedName (Convert-SessionPath $orig) }
                }
            }
        }
        if (-not $target) { $target = $dir.Name }
        Write-Host "  projects\$($dir.Name) -> $target"
        $dest = "$ClaudeHome\projects\$target"
        robocopy $dir.FullName $dest @rc | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "複製 $($dir.Name) 失敗 (robocopy exit $LASTEXITCODE)" }
        if ($target -ne $dir.Name) { $renamed++ }
        foreach ($j in Get-ChildItem $dest -Recurse -File -Filter '*.jsonl') {
            $t = [IO.File]::ReadAllText($j.FullName, $utf8)
            $n = Update-CwdFields $t
            if ($n -ne $t) { [IO.File]::WriteAllText($j.FullName, $n, $utf8) }
        }
    }
}

# --- 4. 還原 Desktop 側欄清單，並改寫 cwd / originCwd ---
robocopy "$From\claude-code-sessions" $SessionsDir @rc | Out-Null
if ($LASTEXITCODE -ge 8) { throw "還原 claude-code-sessions 失敗 (robocopy exit $LASTEXITCODE)" }
foreach ($mf in $metaFiles) {
    $path = Join-Path $SessionsDir $mf.FullName.Substring("$From\claude-code-sessions".Length)
    $t = [IO.File]::ReadAllText($path, $utf8)
    $n = Update-PathValues $t
    if ($n -ne $t) { [IO.File]::WriteAllText($path, $n, $utf8) }
}

# --- 5. 建立專案資料夾 ---
$created = 0
foreach ($row in $plan) {
    if (-not (Test-Path -LiteralPath $row.NewPath)) {
        New-Item -ItemType Directory -Force -Path $row.NewPath | Out-Null
        $created++
    }
}

Write-Host ("完成：重新命名 projects 資料夾 {0} 個，新建專案資料夾 {1} 個。" -f $renamed, $created)
Write-Host '新建的專案資料夾是空的。需要繼續工作的專案，請把程式碼複製或 git clone 到上表的 NewPath。'
$global:LASTEXITCODE = 0
