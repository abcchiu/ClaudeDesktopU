#!/bin/bash
# Mac 匯入沙盒測試（在 WSL Ubuntu 以 root 執行）。
# 建立家目錄為 /Users/testuser 的使用者來模擬 Mac；ditto/xattr 用替身，pgrep 用真的。
set -u
SRC="$1"                      # Windows 產生的 macpkg（/mnt/c/...）
PKG=/tmp/macpkg
U=testuser; H=/Users/$U
APP="$H/Library/Application Support/Claude"; SESS="$APP/claude-code-sessions"
PASS=0; FAIL=0
check() { if [ "$2" = "0" ]; then echo "PASS  $1"; PASS=$((PASS+1)); else echo "FAIL  $1 ${3:-}"; FAIL=$((FAIL+1)); fi; }
as_user() { su - "$1" -c "$2"; }

# --- 環境準備 ---
pkill -x Claude 2>/dev/null
userdel -r $U >/dev/null 2>&1; userdel -r otheruser >/dev/null 2>&1; rm -rf /Users
mkdir -p /Users
useradd -m -d $H -s /bin/bash $U
useradd -m -d /home/otheruser -s /bin/bash otheruser
rm -rf $PKG; cp -r "$SRC" $PKG; chmod -R a+rX $PKG
printf '#!/bin/bash\nmkdir -p "$2" && cp -a "$1/." "$2/"\n' > /usr/local/bin/ditto
printf '#!/bin/bash\nexit 0\n' > /usr/local/bin/xattr
chmod +x /usr/local/bin/ditto /usr/local/bin/xattr

# Mac 上已安裝 Claude、已有一個自己的 session 與檔案
as_user $U "mkdir -p '$SESS/acct/org' ~/.claude && echo keep > ~/.claude/mac-only.txt && echo '{\"sessionId\":\"local_mac\",\"cwd\":\"/Users/$U/macproj\"}' > '$SESS/acct/org/local_mac.json'"

# --- M1 帳號不符要拒絕 ---
as_user otheruser "mkdir -p '/home/otheruser/Library/Application Support/Claude'; bash $PKG/install-on-mac.sh --dry-run" >/tmp/m1.txt 2>&1; rc=$?
[ $rc -eq 1 ] && grep -q '是為 /Users/testuser 產生的' /tmp/m1.txt; check "M1 帳號不符會拒絕" $? "rc=$rc"

# --- M2 沒裝/沒開過 Claude Desktop 要拒絕 ---
as_user otheruser "rm -rf ~/Library; bash $PKG/install-on-mac.sh --force" >/tmp/m2.txt 2>&1; rc=$?
[ $rc -eq 1 ] && grep -q '找不到' /tmp/m2.txt && [ ! -d /home/otheruser/.claude/projects ]; check "M2 未安裝 Desktop 會拒絕且不寫入" $? "rc=$rc"

# --- M3 Claude 執行中要拒絕 ---
cp /bin/sleep /tmp/Claude; /tmp/Claude 60 & CP=$!; sleep 1
as_user $U "bash $PKG/install-on-mac.sh" >/tmp/m3.txt 2>&1; rc=$?
kill $CP 2>/dev/null; wait $CP 2>/dev/null
[ $rc -eq 1 ] && grep -q 'Cmd+Q' /tmp/m3.txt && [ ! -d $H/.claude/projects ]; check "M3 Claude 執行中會拒絕且不寫入" $? "rc=$rc"

# --- M4 dry-run 不寫入 ---
before=$(find $H -type f | wc -l)
as_user $U "bash $PKG/install-on-mac.sh --dry-run" >/tmp/m4.txt 2>&1; rc=$?
after=$(find $H -type f | wc -l)
[ $rc -eq 0 ] && [ "$before" = "$after" ] && ! ls -d $H/claude-backup-* >/dev/null 2>&1; check "M4 dry-run 不寫入" $? "rc=$rc 檔案數 $before->$after"

# --- M5 正式還原 ---
as_user $U "bash $PKG/install-on-mac.sh" >/tmp/m5.txt 2>&1; rc=$?
check "M5 正式還原成功結束" $rc "$(tail -3 /tmp/m5.txt)"
tail -4 /tmp/m5.txt | sed 's/^/      /'

# --- 驗證還原結果（用 python3 解析 JSON）---
python3 - "$H" "$SESS" "$U" <<'PY' > /tmp/verify.txt
import json, os, re, sys, glob, pwd
H, SESS, U = sys.argv[1:4]
uid = pwd.getpwnam(U).pw_uid
ok = miss = 0; bad = []
for f in glob.glob(os.path.join(SESS, '**', 'local_*.json'), recursive=True):
    m = json.load(open(f, encoding='utf-8'))
    cwd = m.get('cwd')
    if not cwd or m.get('sessionId') == 'local_mac' or not m.get('cliSessionId'): continue
    if not cwd.startswith(f'/Users/{U}/') or '\\' in cwd: bad.append('格式:' + cwd); continue
    if m.get('originCwd') and m['originCwd'] != cwd: bad.append('origin:' + m['originCwd'])
    if not os.path.isdir(cwd): bad.append('缺資料夾:' + cwd)
    elif os.stat(cwd).st_uid != uid: bad.append('擁有者錯:' + cwd)
    enc = re.sub(r'[^a-zA-Z0-9]', '-', cwd)
    if os.path.isfile(os.path.join(H, '.claude', 'projects', enc, m['cliSessionId'] + '.jsonl')): ok += 1
    else: miss += 1
