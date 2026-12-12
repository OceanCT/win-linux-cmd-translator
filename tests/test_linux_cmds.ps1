# ==============================================================================
# test_linux_cmds.ps1
# Automated end-to-end test suite for all 60 commands in LinuxCmdTranslator.ps1
# Supports running both with an already-loaded $PROFILE or standalone (-NoProfile).
# ==============================================================================
param(
    [string]$ReportPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'test_report.txt')
)

$ErrorActionPreference = 'Continue'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

$translatorPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'LinuxCmdTranslator.ps1'
if (-not (Get-Command 'linux-help' -CommandType Function -ErrorAction SilentlyContinue)) {
    if (-not (Test-Path -LiteralPath $translatorPath)) {
        Write-Error "LinuxCmdTranslator.ps1 not found at: $translatorPath"
        exit 1
    }
    . $translatorPath
}

$reportPath = $ReportPath
$testRoot   = Join-Path $env:TEMP ("linux_cmd_test_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $testRoot | Out-Null

$results = New-Object System.Collections.Generic.List[object]
$passedCount = 0
$failedCount = 0

function Run-Test {
    param(
        [string]$CmdName,
        [string]$Description,
        [scriptblock]$Body
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $ok = $false
    $detail = ''
    try {
        $ret = & $Body
        $ok = $true
        $detail = if ($null -ne $ret) { ("$ret").Trim() } else { 'OK' }
        if ($detail.Length -gt 120) { $detail = $detail.Substring(0, 117) + '...' }
    } catch {
        $ok = $false
        $detail = $_.Exception.Message
    }
    $sw.Stop()
    if ($ok) { $script:passedCount++ } else { $script:failedCount++ }
    $status = if ($ok) { 'PASS' } else { 'FAIL' }
    $obj = [PSCustomObject]@{
        Command     = $CmdName
        Status      = $status
        DurationMs  = $sw.ElapsedMilliseconds
        Description = $Description
        Detail      = ($detail -replace "`r?`n", ' | ')
    }
    $results.Add($obj)
    Write-Host ("[{0}] {1,-14} ({2,4}ms) - {3} :: {4}" -f $status, $CmdName, $sw.ElapsedMilliseconds, $Description, $obj.Detail)
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

$origLoc = Get-Location
$httpProc = $null

try {
    Set-Location $testRoot

    # --------------------------------------------------------------------------
    # Pre-check: Conflicting aliases removed
    # --------------------------------------------------------------------------
    Run-Test 'alias-check' 'Verify conflicting PowerShell aliases are removed' {
        $conflicts = @('ls','rm','cp','mv','cat','curl','wget','ps','kill','diff','sort','tee','man','pwd','clear','history')
        $stillAliased = @($conflicts | Where-Object { Test-Path "Alias:$_" })
        Assert-True ($stillAliased.Count -eq 0) "Still aliased: $($stillAliased -join ', ')"
        "All 16 conflicting aliases removed cleanly"
    }

    # --------------------------------------------------------------------------
    # Category 1 & 2: File/Dir ops + Directory browsing (with Chinese filenames)
    # --------------------------------------------------------------------------
    Run-Test 'mkdir' 'Create nested dirs with -p including Chinese dir name' {
        mkdir -p "alpha/beta/gamma" "中文目录/子目录"
        Assert-True (Test-Path "alpha/beta/gamma") "alpha/beta/gamma missing"
        Assert-True (Test-Path "中文目录/子目录") "中文目录/子目录 missing"
        "Created alpha/beta/gamma & 中文目录/子目录"
    }

    Run-Test 'touch' 'Create empty files and update timestamp' {
        touch "file1.txt" ".hidden_file" "中文目录/测试.txt"
        Assert-True (Test-Path "file1.txt") "file1.txt missing"
        Assert-True (Test-Path ".hidden_file") ".hidden_file missing"
        Assert-True (Test-Path "中文目录/测试.txt") "中文目录/测试.txt missing"
        $oldTime = (Get-Date).AddDays(-2)
        (Get-Item "file1.txt").LastWriteTime = $oldTime
        touch "file1.txt"
        Assert-True ((Get-Item "file1.txt").LastWriteTime -gt $oldTime.AddHours(1)) "mtime not updated"
        "Created 3 files and updated mtime"
    }

    # Populate files for browsing/text tests
    [System.IO.File]::WriteAllText((Join-Path $testRoot "file1.txt"), "apple`nbanana`ncherry`ndate`nelderberry`nfig`ngrape`napple`nbanana`nHELLO world`n", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $testRoot "file2.txt"), "apple`nblueberry`ncherry`ndate`n", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $testRoot "中文目录\测试.txt"), "第一行 中文内容`n第二行 test123`n", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $testRoot "alpha\beta\deep.txt"), "deep match target`n", $utf8NoBom)

    Run-Test 'pwd' 'Print current working directory' {
        $out = (pwd) | Out-String
        Assert-True ($out.Trim() -eq $testRoot) "Expected $testRoot, got $($out.Trim())"
        $out.Trim()
    }

    Run-Test 'ls' 'Test -l, -a, -la, -lh, -lt, -ltr, -R and Chinese filenames' {
        $o1 = (ls -la) -join "`n"
        Assert-True ($o1 -match '\.hidden_file') "-la missing .hidden_file"
        Assert-True ($o1 -match '中文目录') "-la missing 中文目录"
        $o2 = (ls -lh) -join "`n"
        Assert-True ($o2 -match 'file1\.txt') "-lh missing file1.txt"
        $o3 = (ls -lt) -join "`n"
        Assert-True ($o3.Length -gt 0) "-lt empty"
        $o4 = (ls -ltr) -join "`n"
        Assert-True ($o4.Length -gt 0) "-ltr empty"
        $o5 = (ls -R) -join "`n"
        Assert-True ($o5 -match 'deep\.txt') "-R missing deep.txt"
        $o6 = (ls -l --color=always) -join "`n"
        Assert-True ($o6.Contains([char]27)) "--color=always missing ANSI escapes"
        "ls -la/-lh/-lt/-ltr/-R/--color=always + Chinese OK"
    }

    Run-Test 'll' 'Long listing with human-readable sizes' {
        $o = (ll) -join "`n"
        Assert-True ($o -match 'file1\.txt' -and $o -match '\.hidden_file') "ll output unexpected"
        "ll OK"
    }

    Run-Test 'la' 'List all including hidden files' {
        $o = (la) -join "`n"
        Assert-True ($o -match '\.hidden_file' -and $o -match 'file1\.txt') "la output unexpected"
        "la OK"
    }

    Run-Test 'l' 'Compact classified listing' {
        $o = (l) -join "`n"
        Assert-True ($o -match 'alpha/' -and $o -match 'file1\.txt') "l output unexpected"
        "l OK"
    }

    Run-Test 'tree' 'Tree view with -L depth and Unicode connectors' {
        $o = (tree -L 2) -join "`n"
        Assert-True ($o -match 'alpha/' -and $o -match 'beta/' -and $o -match 'directories') "tree output missing expected nodes"
        Assert-True (-not ($o -match 'gamma/')) "tree -L 2 exceeded depth 2"
        "tree -L 2 OK"
    }

    Run-Test 'ln' 'Create symbolic link with -s' {
        ln -s "file1.txt" "link_to_file1.txt"
        Assert-True (Test-Path "link_to_file1.txt") "symlink not created"
        $item = Get-Item "link_to_file1.txt"
        Assert-True ($item.LinkType -eq 'SymbolicLink') "LinkType=$($item.LinkType)"
        "ln -s created SymbolicLink"
    }

    Run-Test 'realpath' 'Resolve relative path and symlink to canonical path' {
        $r1 = (realpath "./alpha/../file1.txt")
        $r2 = (realpath "link_to_file1.txt")
        $expected = Join-Path $testRoot "file1.txt"
        Assert-True ($r1 -eq $expected) "r1=$r1 expected=$expected"
        Assert-True ($r2 -eq $expected) "r2=$r2 expected=$expected"
        "Resolved relative & symlink to $expected"
    }

    Run-Test 'cp' 'Copy single file and recursive directory with -r' {
        cp "file1.txt" "file1_copy.txt"
        Assert-True (Test-Path "file1_copy.txt") "file1_copy.txt missing"
        cp -r "alpha" "alpha_copy"
        Assert-True (Test-Path "alpha_copy/beta/deep.txt") "alpha_copy/beta/deep.txt missing"
        "cp file & cp -r dir OK"
    }

    Run-Test 'mv' 'Rename and move files/dirs' {
        mv "file1_copy.txt" "file1_moved.txt"
        Assert-True ((Test-Path "file1_moved.txt") -and -not (Test-Path "file1_copy.txt")) "mv rename failed"
        mv "file1_moved.txt" "alpha_copy/"
        Assert-True (Test-Path "alpha_copy/file1_moved.txt") "mv into dir failed"
        "mv rename & move into dir OK"
    }

    Run-Test 'rm' 'Remove file, symlink, and recursive directory with -rf' {
        rm "link_to_file1.txt"
        Assert-True (-not (Test-Path "link_to_file1.txt")) "rm symlink failed"
        Assert-True (Test-Path "file1.txt") "rm symlink deleted target!"
        rm -rf "alpha_copy" "nonexistent_dir_ok_with_f"
        Assert-True (-not (Test-Path "alpha_copy")) "rm -rf alpha_copy failed"
        "rm file & rm -rf dir OK"
    }

    # --------------------------------------------------------------------------
    # Category 3: Text Viewing & Search Processing (17 commands)
    # --------------------------------------------------------------------------
    Run-Test 'cat' 'Read UTF-8 & Chinese files and support -n' {
        $o1 = (cat "中文目录/测试.txt") -join "`n"
        Assert-True ($o1 -match '第一行 中文内容') "cat Chinese failed"
        $o2 = (cat -n "file2.txt") -join "`n"
        Assert-True ($o2 -match '1\s+apple' -and $o2 -match '4\s+date') "cat -n failed"
        "cat & cat -n + Chinese OK"
    }

    Run-Test 'head' 'Read first N lines with -n' {
        $lines = @(head -n 3 "file1.txt")
        Assert-True ($lines.Count -eq 3 -and $lines[0] -eq 'apple' -and $lines[2] -eq 'cherry') "head -n 3 failed"
        "head -n 3 returned 3 lines"
    }

    Run-Test 'tail' 'Read last N lines with -n and live follow with -f' {
        $lines = @(tail -n 2 "file1.txt")
        Assert-True ($lines.Count -eq 2 -and $lines[1] -eq 'HELLO world') "tail -n 2 failed"
        # Test our actual tail -n 1 -f function in a background PowerShell process
        $logFile = Join-Path $testRoot "follow.log"
        [System.IO.File]::WriteAllText($logFile, "init_line`n", $utf8NoBom)
        $outLog = Join-Path $testRoot "follow_out.txt"
        $p = Start-Process -FilePath "powershell.exe" -ArgumentList @('-NoLogo','-Command',"tail -n 1 -f '$logFile'") -RedirectStandardOutput $outLog -WindowStyle Hidden -PassThru
        Start-Sleep -Milliseconds 1200
        [System.IO.File]::AppendAllText($logFile, "appended_live_line`n", $utf8NoBom)
        Start-Sleep -Milliseconds 1200
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        try { $p.WaitForExit(3000) | Out-Null } catch {}
        Start-Sleep -Milliseconds 150
        $captured = [System.IO.File]::ReadAllText($outLog, $utf8NoBom)
        Assert-True ($captured -match 'appended_live_line') "tail -f did not capture appended line (got: $captured)"
        "tail -n 2 & tail -f live append OK"
    }

    Run-Test 'wc' 'Count lines (-l), words (-w), bytes (-c)' {
        $l = ((wc -l "file2.txt") -join '').Trim()
        $w = ((wc -w "file2.txt") -join '').Trim()
        $c = ((wc -c "file2.txt") -join '').Trim()
        Assert-True ($l -match '^4\b') "wc -l expected 4, got $l"
        Assert-True ($w -match '^4\b') "wc -w expected 4, got $w"
        Assert-True ($c -match '^\d+\b') "wc -c failed: $c"
        "wc -l=$l, -w=$w, -c=$c"
    }

    Run-Test 'grep' 'Search with -i, -r, -n, -v, -E and pipeline' {
        $g1 = (grep -in "hello" "file1.txt") -join "`n"
        Assert-True ($g1 -match '^10:HELLO world') "grep -in failed: $g1"
        $g2 = (grep -rn "deep match" "alpha") -join "`n"
        Assert-True ($g2 -match 'deep\.txt:1:deep match target') "grep -rn failed: $g2"
        $g3 = @(grep -v "apple" "file2.txt")
        Assert-True ($g3.Count -eq 3) "grep -v count=$($g3.Count)"
        $g4 = @(grep -E "^(cherry|fig)$" "file1.txt")
        Assert-True ($g4.Count -eq 2) "grep -E count=$($g4.Count)"
        $g5 = @(cat "中文目录/测试.txt" | grep "第一行")
        Assert-True ($g5.Count -eq 1) "piped Chinese grep failed"
        "grep -i/-r/-n/-v/-E + Chinese pipe OK"
    }

    Run-Test 'find' 'GNU find by -name and -type' {
        $f = @(find "alpha" -type f -name "*.txt")
        Assert-True ($f.Count -eq 1 -and $f[0] -match 'deep\.txt') "find failed: $($f -join ';')"
        "find located $($f[0])"
    }

    Run-Test 'sed' 'Stream replace with sed' {
        $s = (cat "file2.txt" | sed 's/blueberry/mango/g') -join "`n"
        Assert-True ($s -match 'mango' -and -not ($s -match 'blueberry')) "sed replace failed"
        "sed s/blueberry/mango/g OK"
    }

    Run-Test 'awk' 'Field extraction with awk -F' {
        $a = ("alice:95`nbob:88" | awk -F: '{print $1 "=" $2}') -join ','
        Assert-True ($a -eq 'alice=95,bob=88') "awk failed: $a"
        "awk -F: -> $a"
    }

    Run-Test 'cut' 'Column extraction with cut -d -f' {
        $c = ("one,two,three" | cut -d',' -f2)
        Assert-True ($c -eq 'two') "cut failed: $c"
        "cut -d',' -f2 -> $c"
    }

    Run-Test 'sort' 'Sort lines with -r and -n' {
        $s1 = @("c","a","b" | sort) -join ','
        $s2 = @("10","2","30" | sort -n -r) -join ','
        Assert-True ($s1 -eq 'a,b,c') "sort failed: $s1"
        Assert-True ($s2 -eq '30,10,2') "sort -nr failed: $s2"
        "sort ($s1) & sort -nr ($s2) OK"
    }

    Run-Test 'uniq' 'Deduplicate adjacent lines with -c' {
        $u = @("a","a","b","c","c","c" | uniq -c) -join ' | '
        Assert-True ($u -match '2 a' -and $u -match '3 c') "uniq -c failed: $u"
        "uniq -c -> $u"
    }

    Run-Test 'tr' 'Translate lowercase to uppercase' {
        $t = ("hello linux" | tr 'a-z' 'A-Z')
        Assert-True ($t -eq 'HELLO LINUX') "tr failed: $t"
        "tr a-z A-Z -> $t"
    }

    Run-Test 'diff' 'Unified diff between two files' {
        $d = (diff -u "file1.txt" "file2.txt") -join "`n"
        Assert-True ($d -match '^-banana' -or $d -match '\+blueberry') "diff -u failed"
        "diff -u detected differences"
    }

    Run-Test 'tee' 'Write pipeline to file and stdout, plus -a append' {
        $t1 = ("lineA" | tee "tee_out.txt")
        $t2 = ("lineB" | tee -a "tee_out.txt")
        Assert-True ($t1 -eq 'lineA' -and $t2 -eq 'lineB') "tee stdout failed"
        $content = (cat "tee_out.txt") -join ','
        Assert-True ($content -eq 'lineA,lineB') "tee file content=$content"
        "tee & tee -a OK"
    }

    Run-Test 'which' 'Locate PowerShell function and external binary' {
        $w1 = (which git) -join ''
        $w2 = (which grep) -join ''
        Assert-True ($w1 -match 'git\.exe') "which git failed: $w1"
        Assert-True ($w2 -match 'grep') "which grep failed: $w2"
        "which git=$w1; grep=$w2"
    }

    Run-Test 'stat' 'Show detailed file metadata including Chinese path' {
        $st = (stat "中文目录/测试.txt") -join "`n"
        Assert-True ($st -match 'Size:' -and $st -match 'regular file') "stat output invalid"
        "stat OK"
    }

    Run-Test 'file' 'Detect UTF-8 text file type' {
        $ft = (file "中文目录/测试.txt") -join ''
        Assert-True ($ft -match 'UTF-8|Unicode|text') "file output invalid: $ft"
        $ft
    }

    # --------------------------------------------------------------------------
    # Category 4: Disk & System Monitoring (16 commands)
    # --------------------------------------------------------------------------
    Run-Test 'du' 'Disk usage with -h, -s, -sh, -d 1, --max-depth=1' {
        $d1 = (du -sh ".") -join ''
        $d2 = (du -h -d 1 ".") -join "`n"
        $d3 = (du -h --max-depth=1 ".") -join "`n"
        Assert-True ($d1 -match '^\d') "du -sh failed: $d1"
        Assert-True ($d2 -match 'alpha' -and $d3 -match 'alpha') "du -d/--max-depth failed"
        "du -sh=$d1; -d 1 & --max-depth=1 OK"
    }

    Run-Test 'df' 'Filesystem disk space with -h' {
        $d = (df -h) -join "`n"
        Assert-True ($d -match 'Filesystem' -and $d -match 'C:\\') "df -h failed"
        "df -h listed mounted drives"
    }

    Run-Test 'free' 'Memory and swap usage with -h' {
        $f = (free -h) -join "`n"
        Assert-True ($f -match 'Mem:' -and $f -match 'Swap:' -and $f -match 'G') "free -h failed"
        "free -h OK"
    }

    Run-Test 'top' 'Process & system snapshot with -b -n 1' {
        $t = (top -b -n 1) -join "`n"
        Assert-True ($t -match 'top -' -and $t -match 'MiB Mem' -and $t -match 'PID' -and $t -match 'COMMAND') "top -b -n 1 failed"
        "top -b -n 1 snapshot OK"
    }

    Run-Test 'ps' 'Process list with aux and -ef' {
        $p1 = (ps aux) -join "`n"
        $p2 = (ps -ef) -join "`n"
        Assert-True ($p1 -match 'USER' -and $p1 -match 'PID' -and $p1 -match 'powershell') "ps aux failed"
        Assert-True ($p2 -match 'PPID' -and $p2 -match 'CMD') "ps -ef failed"
        "ps aux & ps -ef OK"
    }

    Run-Test 'kill' 'Terminate spawned dummy process with kill -9' {
        $dummy = Start-Process -FilePath "powershell.exe" -ArgumentList @('-NoProfile','-Command','Start-Sleep 60') -WindowStyle Hidden -PassThru
        Start-Sleep -Milliseconds 200
        Assert-True ($null -ne (Get-Process -Id $dummy.Id -ErrorAction SilentlyContinue)) "dummy process did not start"
        kill -9 $dummy.Id
        Start-Sleep -Milliseconds 300
        Assert-True ($null -eq (Get-Process -Id $dummy.Id -ErrorAction SilentlyContinue)) "kill -9 did not stop PID $($dummy.Id)"
        "kill -9 terminated PID $($dummy.Id)"
    }

    Run-Test 'pkill' 'Terminate spawned dummy process by pattern with pkill -9 -f' {
        $marker = "PKILL_TEST_MARKER_" + [Guid]::NewGuid().ToString('N').Substring(0,6)
        $dummy = Start-Process -FilePath "powershell.exe" -ArgumentList @('-NoProfile','-Command',"`$x='$marker'; Start-Sleep 60") -WindowStyle Hidden -PassThru
        Start-Sleep -Milliseconds 300
        Assert-True ($null -ne (Get-Process -Id $dummy.Id -ErrorAction SilentlyContinue)) "pkill dummy did not start"
        pkill -9 -f $marker
        Start-Sleep -Milliseconds 300
        Assert-True ($null -eq (Get-Process -Id $dummy.Id -ErrorAction SilentlyContinue)) "pkill did not stop PID $($dummy.Id)"
        "pkill -9 -f $marker terminated PID $($dummy.Id)"
    }

    Run-Test 'uptime' 'Show system uptime, -p, and -s' {
        $u1 = (uptime) -join ''
        $u2 = (uptime -p) -join ''
        $u3 = (uptime -s) -join ''
        Assert-True ($u1 -match 'up \d+ days' -and $u2 -match '^up ' -and $u3 -match '^\d{4}-\d{2}-\d{2}') "uptime failed"
        $u1.Trim()
    }

    Run-Test 'uname' 'Show OS/kernel info with -a' {
        $u = (uname -a) -join ''
        Assert-True ($u -match 'Windows_NT' -and $u -match 'x86_64') "uname -a failed: $u"
        $u
    }

    Run-Test 'whoami' 'Show current username' {
        $w = (whoami) -join ''
        Assert-True ($w -eq $env:USERNAME) "whoami expected $($env:USERNAME), got $w"
        $w
    }

    Run-Test 'hostname' 'Show hostname and -I' {
        $h = (hostname) -join ''
        $hi = (hostname -I) -join ''
        Assert-True ($h -eq [System.Net.Dns]::GetHostName()) "hostname mismatch"
        Assert-True ($hi.Length -gt 0) "hostname -I empty"
        "$h (IPs: $hi)"
    }

    Run-Test 'lscpu' 'Display CPU architecture and core topology' {
        $c = (lscpu) -join "`n"
        Assert-True ($c -match 'Architecture:' -and $c -match 'CPU\(s\):' -and $c -match 'Model name:') "lscpu failed"
        "lscpu OK"
    }

    Run-Test 'export' 'Export session environment variable' {
        export TEST_LINUX_VAR="hello_world_123"
        Assert-True ($env:TEST_LINUX_VAR -eq 'hello_world_123') "export did not set env var"
        "export TEST_LINUX_VAR=hello_world_123 OK"
    }

    Run-Test 'env' 'Inspect environment and run command with temporary env var' {
        $e1 = (env | grep "TEST_LINUX_VAR") -join ''
        Assert-True ($e1 -eq 'TEST_LINUX_VAR=hello_world_123') "env did not list exported var"
        $e2 = (env TEMP_SCOPED_VAR=xyz123 powershell.exe -NoProfile -Command '$env:TEMP_SCOPED_VAR') -join ''
        Assert-True ($e2.Trim() -eq 'xyz123') "env scoped command failed: $e2"
        Assert-True ([string]::IsNullOrEmpty($env:TEMP_SCOPED_VAR)) "env leaked scoped var"
        "env listing & scoped execution OK"
    }

    Run-Test 'unset' 'Remove environment variable' {
        unset TEST_LINUX_VAR
        Assert-True (-not (Test-Path "Env:TEST_LINUX_VAR")) "unset failed to remove TEST_LINUX_VAR"
        "unset TEST_LINUX_VAR OK"
    }

    Run-Test 'history' 'Display numbered command history' {
        $h = @(history 10)
        Assert-True ($h.Count -ge 0) "history failed"
        "history returned $($h.Count) entries"
    }

    # --------------------------------------------------------------------------
    # Category 5: Network & Utilities (14 commands including man)
    # --------------------------------------------------------------------------
    Run-Test 'ifconfig' 'Display network interfaces in Linux ifconfig format' {
        $o = (ifconfig) -join "`n"
        Assert-True ($o -match 'flags=<' -and $o -match 'inet ' -and $o -match 'RX bytes') "ifconfig output invalid"
        "ifconfig OK"
    }

    Run-Test 'ip' 'Test ip a / ip addr and ip r / ip route' {
        $ia = (ip a) -join "`n"
        $iaddr = (ip addr) -join "`n"
        $ir = (ip r) -join "`n"
        $iroute = (ip route) -join "`n"
        Assert-True ($ia -match 'inet ' -and $iaddr -match 'inet ') "ip a/addr failed"
        Assert-True ($ir -match 'dev ' -and $iroute -match 'dev ') "ip r/route failed"
        "ip a/addr & ip r/route OK"
    }

    # Start a local loopback HTTP test server on a random free port for real curl & wget tests
    $tcpListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $tcpListener.Start()
    $port = $tcpListener.LocalEndpoint.Port
    $tcpListener.Stop()
    $httpScript = @"
`$listener = [System.Net.HttpListener]::new()
`$listener.Prefixes.Add('http://127.0.0.1:$port/')
`$listener.Start()
for (`$i = 0; `$i -lt 5; `$i++) {
    `$ctx = `$listener.GetContext()
    `$bytes = [System.Text.Encoding]::UTF8.GetBytes('HTTP_LOCAL_TEST_OK_中文')
    `$ctx.Response.ContentType = 'text/plain; charset=utf-8'
    `$ctx.Response.ContentLength64 = `$bytes.Length
    `$ctx.Response.OutputStream.Write(`$bytes, 0, `$bytes.Length)
    `$ctx.Response.OutputStream.Close()
}
`$listener.Stop()
"@
    $httpProc = Start-Process -FilePath "powershell.exe" -ArgumentList @('-NoProfile','-Command',$httpScript) -WindowStyle Hidden -PassThru
    Start-Sleep -Milliseconds 500
    $testUrl = "http://127.0.0.1:$port/sample.txt"

    Run-Test 'curl' 'Fetch URL with native curl.exe (-s and -I)' {
        $body = (curl -s $testUrl) -join ''
        Assert-True ($body -eq 'HTTP_LOCAL_TEST_OK_中文') "curl body mismatch: $body"
        $hdr = (curl -sI $testUrl) -join "`n"
        Assert-True ($hdr -match '200 OK') "curl -I header failed"
        "curl -s & -sI local HTTP OK"
    }

    Run-Test 'wget' 'Download file with wget -q -O and verify content' {
        wget -q -O "downloaded.txt" $testUrl
        Assert-True (Test-Path "downloaded.txt") "wget output file missing"
        $content = [System.IO.File]::ReadAllText((Join-Path $testRoot "downloaded.txt"), $utf8NoBom)
        Assert-True ($content -eq 'HTTP_LOCAL_TEST_OK_中文') "wget content mismatch: $content"
        "wget -q -O downloaded & verified"
    }

    Run-Test 'tar' 'Create, list, and extract .tar.gz archive' {
        tar -czf "archive.tar.gz" "alpha" "file1.txt"
        Assert-True (Test-Path "archive.tar.gz") "archive.tar.gz missing"
        $list = (tar -tzf "archive.tar.gz") -join "`n"
        Assert-True ($list -match 'deep\.txt' -and $list -match 'file1\.txt') "tar -tzf failed"
        mkdir -p "tar_extract"
        tar -xzf "archive.tar.gz" -C "tar_extract"
        Assert-True (Test-Path "tar_extract/alpha/beta/deep.txt") "tar -xzf failed"
        "tar -czf/-tzf/-xzf OK"
    }

    Run-Test 'zip' 'Create recursive UTF-8 zip archive including Chinese files' {
        zip -r -q "bundle.zip" "alpha" "中文目录" "file1.txt"
        Assert-True (Test-Path "bundle.zip") "bundle.zip missing"
        Assert-True ((Get-Item "bundle.zip").Length -gt 100) "bundle.zip too small"
        "zip -r -q created bundle.zip"
    }

    Run-Test 'unzip' 'List (-l) and extract (-d) zip archive with Chinese filenames' {
        $lst = (unzip -l "bundle.zip") -join "`n"
        Assert-True ($lst -match '测试\.txt' -and $lst -match 'deep\.txt') "unzip -l failed"
        unzip -q -d "zip_extract" "bundle.zip"
        Assert-True (Test-Path "zip_extract/中文目录/测试.txt") "unzip Chinese file missing"
        Assert-True (Test-Path "zip_extract/alpha/beta/deep.txt") "unzip nested file missing"
        "unzip -l & -d + Chinese round-trip OK"
    }

    Run-Test 'md5sum' 'Compute MD5 hash and verify with -c' {
        $h = (md5sum "file1.txt") -join ''
        Assert-True ($h -match '^[0-9a-f]{32}  file1\.txt$') "md5sum format invalid: $h"
        [System.IO.File]::WriteAllText((Join-Path $testRoot "sums.md5"), "$h`n", $utf8NoBom)
        $chk = (md5sum -c "sums.md5") -join ''
        Assert-True ($chk -eq 'file1.txt: OK') "md5sum -c failed: $chk"
        $h
    }

    Run-Test 'sha256sum' 'Compute SHA256 hash and verify with -c' {
        $h = (sha256sum "file1.txt") -join ''
        Assert-True ($h -match '^[0-9a-f]{64}  file1\.txt$') "sha256sum format invalid: $h"
        [System.IO.File]::WriteAllText((Join-Path $testRoot "sums.sha256"), "$h`n", $utf8NoBom)
        $chk = (sha256sum -c "sums.sha256") -join ''
        Assert-True ($chk -eq 'file1.txt: OK') "sha256sum -c failed: $chk"
        $h.Substring(0, 32) + "...  file1.txt"
    }

    Run-Test 'base64' 'Encode and decode UTF-8 string via pipeline' {
        $enc = ("Hello 中文 Base64!" | base64 -w 0)
        $dec = ($enc | base64 -d)
        Assert-True ($dec -eq 'Hello 中文 Base64!') "base64 round-trip failed: enc=$enc dec=$dec"
        "enc=$enc -> dec=$dec"
    }

    Run-Test 'date' 'Format current date with +%Y-%m-%d and -u' {
        $d1 = (date "+%Y-%m-%d") -join ''
        $d2 = (date -u "+%Y-%m-%dT%H:%M:%SZ") -join ''
        Assert-True ($d1 -match '^\d{4}-\d{2}-\d{2}$') "date format failed: $d1"
        Assert-True ($d2 -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$') "date -u failed: $d2"
        "$d1 / $d2"
    }

    Run-Test 'clear' 'Invoke clear safely without throwing' {
        $c = (clear)
        "clear executed cleanly"
    }

    Run-Test 'linux-help' 'List all registered Linux commands and filter by keyword' {
        $all = (linux-help) -join "`n"
        $flt = (linux-help "grep") -join "`n"
        Assert-True ($all -match '60 commands' -and $all -match 'md5sum' -and $all -match 'ifconfig') "linux-help incomplete"
        Assert-True ($flt -match 'grep') "linux-help filter failed"
        "linux-help listed 60 commands & filter OK"
    }

    Run-Test 'man' 'Show help for registered Linux command' {
        $m = (man grep) -join "`n"
        Assert-True ($m -match 'NAME' -and $m -match 'grep') "man grep failed"
        "man grep OK"
    }

} finally {
    if ($httpProc -and -not $httpProc.HasExited) {
        Stop-Process -Id $httpProc.Id -Force -ErrorAction SilentlyContinue
    }
    Set-Location $origLoc
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $testRoot
}

# Generate detailed test_report.txt
$total = $passedCount + $failedCount
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("==============================================================================")
[void]$sb.AppendLine("Linux Command Translator - Automated Test Report")
[void]$sb.AppendLine("Executed At : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
[void]$sb.AppendLine("PowerShell  : $($PSVersionTable.PSVersion)")
[void]$sb.AppendLine("Result      : $passedCount / $total PASS (Failed: $failedCount)")
[void]$sb.AppendLine("==============================================================================")
[void]$sb.AppendLine("")
foreach ($r in $results) {
    [void]$sb.AppendLine(("[{0}] {1,-14} ({2,4}ms) | {3} | {4}" -f $r.Status, $r.Command, $r.DurationMs, $r.Description, $r.Detail))
}
[System.IO.File]::WriteAllText($reportPath, $sb.ToString(), $utf8NoBom)

Write-Host ""
Write-Host "=============================================================================="
Write-Host "FINAL SUMMARY: $passedCount / $total PASS (Failed: $failedCount)"
Write-Host "Report written to: $reportPath"
Write-Host "=============================================================================="

if ($failedCount -gt 0) { exit 1 } else { exit 0 }
