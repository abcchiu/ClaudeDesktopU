# Windows 匯入沙盒測試：W1 相同路徑、W2 改路徑＋既有資料、W3 DryRun、W4 不存在的磁碟
$ErrorActionPreference = 'Stop'
$Tools = (Get-Item "$PSScriptRoot\..\windows").FullName
$T = "$env:TEMP\cmt"          # 短路徑，避免路徑長度問題
if (Test-Path $T) { Get-ChildItem $T | Remove-Item -Recurse -Force }
New-Item -ItemType Directory -Force $T | Out-Null
$results = [ordered]@{}
function Check($name, [bool]$cond, $detail = '') { $results[$name] = $(if ($cond) { 'PASS' } else { "FAIL $detail" }) }

function Test-Restore($ch, $sess, $prefixOk) {
    $ok = 0; $bad = @(); $miss = 0
    foreach ($j in Get-ChildItem $sess -Recurse -Filter 'local_*.json') {
        $m = Get-Content $j.FullName -Raw | ConvertFrom-Json
        if (-not $m.cwd) { continue }
        if (-not (& $prefixOk $m.cwd)) { $bad += "未改寫:$($m.cwd)"; continue }
        if ($m.originCwd -and $m.originCwd -ne $m.cwd) { $bad += "originCwd:$($m.originCwd)" }
        if (-not (Test-Path -LiteralPath $m.cwd)) { $bad += "缺資料夾:$($m.cwd)" }
        $tp = "$ch\projects\$($m.cwd -replace '[^a-zA-Z0-9]','-')\$($m.cliSessionId).jsonl"
        if (Test-Path -LiteralPath $tp) { $ok++ } else { $miss++ }
    }
    [pscustomobject]@{ Ok = $ok; Miss = $miss; Bad = $bad }
}

# --- 匯出 ---
Write-Host '匯出中...'
& "$Tools\Export-ClaudeSessions.ps1" -Out "$T\pkg" 6>$null 3>$null | Out-Null
Check 'E1 匯出包存在' ((Test-Path "$T\pkg\dot-claude") -and (Test-Path "$T\pkg\claude-code-sessions") -and (Test-Path "$T\pkg\Import-ClaudeSessions.ps1"))
Check 'E2 匯出包不含憑證' (-not (Test-Path "$T\pkg\dot-claude\.credentials.json"))
$srcJsonl = (Get-ChildItem "$T\pkg\dot-claude\projects" -Recurse -Filter *.jsonl).Count

# --- W1：相同路徑（不 Remap），目標是全新的空環境 ---
# 本機已不存在的專案路徑會被建立成空資料夾，測完要刪掉
$preMissing = @(Get-ChildItem "$T\pkg\claude-code-sessions" -Recurse -Filter 'local_*.json' | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json).cwd } | Where-Object { $_ -and -not (Test-Path -LiteralPath $_) } | Sort-Object -Unique)
Write-Host 'W1...'
& "$T\pkg\Import-ClaudeSessions.ps1" -From "$T\pkg" -SkipProcessCheck -ClaudeHome "$T\w1\.claude" -SessionsDir "$T\w1\sessions" 6>$null 3>$null | Out-Null
$r = Test-Restore "$T\w1\.claude" "$T\w1\sessions" { param($p) $p -match '^[A-Za-z]:\\' }
Check 'W1 session 全部對上' ($r.Bad.Count -eq 0 -and $r.Ok -gt 0) ("ok=$($r.Ok) " + ($r.Bad -join '; '))
Check 'W1 jsonl 數相同' ((Get-ChildItem "$T\w1\.claude\projects" -Recurse -Filter *.jsonl).Count -eq $srcJsonl)
Check 'W1 未複製憑證' (-not (Test-Path "$T\w1\.claude\.credentials.json"))
foreach ($d in $preMissing) { if ((Test-Path -LiteralPath $d) -and -not (Get-ChildItem -LiteralPath $d -Force)) { Remove-Item -LiteralPath $d } }
$results['W1 測試後移除的空資料夾'] = ($preMissing -join ', ')
$results['W1 統計'] = "對上 $($r.Ok)、舊電腦已無紀錄 $($r.Miss)"