print('SESS_OK', ok); print('SESS_MISS', miss); print('SESS_BAD', len(bad))
for b in bad[:5]: print('  ', b)
# transcript 不得殘留 Windows 路徑的 cwd
left = 0; total = 0
for f in glob.glob(os.path.join(H, '.claude', 'projects', '**', '*.jsonl'), recursive=True):
    total += 1
    if re.search(r'"(cwd|originCwd)":"[A-Za-z]:', open(f, encoding='utf-8', errors='replace').read()): left += 1
print('JSONL_TOTAL', total); print('JSONL_WINLEFT', left)
# session 清單裡任何「整個值是 Windows 路徑」的欄位（folderPlace、gitAnchors、shellFolders 等）都要改寫
meta_left = 0
for f in glob.glob(os.path.join(SESS, '**', '*.json'), recursive=True):
    if re.search(r'[:\[,]\s*"[A-Za-z]:(\\\\|")', open(f, encoding='utf-8', errors='replace').read()): meta_left += 1
print('META_WINLEFT', meta_left)
# Mac 預設檔案系統不分大小寫：檢查 projects 資料夾名是否只差大小寫
names = os.listdir(os.path.join(H, '.claude', 'projects'))
low = {}
for n in names: low.setdefault(n.lower(), []).append(n)
print('CASE_COLLIDE', sum(1 for v in low.values() if len(v) > 1))
# 所有檔案都屬於該使用者
notown = sum(1 for r, d, fs in os.walk(os.path.join(H, '.claude')) for x in fs if os.stat(os.path.join(r, x)).st_uid != uid)
print('NOT_OWNED', notown)
PY
cat /tmp/verify.txt | sed 's/^/      /'
v() { grep "^$1 " /tmp/verify.txt | awk '{print $2}'; }
[ "$(v SESS_BAD)" = "0" ] && [ "$(v SESS_OK)" -gt 0 ]; check "M5 每個 session 路徑為 Mac 格式、資料夾存在、紀錄對上" $?
[ "$(v JSONL_WINLEFT)" = "0" ]; check "M5 對話紀錄無 Windows 路徑殘留" $?
[ "$(v META_WINLEFT)" = "0" ]; check "M5 session 清單無 Windows 路徑值殘留" $? "殘留 $(v META_WINLEFT) 檔"
[ "$(v JSONL_TOTAL)" = "$(find $PKG/dot-claude/projects -name '*.jsonl' | wc -l)" ]; check "M5 對話紀錄數量與包相同" $?
[ "$(v CASE_COLLIDE)" = "0" ]; check "M5 無大小寫衝突的資料夾（Mac 不分大小寫）" $?
[ "$(v NOT_OWNED)" = "0" ]; check "M5 檔案擁有者正確" $?
[ "$(cat $H/.claude/mac-only.txt)" = "keep" ]; check "M5 Mac 原有檔案保留" $?
grep -q '/Users/testuser/macproj' "$SESS/acct/org/local_mac.json"; check "M5 Mac 原有 session 保留未改" $?
ls -d $H/claude-backup-*/dot-claude/mac-only.txt >/dev/null 2>&1; check "M5 已備份 Mac 原有資料" $?
[ ! -e $H/.claude/.credentials.json ]; check "M5 沒有寫入任何憑證檔" $?
grep -q 'python3 /Users/testuser/.claude/statusline.py' $H/.claude/settings.json; check "M5 settings.json statusLine 已是 Mac 路徑" $?
n=$(find $H/.claude/skills -name '*.sh' ! -perm -u+x | wc -l); [ "$n" = "0" ]; check "M5 skills 內 .sh 都有執行權限" $? "缺 $n 個"
[ -d $H/.claude/rules ] && [ -f $H/.claude/CLAUDE.md ] && [ -d $H/.claude/agents ]; check "M5 CLAUDE.md / rules / agents 已還原" $?

# --- M6 重跑一次（冪等）---
c1=$(find $H/.claude -type f | wc -l)
as_user $U "bash $PKG/install-on-mac.sh" >/tmp/m6.txt 2>&1; rc=$?
c2=$(find $H/.claude -type f | wc -l)
[ $rc -eq 0 ] && [ "$c1" = "$c2" ]; check "M6 重跑不出錯、不產生重複檔案" $? "rc=$rc $c1->$c2"

# --- M7 bash 3.2 相容性（macOS 內建版本）：掃描 3.2 不支援的語法 ---
grep -nE 'declare -A|mapfile|readarray|\$\{[a-zA-Z_]+,,\}|\$\{[a-zA-Z_]+\^\^\}|&>>|\|&|coproc' $PKG/install-on-mac.sh; [ $? -eq 1 ]; check "M7 無 bash 4+ 專屬語法" $?

echo; echo "合計：PASS $PASS / FAIL $FAIL"
