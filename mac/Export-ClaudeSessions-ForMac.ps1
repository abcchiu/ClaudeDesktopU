<#
.SYNOPSIS
  在【Windows 舊電腦】產生給 Mac 用的 Claude Desktop (Code 分頁) 遷移包。
  所有路徑在這裡就轉成 Mac 格式；Mac 上只要執行包裡的 install-on-mac.sh。
.DESCRIPTION
  預設路徑對應（-MacUser bob 為例）：
    C:\Users\<目前帳號>\  ->  /Users/bob/
    其他磁碟 X:\          ->  /Users/bob/WinX/      （例：E:\Projects -> /Users/bob/WinE/Projects）
  可用 -Remap 覆寫，例如把 E:\Projects\ 對應到 /Users/bob/Projects/：
    -Remap @{ 'E:\Projects\' = '/Users/bob/Projects/' }
  不會複製：登入憑證、執行期暫存（cache、debug、daemon、ide、sessions 等）、官方插件商店（Mac 會自動重新下載）。
.EXAMPLE
  .\Export-ClaudeSessions-ForMac.ps1 -MacUser bob -Out D:\claude-mac-pkg
#>
param(
    [Parameter(Mandatory)][string]$MacUser,
    [string]$Out = "$env:USERPROFILE\Desktop\claude-mac-pkg",
    [hashtable]$Remap = @{},
    [string]$ClaudeHome = "$env:USERPROFILE\.claude",
    [string]$SessionsDir = "$env:APPDATA\Claude\claude-code-sessions",
    [string]$ClaudeJson = "$env:USERPROFILE\.claude.json"
)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$macHome = "/Users/$MacUser"
$rc = '/E', '/R:2', '/W:1', '/NFL', '/NDL', '/NJH', '/NJS', '/NP'

# ---------- 路徑轉換 ----------
$map = [ordered]@{}
foreach ($k in $Remap.Keys) { $map[($k -replace '/', '\')] = $Remap[$k] }
$map[$env:USERPROFILE.TrimEnd('\') + '\'] = "$macHome/"
$mapKeys = @($map.Keys | Sort-Object Length -Descending)

function Convert-ToMacPath([string]$p) {
    $w = $p -replace '/', '\'
    foreach ($k in $mapKeys) {
        if ($w.StartsWith($k, [StringComparison]::OrdinalIgnoreCase)) {
            $rest = $w.Substring($k.Length) -replace '\\', '/'
            return ($map[$k].TrimEnd('/') + '/' + $rest).TrimEnd('/')
        }
        if ($w -ieq $k.TrimEnd('\')) { return $map[$k].TrimEnd('/') }
    }
    if ($w -match '^([A-Za-z]):\\?(.*)$') {
        $rest = $Matches[2] -replace '\\', '/'
        return ("$macHome/Win" + $Matches[1].ToUpper() + '/' + $rest).TrimEnd('/')
    }
    return $p
}
function Get-EncodedName([string]$p) { $p -replace '[^a-zA-Z0-9]', '-' }

# 只改寫 "cwd" / "originCwd" 欄位中的 Windows 路徑
$cwdPattern = '"(cwd|originCwd)":"([A-Za-z]:(?:[^"\\]|\\.)*)"'
function Update-CwdFields([string]$text) {
    [regex]::Replace($text, $cwdPattern, {
        param($m)
        $win = $m.Groups[2].Value -replace '\\\\', '\'
        '"' + $m.Groups[1].Value + '":"' + (Convert-ToMacPath $win) + '"'
    })
}
# session 清單用：改寫所有「整個字串值是 Windows 路徑」的欄位，不限欄位名
# （cwd、folderPlace.realPath、gitAnchors.gitRoot、shellFolders 陣列元素等）；字串中間出現的路徑不動
$pathValuePattern = '(?<=[:\[,]\s*")([A-Za-z]:(?:\\\\(?:[^"\\]|\\.)*)?)(?=")'
function Update-PathValues([string]$text) {
    [regex]::Replace($text, $pathValuePattern, {
        param($m)
        Convert-ToMacPath ($m.Groups[1].Value -replace '\\\\', '\')
    })
}
function Update-JsonFile([string]$path, [switch]$AllPaths) {
    $t = [IO.File]::ReadAllText($path, $utf8)
    $n = if ($AllPaths) { Update-PathValues $t } else { Update-CwdFields $t }
    if ($n -ne $t) { [IO.File]::WriteAllText($path, $n, $utf8) }
}

# ---------- 檢查 ----------
if (Get-Process -Name 'claude' -ErrorAction SilentlyContinue) {
    Write-Warning '偵測到 Claude 仍在執行。建議先完全關閉（含系統匣）再打包，避免檔案寫到一半。'
}
if (Test-Path $Out) { throw "$Out 已存在，請指定新的 -Out 或先移除它。" }
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Get-Item -LiteralPath $Out).FullName.TrimEnd('\')   # 轉成完整長路徑

# ---------- 1. .claude（projects 另外處理）----------
Write-Host '1/5 複製 .claude ...'
$xd = 'projects', 'cache', 'debug', 'shell-snapshots', 'daemon', 'ide', 'session-env', 'sessions', 'jobs', 'paste-cache' |
    ForEach-Object { Join-Path $ClaudeHome $_ }
$xd += Join-Path $ClaudeHome 'plugins\marketplaces'
robocopy $ClaudeHome "$Out\dot-claude" @rc /XD @xd /XF .credentials.json daemon.lock daemon.status.json known_marketplaces.json | Out-Null
if ($LASTEXITCODE -ge 8) { throw "複製 .claude 失敗 (robocopy exit $LASTEXITCODE)" }

# settings.json：statusLine 等指令裡的 Windows 家目錄改成 Mac 家目錄；python -> python3（macOS 沒有 python 指令）
$settingsChanged = @()
$sj = "$Out\dot-claude\settings.json"
if (Test-Path $sj) {
    $t = [IO.File]::ReadAllText($sj, $utf8)
    $winHomeFwd = ($env:USERPROFILE -replace '\\', '/') + '/'
    $winHomeEsc = ($env:USERPROFILE -replace '\\', '\\') + '\\'
    $n = $t.Replace($winHomeFwd, "$macHome/").Replace($winHomeEsc, "$macHome/")
    $n = [regex]::Replace($n, '"command":\s*"python ', '"command": "python3 ')
    if ($n -ne $t) { [IO.File]::WriteAllText($sj, $n, $utf8); $settingsChanged += 'settings.json：Windows 家目錄路徑 -> Mac 家目錄；python -> python3' }
}

# ---------- 2. Desktop 側欄清單 ----------
Write-Host '2/5 轉換 Desktop session 清單 ...'
robocopy $SessionsDir "$Out\claude-code-sessions" @rc | Out-Null
if ($LASTEXITCODE -ge 8) { throw "複製 claude-code-sessions 失敗 (robocopy exit $LASTEXITCODE)" }
$metas = Get-ChildItem $SessionsDir -Recurse -File -Filter 'local_*.json' | ForEach-Object {
    try { Get-Content $_.FullName -Raw | ConvertFrom-Json } catch { }
} | Where-Object { $_.cwd }
foreach ($f in Get-ChildItem "$Out\claude-code-sessions" -Recurse -File -Filter '*.json') { Update-JsonFile $f.FullName -AllPaths }

# ---------- 3. projects\<編碼資料夾> -> Mac 編碼名稱（用複製，不改名）----------
Write-Host '3/5 轉換 projects（對話紀錄與 memory）...'
$winPaths = @($metas.cwd)
if (Test-Path $ClaudeJson) {
    try { $winPaths += (Get-Content $ClaudeJson -Raw | ConvertFrom-Json -AsHashtable).projects.Keys } catch { }
}
$dirMap = @{}
foreach ($p in $winPaths) {
    if ($p -match '^[A-Za-z]:') {
        $k = Get-EncodedName ($p -replace '/', '\')
        if (-not $dirMap.ContainsKey($k)) { $dirMap[$k] = $p -replace '/', '\' }
    }
}
$cwdRegex = [regex]'"cwd":"([A-Za-z]:(?:[^"\\]|\\.)*)"'
$rows = @(); $unmapped = @()
foreach ($dir in Get-ChildItem "$ClaudeHome\projects" -Directory) {
    $win = $dirMap[$dir.Name]
    if (-not $win) {
        $first = Get-ChildItem $dir.FullName -Filter '*.jsonl' -File | Select-Object -First 1
        if ($first) {
            $m = $cwdRegex.Match([IO.File]::ReadAllText($first.FullName, $utf8))
            if ($m.Success) {
                $cand = $m.Groups[1].Value -replace '\\\\', '\'
                if ((Get-EncodedName $cand) -eq $dir.Name) { $win = $cand }
            }
        }
    }
    if ($win) {
        $mac = Convert-ToMacPath $win
        $target = Get-EncodedName $mac
    } else {
        $mac = ''; $target = $dir.Name; $unmapped += $dir.Name
    }
    if ($target.Length -gt 200) { Write-Warning "資料夾名超過 200 字元，Mac 上可能對不到：$target" }
    $dest = "$Out\dot-claude\projects\$target"
    robocopy $dir.FullName $dest @rc | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "複製 $($dir.Name) 失敗 (robocopy exit $LASTEXITCODE)" }
    foreach ($j in Get-ChildItem $dest -Recurse -File -Filter '*.jsonl') { Update-JsonFile $j.FullName }
    $rows += [pscustomobject]@{ WindowsPath = $win; MacPath = $mac; Folder = $target }
}

# ---------- 4. 專案資料夾清單與對照表 ----------
Write-Host '4/5 產生路徑清單 ...'
$macDirs = $metas.cwd | Sort-Object -Unique | ForEach-Object { Convert-ToMacPath $_ }
[IO.File]::WriteAllText("$Out\project-dirs.txt", (($macDirs -join "`n") + "`n"), $utf8)
$metas.cwd | Sort-Object -Unique | ForEach-Object {
    [pscustomobject]@{ WindowsPath = $_; MacPath = (Convert-ToMacPath $_); Sessions = @($metas | Where-Object cwd -eq $_).Count }
} | Export-Csv "$Out\paths.csv" -NoTypeInformation -Encoding utf8BOM

# ---------- 5. Mac 安裝腳本與說明 ----------
Write-Host '5/5 寫入 install-on-mac.sh 與 README-MAC.md ...'
$sh = [IO.File]::ReadAllText("$PSScriptRoot\install-on-mac.sh.template", $utf8).Replace('__MACUSER__', $MacUser) -replace "`r`n", "`n"
[IO.File]::WriteAllText("$Out\install-on-mac.sh", $sh, $utf8)

$h = $ClaudeHome
$skipRe = '\\(projects|file-history|backups|cache|debug|shell-snapshots|paste-cache|session-env|sessions|daemon|ide|jobs|downloads|tools|marketplaces)\\'
$winRefs = Get-ChildItem "$Out\dot-claude" -Recurse -File -Include *.json, *.md, *.py, *.ps1, *.sh, *.txt, *.yaml, *.yml -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch $skipRe -and $_.Length -lt 2MB } | ForEach-Object {
        $c = @(Select-String -LiteralPath $_.FullName -Pattern '[A-Za-z]:\\\\|[A-Za-z]:\\[A-Za-z]|[A-Za-z]:/[A-Za-z]|powershell|pwsh|\.exe\b' -AllMatches).Count
        if ($c) { '- `{0}`（{1} 處）' -f $_.FullName.Substring("$Out\dot-claude".Length + 1).Replace('\', '/'), $c }
    }
$readme = [IO.File]::ReadAllText("$PSScriptRoot\README-MAC.md.template", $utf8).
    Replace('__MACUSER__', $MacUser).
    Replace('__DATE__', (Get-Date -Format 'yyyy-MM-dd HH:mm')).
    Replace('__SETTINGS_CHANGES__', $(if ($settingsChanged) { ($settingsChanged | ForEach-Object { "- $_" }) -join "`n" } else { '- （無）' })).
    Replace('__WIN_REFS__', $(if ($winRefs) { $winRefs -join "`n" } else { '- （無）' })).
    Replace('__UNMAPPED__', $(if ($unmapped) { ($unmapped | ForEach-Object { "- ``projects/$_``" }) -join "`n" } else { '- （無）' }))
[IO.File]::WriteAllText("$Out\README-MAC.md", ($readme -replace "`r`n", "`n"), $utf8)

$mb = (Get-ChildItem $Out -Recurse -File | Measure-Object Length -Sum).Sum / 1MB
Write-Host ("完成：{0}（{1:N0} MB）" -f $Out, $mb)
Write-Host ("session {0} 個、專案路徑 {1} 個、projects 資料夾 {2} 個（無法判斷原路徑而保留原名：{3} 個）" -f `
    $metas.Count, @($macDirs).Count, $rows.Count, $unmapped.Count)
Write-Host '下一步：把整個資料夾複製到 Mac，打開 README-MAC.md 照做。'
$global:LASTEXITCODE = 0