# --- W2：改路徑，目標已有資料（含假憑證、既有 session）---
Write-Host 'W2...'
New-Item -ItemType Directory -Force "$T\w2\.claude", "$T\w2\sessions\acct\org" | Out-Null
Set-Content "$T\w2\.claude\.credentials.json" 'NEW-PC-TOKEN'
Set-Content "$T\w2\.claude\new-pc-only.txt" 'keep'
('{"sessionId":"local_newpc","cliSessionId":"x","cwd":"' + ($env:USERPROFILE -replace '\\', '\\') + '\\newpc"}') | Set-Content "$T\w2\sessions\acct\org\local_newpc.json"
$RemapW2 = @{ 'D:\' = "$T\nw\D\"; 'E:\' = "$T\nw\E\"; ($env:USERPROFILE + '\') = "$T\nw\Users\Bob\" }
& "$T\pkg\Import-ClaudeSessions.ps1" -From "$T\pkg" -Remap $RemapW2 -SkipProcessCheck -ClaudeHome "$T\w2\.claude" -SessionsDir "$T\w2\sessions" 6>$null 3>$null | Out-Null
$r = Test-Restore "$T\w2\.claude" "$T\w2\sessions" { param($p) $p.StartsWith("$T\nw\") -or $p -like '*newpc' }
$badNoNew = @($r.Bad | Where-Object { $_ -notmatch 'newpc' })
Check 'W2 session 全部改寫並對上' ($badNoNew.Count -eq 0 -and $r.Ok -gt 0) ("ok=$($r.Ok) " + ($badNoNew -join '; '))
$left = @(Get-ChildItem "$T\w2\.claude\projects" -Recurse -Filter *.jsonl | Where-Object { Select-String -LiteralPath $_.FullName -SimpleMatch -Pattern '"cwd":"D:', '"cwd":"E:', ('"cwd":"' + ($env:USERPROFILE -replace '\\','\\')) -Quiet }).Count
Check 'W2 transcript 無舊路徑殘留' ($left -eq 0) "殘留 $left 檔"
# session 清單裡任何「整個值是舊路徑」的欄位（folderPlace、gitAnchors、shellFolders 等）都要改寫
$homeJ = [regex]::Escape(($env:USERPROFILE -replace '\\', '\\'))
$oldVal = '[:\[,]\s*"(D:\\\\|E:\\\\|' + $homeJ + '(\\\\|"))'
$metaLeft = @(Get-ChildItem "$T\w2\sessions" -Recurse -Filter 'local_*.json' | Where-Object { $_.Name -ne 'local_newpc.json' -and [regex]::IsMatch([IO.File]::ReadAllText($_.FullName), $oldVal, 'IgnoreCase') })
Check 'W2 session 清單無舊路徑值殘留' ($metaLeft.Count -eq 0) ("殘留 $($metaLeft.Count) 檔: " + (($metaLeft | Select-Object -First 3).Name -join ', '))
$newVals = @(Get-ChildItem "$T\w2\sessions" -Recurse -Filter 'local_*.json' | Where-Object { [IO.File]::ReadAllText($_.FullName) -match '"(realPath|gitAnchorsFolderRealpath|gitRoot)":"' }).Count
$results['W2 含新欄位的 session 數'] = "$newVals"
Check 'W2 jsonl 數相同' ((Get-ChildItem "$T\w2\.claude\projects" -Recurse -Filter *.jsonl).Count -eq $srcJsonl)
Check 'W2 新電腦憑證保留' ((Get-Content "$T\w2\.claude\.credentials.json") -eq 'NEW-PC-TOKEN')
Check 'W2 新電腦原有檔案保留' (Test-Path "$T\w2\.claude\new-pc-only.txt")
$newpc = Get-Content "$T\w2\sessions\acct\org\local_newpc.json" -Raw
Check 'W2 新電腦原有 session 未被改寫' ($newpc.Contains(($env:USERPROFILE -replace '\\','\\') + '\\newpc'))
Check 'W2 有建立備份' (@(Get-ChildItem "$T\w2" -Directory -Filter 'claude-backup-*').Count -ge 1)
Check 'W2 備份含原憑證' (@(Get-ChildItem "$T\w2" -Recurse -Filter '.credentials.json' -Force | Where-Object { $_.FullName -like '*claude-backup-*' }).Count -ge 1)

# --- W3：DryRun 不得寫入 ---
Write-Host 'W3...'
& "$T\pkg\Import-ClaudeSessions.ps1" -From "$T\pkg" -Remap $RemapW2 -DryRun -ClaudeHome "$T\w3\.claude" -SessionsDir "$T\w3\sessions" 6>$null 3>$null | Out-Null
Check 'W3 DryRun 無任何寫入' (-not (Test-Path "$T\w3"))

# --- W4：對應到不存在的磁碟要中止 ---
Write-Host 'W4...'
$zFree = -not (Test-Path 'Z:\')
$aborted = $false
try { & "$T\pkg\Import-ClaudeSessions.ps1" -From "$T\pkg" -Remap @{ 'D:\' = 'Z:\X\' } -SkipProcessCheck -ClaudeHome "$T\w4\.claude" -SessionsDir "$T\w4\sessions" 6>$null 3>$null | Out-Null } catch { $aborted = $_.Exception.Message -match '不存在的磁碟' }
Check 'W4 不存在的磁碟會中止且不寫入' ($zFree -and $aborted -and -not (Test-Path "$T\w4")) "Z 可用=$zFree 中止=$aborted"


# --- W5：同一個目標再匯入一次（模擬第一次中斷後重跑）---
Write-Host 'W5...'
$c1 = (Get-ChildItem "$T\w2\.claude" -Recurse -File -Force).Count
$w5err = $null
try { & "$T\pkg\Import-ClaudeSessions.ps1" -From "$T\pkg" -Remap $RemapW2 -SkipProcessCheck -ClaudeHome "$T\w2\.claude" -SessionsDir "$T\w2\sessions" 6>$null 3>$null | Out-Null } catch { $w5err = $_.Exception.Message }
$r5 = Test-Restore "$T\w2\.claude" "$T\w2\sessions" { param($p) $p.StartsWith("$T\nw\") -or $p -like '*newpc' }
$c2 = (Get-ChildItem "$T\w2\.claude" -Recurse -File -Force).Count
Check 'W5 重跑不出錯' (-not $w5err) $w5err
Check 'W5 重跑後結果不變' ($c1 -eq $c2 -and @($r5.Bad | Where-Object { $_ -notmatch 'newpc' }).Count -eq 0) "檔案 $c1->$c2"
Check 'W5 路徑沒有被重複改寫' (@(Get-ChildItem "$T\w2\sessions" -Recurse -Filter 'local_*.json' | Where-Object { Select-String -LiteralPath $_.FullName -SimpleMatch -Pattern 'nw\\D\\nw','nw\\E\\nw' -Quiet }).Count -eq 0)
$results.GetEnumerator() | ForEach-Object { '{0,-28} {1}' -f $_.Key, $_.Value }
