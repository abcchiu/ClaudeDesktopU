<#
.SYNOPSIS
  在【舊電腦】打包 Claude Desktop (Code 分頁) 的所有 session，並產出專案路徑清單 paths.csv。
.EXAMPLE
  .\Export-ClaudeSessions.ps1 -Out D:\claude-migrate
#>
param(
    [string]$Out = "$env:USERPROFILE\Desktop\claude-migrate",
    [string]$ClaudeHome = "$env:USERPROFILE\.claude",
    [string]$SessionsDir = "$env:APPDATA\Claude\claude-code-sessions"
)
$ErrorActionPreference = 'Stop'

if (Get-Process -Name 'claude' -ErrorAction SilentlyContinue) {
    Write-Warning '偵測到 Claude 仍在執行。建議先完全關閉（含系統匣）再打包，避免檔案寫到一半。'
}

New-Item -ItemType Directory -Force $Out | Out-Null

# 1. ~/.claude（排除登入憑證、鎖檔、快取）
robocopy $ClaudeHome "$Out\dot-claude" /E /R:1 /W:1 /NFL /NDL /NJH /NP `
    /XF .credentials.json daemon.lock daemon.status.json `
    /XD cache debug shell-snapshots | Out-Null
if ($LASTEXITCODE -ge 8) { throw "複製 .claude 失敗 (robocopy exit $LASTEXITCODE)" }

# 2. Desktop 側欄的 session 清單
robocopy $SessionsDir "$Out\claude-code-sessions" /E /R:1 /W:1 /NFL /NDL /NJH /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "複製 claude-code-sessions 失敗 (robocopy exit $LASTEXITCODE)" }

# 3. 專案路徑清單
$rows = Get-ChildItem $SessionsDir -Recurse -File -Filter 'local_*.json' | ForEach-Object {
    try { Get-Content $_.FullName -Raw | ConvertFrom-Json } catch { }
} | Where-Object { $_.cwd } | Group-Object cwd | ForEach-Object {
    $enc = $_.Name -replace '[^a-zA-Z0-9]', '-'
    $found = @($_.Group | Where-Object { Test-Path "$ClaudeHome\projects\$enc\$($_.cliSessionId).jsonl" }).Count
    [pscustomobject]@{
        OldPath          = $_.Name
        Sessions         = $_.Count
        TranscriptsFound = $found
        ExistsOnThisPC   = Test-Path -LiteralPath $_.Name
    }
} | Sort-Object OldPath
$rows | Export-Csv "$Out\paths.csv" -NoTypeInformation -Encoding UTF8

Copy-Item "$PSScriptRoot\Import-ClaudeSessions.ps1" $Out -ErrorAction SilentlyContinue

$mb = (Get-ChildItem $Out -Recurse -File | Measure-Object Length -Sum).Sum / 1MB
Write-Host ("完成：{0}（{1:N0} MB）" -f $Out, $mb)
Write-Host ("專案路徑 {0} 個；其中 {1} 個已無對話內容（舊 transcript 已被自動清除）。" -f `
    $rows.Count, @($rows | Where-Object { $_.TranscriptsFound -eq 0 }).Count)
Write-Host '注意：本腳本不會複製專案本身的程式碼。需要的專案請另外用 git clone 或複製搬到新電腦。'
$rows | Format-Table -AutoSize
$global:LASTEXITCODE = 0
