# ==============================================================================
# LinuxCmdTranslator.ps1
# Windows PowerShell 5.1 & PowerShell 7+ Linux Command Translator
# Provides 60 commonly used Linux commands with natural argument parsing,
# UTF-8 / Chinese path support, and light-theme friendly output.
# ==============================================================================

# Ensure UTF-8 locale for GNU tools (Git\usr\bin) and light-friendly LS_COLORS
$env:LC_ALL = 'C.UTF-8'
$env:LANG   = 'C.UTF-8'
if (-not $env:LS_COLORS) {
    $env:LS_COLORS = 'rs=0:di=01;34:ln=01;36:mh=00:pi=33:so=01;35:do=01;35:bd=01;33:cd=01;33:or=01;31:mi=00:su=37;41:sg=30;43:ca=30;41:tw=30;42:ow=34;42:st=37;44:ex=01;32:*.tar=01;31:*.tgz=01;31:*.zip=01;31:*.gz=01;31:*.bz2=01;31:*.xz=01;31:*.7z=01;31:*.png=01;35:*.jpg=01;35:*.jpeg=01;35:*.gif=01;35:*.svg=01;35:*.mp4=01;35:*.mp3=00;36:*.wav=00;36'
}

$script:GitUsrBin = 'C:\Program Files\Git\usr\bin'
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# ==============================================================================
# 1. Safely remove conflicting built-in PowerShell aliases
# ==============================================================================
$script:ConflictingAliases = @(
    'ls', 'rm', 'cp', 'mv', 'cat', 'curl', 'wget', 'ps', 'kill',
    'diff', 'sort', 'tee', 'man', 'pwd', 'clear', 'history'
)
foreach ($aliasName in $script:ConflictingAliases) {
    if (Test-Path "Alias:$aliasName") {
        Remove-Item "Alias:$aliasName" -Force -ErrorAction SilentlyContinue
    }
}

# ==============================================================================
# Internal Helpers
# ==============================================================================
function script:Resolve-LinuxPath {
    param([string]$InputPath)
    if ([string]::IsNullOrWhiteSpace($InputPath)) {
        return (Get-Location).ProviderPath
    }
    if ($InputPath -eq '~') {
        return $HOME
    }
    if ($InputPath.StartsWith('~/') -or $InputPath.StartsWith('~\')) {
        $InputPath = Join-Path $HOME $InputPath.Substring(2)
    }
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($InputPath)
}

function script:Format-HumanBytes {
    param([double]$Bytes)
    if ($Bytes -lt 1024) { return ("{0}B" -f [long]$Bytes) }
    $units = @('K', 'M', 'G', 'T', 'P')
    $val = $Bytes
    $idx = -1
    while ($val -ge 1024 -and $idx -lt ($units.Count - 1)) {
        $val /= 1024.0
        $idx++
    }
    if ($val -ge 100) {
        return ("{0:N0}{1}" -f $val, $units[$idx])
    } else {
        return ("{0:N1}{1}" -f $val, $units[$idx])
    }
}

function script:Get-GitBinPath {
    param([string]$ExeName)
    $p = Join-Path $script:GitUsrBin "$ExeName.exe"
    if (Test-Path $p) { return $p }
    $cmd = Get-Command "$ExeName.exe" -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function script:Format-NativeArgs {
    param([object[]]$RawArgs)
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        return $RawArgs
    }
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($a in $RawArgs) {
        $s = "$a"
        if ($s.Contains('"')) {
            $s = $s -replace '(\\*)"', '$1$1\"'
        }
        $out.Add($s)
    }
    return ,$out.ToArray()
}

# ==============================================================================
# 2. Directory & File Browsing: ls, ll, la, l, pwd, tree, realpath
# ==============================================================================
function global:ls {
    $exe = script:Get-GitBinPath 'ls'
    if (-not $exe) {
        Get-ChildItem @args
        return
    }
    $extra = New-Object System.Collections.Generic.List[string]
    $extra.Add('--show-control-chars')
    $extra.Add('-N')
    $hasColorOpt = $false
    foreach ($a in $args) {
        if ("$a" -like '--color*') { $hasColorOpt = $true; break }
    }
    if (-not $hasColorOpt) {
        if ($MyInvocation.PipelineLength -eq 1 -and -not [Console]::IsOutputRedirected) {
            $extra.Add('--color=always')
        } else {
            $extra.Add('--color=never')
        }
    }
    $allArgs = @($extra.ToArray()) + @($args)
    & $exe @allArgs
}

function global:ll {
    ls -alh @args
}

function global:la {
    ls -lAh @args
}

function global:l {
    ls -CF @args
}

function global:pwd {
    $physical = $false
    foreach ($a in $args) {
        if ("$a" -eq '-P') { $physical = $true }
    }
    $loc = (Get-Location).ProviderPath
    if ($physical) {
        try {
            $item = Get-Item -LiteralPath $loc -ErrorAction Stop
            if ($item.Target) { $loc = $item.Target }
        } catch {}
    }
    Write-Output $loc
}

function global:tree {
    $maxDepth = [int]::MaxValue
    $showAll  = $false
    $dirsOnly = $false
    $targets  = New-Object System.Collections.Generic.List[string]

    for ($i = 0; $i -lt $args.Count; $i++) {
        $a = "$($args[$i])"
        if ($a -eq '-a') { $showAll = $true }
        elseif ($a -eq '-d') { $dirsOnly = $true }
        elseif ($a -eq '-L' -and ($i + 1) -lt $args.Count) {
            $i++
            $maxDepth = [int]$args[$i]
        } elseif ($a -match '^-L(\d+)$') {
            $maxDepth = [int]$Matches[1]
        } elseif ($a -match '^-[ad]+$') {
            if ($a.Contains('a')) { $showAll = $true }
            if ($a.Contains('d')) { $dirsOnly = $true }
        } elseif (-not $a.StartsWith('-')) {
            $targets.Add($a)
        }
    }
    if ($targets.Count -eq 0) { $targets.Add('.') }

    $stats = @{ Dirs = 0; Files = 0 }

    function script:Render-TreeNode {
        param([string]$DirPath, [string]$Prefix, [int]$Depth, [int]$MaxD, [bool]$All, [bool]$OnlyDirs, [hashtable]$CountMap)
        if ($Depth -ge $MaxD) { return }
        $items = @(Get-ChildItem -LiteralPath $DirPath -Force:$All -ErrorAction SilentlyContinue | Sort-Object Name)
        if (-not $All) {
            $items = @($items | Where-Object { -not $_.Name.StartsWith('.') })
        }
        if ($OnlyDirs) {
            $items = @($items | Where-Object { $_.PSIsContainer })
        }
        for ($idx = 0; $idx -lt $items.Count; $idx++) {
            $it = $items[$idx]
            $isLast = ($idx -eq ($items.Count - 1))
            $branch = if ($isLast) { '└── ' } else { '├── ' }
            $nextPrefix = if ($isLast) { "$Prefix    " } else { "$Prefix│   " }
            if ($it.PSIsContainer) {
                $CountMap.Dirs++
                Write-Output ("{0}{1}{2}/" -f $Prefix, $branch, $it.Name)
                script:Render-TreeNode -DirPath $it.FullName -Prefix $nextPrefix -Depth ($Depth + 1) -MaxD $MaxD -All $All -OnlyDirs $OnlyDirs -CountMap $CountMap
            } else {
                $CountMap.Files++
                Write-Output ("{0}{1}{2}" -f $Prefix, $branch, $it.Name)
            }
        }
    }

    foreach ($t in $targets) {
        $resolved = script:Resolve-LinuxPath $t
        if (-not (Test-Path -LiteralPath $resolved)) {
            Write-Error "tree: '$t': No such file or directory"
            continue
        }
        Write-Output $t
        script:Render-TreeNode -DirPath $resolved -Prefix '' -Depth 0 -MaxD $maxDepth -All $showAll -OnlyDirs $dirsOnly -CountMap $stats
    }
    Write-Output ""
    if ($dirsOnly) {
        Write-Output ("{0} directories" -f $stats.Dirs)
    } else {
        Write-Output ("{0} directories, {1} files" -f $stats.Dirs, $stats.Files)
    }
}

function global:realpath {
    if ($args.Count -eq 0) {
        Write-Error "realpath: missing operand"
        return
    }
    foreach ($a in $args) {
        if ("$a".StartsWith('-')) { continue }
        $full = script:Resolve-LinuxPath "$a"
        if (Test-Path -LiteralPath $full) {
            $item = Get-Item -LiteralPath $full -Force -ErrorAction SilentlyContinue
            if ($item -and $item.LinkType -eq 'SymbolicLink' -and $item.Target) {
                $tgt = if ($item.Target -is [array]) { $item.Target[0] } else { $item.Target }
                if ([System.IO.Path]::IsPathRooted($tgt)) {
                    $full = [System.IO.Path]::GetFullPath($tgt)
                } else {
                    $full = [System.IO.Path]::GetFullPath((Join-Path (Split-Path $full -Parent) $tgt))
                }
            } else {
                $full = $item.FullName
            }
        } else {
            $full = [System.IO.Path]::GetFullPath($full)
        }
        Write-Output $full
    }
}

# ==============================================================================
# 3. File & Directory Operations: touch, mkdir, rm, cp, mv, ln
# ==============================================================================
function global:touch {
    $noCreate = $false
    $files = New-Object System.Collections.Generic.List[string]
    foreach ($a in $args) {
        $s = "$a"
        if ($s -eq '-c' -or $s -eq '--no-create') { $noCreate = $true }
        elseif (-not $s.StartsWith('-')) { $files.Add($s) }
    }
    if ($files.Count -eq 0) {
        Write-Error "touch: missing file operand"
        return
    }
    $now = Get-Date
    foreach ($f in $files) {
        $full = script:Resolve-LinuxPath $f
        if (Test-Path -LiteralPath $full) {
            $item = Get-Item -LiteralPath $full -Force
            $item.LastWriteTime = $now
            $item.LastAccessTime = $now
        } elseif (-not $noCreate) {
            $parent = Split-Path -Path $full -Parent
            if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                Write-Error "touch: cannot touch '$f': No such file or directory"
                continue
            }
            [System.IO.File]::Create($full).Dispose()
        }
    }
}

function global:mkdir {
    $parents = $false
    $verbose = $false
    $dirs = New-Object System.Collections.Generic.List[string]
    $endOpts = $false
    foreach ($a in $args) {
        $s = "$a"
        if (-not $endOpts -and $s -eq '--') { $endOpts = $true; continue }
        if (-not $endOpts -and $s.StartsWith('-')) {
            if ($s -eq '--parents') { $parents = $true }
            elseif ($s -eq '--verbose') { $verbose = $true }
            else {
                foreach ($ch in $s.Substring(1).ToCharArray()) {
                    if ($ch -eq 'p') { $parents = $true }
                    elseif ($ch -eq 'v') { $verbose = $true }
                }
            }
        } else {
            $dirs.Add($s)
        }
    }
    if ($dirs.Count -eq 0) {
        Write-Error "mkdir: missing operand"
        return
    }
    foreach ($d in $dirs) {
        $full = script:Resolve-LinuxPath $d
        if (Test-Path -LiteralPath $full) {
            if (-not $parents) {
                Write-Error "mkdir: cannot create directory '$d': File exists"
            }
            continue
        }
        $parent = Split-Path -Path $full -Parent
        if (-not $parents -and $parent -and -not (Test-Path -LiteralPath $parent)) {
            Write-Error "mkdir: cannot create directory '$d': No such file or directory"
            continue
        }
        New-Item -ItemType Directory -Path $full -Force:$parents | Out-Null
        if ($verbose) { Write-Output "mkdir: created directory '$d'" }
    }
}

function global:rm {
    $recursive = $false
    $force     = $false
    $verbose   = $false
    $targets   = New-Object System.Collections.Generic.List[string]
    $endOpts   = $false

    foreach ($a in $args) {
        $s = "$a"
        if (-not $endOpts -and $s -eq '--') { $endOpts = $true; continue }
        if (-not $endOpts -and $s.StartsWith('-')) {
            if ($s -eq '--recursive') { $recursive = $true }
            elseif ($s -eq '--force') { $force = $true }
            elseif ($s -eq '--verbose') { $verbose = $true }
            else {
                foreach ($ch in $s.Substring(1).ToCharArray()) {
                    if ($ch -eq 'r' -or $ch -eq 'R') { $recursive = $true }
                    elseif ($ch -eq 'f') { $force = $true }
                    elseif ($ch -eq 'v') { $verbose = $true }
                }
            }
        } else {
            $targets.Add($s)
        }
    }
    if ($targets.Count -eq 0) {
        if (-not $force) { Write-Error "rm: missing operand" }
        return
    }
    foreach ($t in $targets) {
        $resolvedList = @()
        if ($t -match '[\*\?\[\]]') {
            $resolvedList = @(Get-Item -Path $t -Force -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
        } else {
            $full = script:Resolve-LinuxPath $t
            if (Test-Path -LiteralPath $full) { $resolvedList = @($full) }
        }
        if ($resolvedList.Count -eq 0) {
            if (-not $force) { Write-Error "rm: cannot remove '$t': No such file or directory" }
            continue
        }
        foreach ($p in $resolvedList) {
            $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
            if (-not $item) { continue }
            if ($item.PSIsContainer -and -not $item.LinkType -and -not $recursive) {
                Write-Error "rm: cannot remove '$t': Is a directory"
                continue
            }
            if ($item.LinkType -eq 'SymbolicLink' -and $item.PSIsContainer) {
                [System.IO.Directory]::Delete($p)
            } else {
                Remove-Item -LiteralPath $p -Recurse:$recursive -Force:$force -ErrorAction $(if ($force) { 'SilentlyContinue' } else { 'Continue' })
            }
            if ($verbose) { Write-Output "removed '$p'" }
        }
    }
}

function global:cp {
    $recursive = $false
    $force     = $false
    $verbose   = $false
    $paths     = New-Object System.Collections.Generic.List[string]
    $endOpts   = $false

    foreach ($a in $args) {
        $s = "$a"
        if (-not $endOpts -and $s -eq '--') { $endOpts = $true; continue }
        if (-not $endOpts -and $s.StartsWith('-')) {
            if ($s -eq '--recursive') { $recursive = $true }
            elseif ($s -eq '--force') { $force = $true }
            elseif ($s -eq '--verbose') { $verbose = $true }
            else {
                foreach ($ch in $s.Substring(1).ToCharArray()) {
                    if ($ch -eq 'r' -or $ch -eq 'R' -or $ch -eq 'a') { $recursive = $true }
                    elseif ($ch -eq 'f') { $force = $true }
                    elseif ($ch -eq 'v') { $verbose = $true }
                }
            }
        } else {
            $paths.Add($s)
        }
    }
    if ($paths.Count -lt 2) {
        Write-Error "cp: missing file operand"
        return
    }
    $destArg  = $paths[$paths.Count - 1]
    $destFull = script:Resolve-LinuxPath $destArg
    $destIsDir = (Test-Path -LiteralPath $destFull -PathType Container)
    $sources  = $paths.GetRange(0, $paths.Count - 1)

    if ($sources.Count -gt 1 -and -not $destIsDir) {
        Write-Error "cp: target '$destArg' is not a directory"
        return
    }
    foreach ($srcArg in $sources) {
        $srcItems = if ($srcArg -match '[\*\?\[\]]') {
            @(Get-Item -Path $srcArg -Force -ErrorAction SilentlyContinue)
        } else {
            $sf = script:Resolve-LinuxPath $srcArg
            if (Test-Path -LiteralPath $sf) { @(Get-Item -LiteralPath $sf -Force) } else { @() }
        }
        if ($srcItems.Count -eq 0) {
            Write-Error "cp: cannot stat '$srcArg': No such file or directory"
            continue
        }
        foreach ($si in $srcItems) {
            if ($si.PSIsContainer -and -not $recursive) {
                Write-Error "cp: -r not specified; omitting directory '$srcArg'"
                continue
            }
            $targetPath = if ($destIsDir) { Join-Path $destFull $si.Name } else { $destFull }
            Copy-Item -LiteralPath $si.FullName -Destination $targetPath -Recurse:$recursive -Force
            if ($verbose) { Write-Output "'$($si.FullName)' -> '$targetPath'" }
        }
    }
}

function global:mv {
    $force   = $false
    $noClob  = $false
    $verbose = $false
    $paths   = New-Object System.Collections.Generic.List[string]
    $endOpts = $false

    foreach ($a in $args) {
        $s = "$a"
        if (-not $endOpts -and $s -eq '--') { $endOpts = $true; continue }
        if (-not $endOpts -and $s.StartsWith('-')) {
            if ($s -eq '--force') { $force = $true }
            elseif ($s -eq '--no-clobber') { $noClob = $true }
            elseif ($s -eq '--verbose') { $verbose = $true }
            else {
                foreach ($ch in $s.Substring(1).ToCharArray()) {
                    if ($ch -eq 'f') { $force = $true }
                    elseif ($ch -eq 'n') { $noClob = $true }
                    elseif ($ch -eq 'v') { $verbose = $true }
                }
            }
        } else {
            $paths.Add($s)
        }
    }
    if ($paths.Count -lt 2) {
        Write-Error "mv: missing file operand"
        return
    }
    $destArg   = $paths[$paths.Count - 1]
    $destFull  = script:Resolve-LinuxPath $destArg
    $destIsDir = (Test-Path -LiteralPath $destFull -PathType Container)
    $sources   = $paths.GetRange(0, $paths.Count - 1)

    if ($sources.Count -gt 1 -and -not $destIsDir) {
        Write-Error "mv: target '$destArg' is not a directory"
        return
    }
    foreach ($srcArg in $sources) {
        $srcItems = if ($srcArg -match '[\*\?\[\]]') {
            @(Get-Item -Path $srcArg -Force -ErrorAction SilentlyContinue)
        } else {
            $sf = script:Resolve-LinuxPath $srcArg
            if (Test-Path -LiteralPath $sf) { @(Get-Item -LiteralPath $sf -Force) } else { @() }
        }
        if ($srcItems.Count -eq 0) {
            Write-Error "mv: cannot stat '$srcArg': No such file or directory"
            continue
        }
        foreach ($si in $srcItems) {
            $targetPath = if ($destIsDir) { Join-Path $destFull $si.Name } else { $destFull }
            if ((Test-Path -LiteralPath $targetPath) -and $noClob) { continue }
            Move-Item -LiteralPath $si.FullName -Destination $targetPath -Force
            if ($verbose) { Write-Output "renamed '$($si.FullName)' -> '$targetPath'" }
        }
    }
}

function global:ln {
    $symbolic = $false
    $force    = $false
    $verbose  = $false
    $paths    = New-Object System.Collections.Generic.List[string]
    $endOpts  = $false

    foreach ($a in $args) {
        $s = "$a"
        if (-not $endOpts -and $s -eq '--') { $endOpts = $true; continue }
        if (-not $endOpts -and $s.StartsWith('-')) {
            if ($s -eq '--symbolic') { $symbolic = $true }
            elseif ($s -eq '--force') { $force = $true }
            elseif ($s -eq '--verbose') { $verbose = $true }
            else {
                foreach ($ch in $s.Substring(1).ToCharArray()) {
                    if ($ch -eq 's') { $symbolic = $true }
                    elseif ($ch -eq 'f') { $force = $true }
                    elseif ($ch -eq 'v') { $verbose = $true }
                }
            }
        } else {
            $paths.Add($s)
        }
    }
    if ($paths.Count -lt 2) {
        Write-Error "ln: missing file operand (usage: ln [-s] [-f] TARGET LINK_NAME)"
        return
    }
    $targetRaw = $paths[0]
    $linkRaw   = $paths[1]
    $targetFull = script:Resolve-LinuxPath $targetRaw
    $linkFull   = script:Resolve-LinuxPath $linkRaw

    if (Test-Path -LiteralPath $linkFull -PathType Container) {
        $linkFull = Join-Path $linkFull (Split-Path -Path $targetFull -Leaf)
    }
    if (Test-Path -LiteralPath $linkFull) {
        if ($force) {
            Remove-Item -LiteralPath $linkFull -Force
        } else {
            Write-Error "ln: failed to create link '$linkRaw': File exists"
            return
        }
    }
    if ($symbolic) {
        try {
            New-Item -ItemType SymbolicLink -Path $linkFull -Target $targetFull -ErrorAction Stop | Out-Null
        } catch {
            if (Test-Path -LiteralPath $targetFull -PathType Container) {
                New-Item -ItemType Junction -Path $linkFull -Target $targetFull -ErrorAction Stop | Out-Null
            } else {
                throw
            }
        }
    } else {
        New-Item -ItemType HardLink -Path $linkFull -Target $targetFull -ErrorAction Stop | Out-Null
    }
    if ($verbose) { Write-Output "'$linkFull' -> '$targetFull'" }
}

# ==============================================================================
# 4. Text Viewing, Searching & Processing:
#    cat, head, tail, wc, grep, find, sed, awk, cut, sort, uniq, tr, diff, tee,
#    which, stat, file
# ==============================================================================
function global:cat {
    $exe = script:Get-GitBinPath 'cat'
    if ($exe) {
        if ($MyInvocation.ExpectingInput) { $input | & $exe @args } else { & $exe @args }
    } else {
        if ($MyInvocation.ExpectingInput) { $input } else { Get-Content -Encoding UTF8 @args }
    }
}

function global:head {
    $exe = script:Get-GitBinPath 'head'
    if ($exe) {
        if ($MyInvocation.ExpectingInput) { $input | & $exe @args } else { & $exe @args }
    } else {
        $n = 10
        $files = @()
        for ($i = 0; $i -lt $args.Count; $i++) {
            if ("$($args[$i])" -eq '-n' -and ($i + 1) -lt $args.Count) { $i++; $n = [int]$args[$i] }
            elseif ("$($args[$i])" -match '^-(\d+)$') { $n = [int]$Matches[1] }
            else { $files += $args[$i] }
        }
        if ($MyInvocation.ExpectingInput) { $input | Select-Object -First $n }
        else { Get-Content -Encoding UTF8 -TotalCount $n $files }
    }
}

function global:tail {
    $hasFollow = $false
    $n = 10
    $files = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $args.Count; $i++) {
        $s = "$($args[$i])"
        if ($s -eq '-f' -or $s -eq '--follow') { $hasFollow = $true }
        elseif ($s -eq '-n' -and ($i + 1) -lt $args.Count) { $i++; $n = [int]$args[$i] }
        elseif ($s -match '^-(\d+)$') { $n = [int]$Matches[1] }
        elseif ($s -match '^-n(\d+)$') { $n = [int]$Matches[1] }
        elseif (-not $s.StartsWith('-')) { $files.Add($s) }
    }
    if ($hasFollow -and $files.Count -gt 0) {
        $target = script:Resolve-LinuxPath $files[0]
        Get-Content -LiteralPath $target -Encoding UTF8 -Tail $n -Wait
        return
    }
    $exe = script:Get-GitBinPath 'tail'
    if ($exe) {
        if ($MyInvocation.ExpectingInput) { $input | & $exe @args } else { & $exe @args }
    } else {
        if ($MyInvocation.ExpectingInput) { $input | Select-Object -Last $n }
        else { Get-Content -Encoding UTF8 -Tail $n $files }
    }
}

function global:wc {
    $exe = script:Get-GitBinPath 'wc'
    if ($exe) {
        if ($MyInvocation.ExpectingInput) { $input | & $exe @args } else { & $exe @args }
    } else {
        Write-Error "wc: GNU wc not found"
    }
}

function global:grep {
    $exe = script:Get-GitBinPath 'grep'
    if (-not $exe) {
        Write-Error "grep: GNU grep not found"
        return
    }
    $extra = New-Object System.Collections.Generic.List[string]
    $hasColorOpt = $false
    foreach ($a in $args) {
        if ("$a" -like '--color*') { $hasColorOpt = $true; break }
    }
    if (-not $hasColorOpt) {
        if ($MyInvocation.PipelineLength -eq 1 -and -not [Console]::IsOutputRedirected) {
            $extra.Add('--color=always')
        } else {
            $extra.Add('--color=never')
        }
    }
    $allArgs = @($extra.ToArray()) + @($args)
    if ($MyInvocation.ExpectingInput) { $input | & $exe @allArgs } else { & $exe @allArgs }
}

function global:find {
    $exe = script:Get-GitBinPath 'find'
    if ($exe) {
        $prevMsys = $env:MSYS
        $env:MSYS = if ($prevMsys) { "$prevMsys noglob" } else { 'noglob' }
        try {
            $nArgs = script:Format-NativeArgs $args
            & $exe @nArgs
        } finally {
            $env:MSYS = $prevMsys
        }
    } else {
        Write-Error "find: GNU find not found"
    }
}

function global:sed {
    $exe = script:Get-GitBinPath 'sed'
    if ($exe) {
        $nArgs = script:Format-NativeArgs $args
        if ($MyInvocation.ExpectingInput) { $input | & $exe @nArgs } else { & $exe @nArgs }
    } else {
        Write-Error "sed: GNU sed not found"
    }
}

function global:awk {
    $exe = script:Get-GitBinPath 'awk'
    if ($exe) {
        $nArgs = script:Format-NativeArgs $args
        if ($MyInvocation.ExpectingInput) { $input | & $exe @nArgs } else { & $exe @nArgs }
    } else {
        Write-Error "awk: GNU awk not found"
    }
}

function global:cut {
    $exe = script:Get-GitBinPath 'cut'
    if ($exe) {
        if ($MyInvocation.ExpectingInput) { $input | & $exe @args } else { & $exe @args }
    } else {
        Write-Error "cut: GNU cut not found"
    }
}

function global:sort {
    $exe = script:Get-GitBinPath 'sort'
    if ($exe) {
        if ($MyInvocation.ExpectingInput) { $input | & $exe @args } else { & $exe @args }
    } else {
        if ($MyInvocation.ExpectingInput) { $input | Sort-Object } else { Get-Content @args | Sort-Object }
    }
}

function global:uniq {
    $exe = script:Get-GitBinPath 'uniq'
    if ($exe) {
        if ($MyInvocation.ExpectingInput) { $input | & $exe @args } else { & $exe @args }
    } else {
        if ($MyInvocation.ExpectingInput) { $input | Select-Object -Unique }
    }
}

function global:tr {
    $exe = script:Get-GitBinPath 'tr'
    if ($exe) {
        if ($MyInvocation.ExpectingInput) { $input | & $exe @args } else { & $exe @args }
    } else {
        Write-Error "tr: GNU tr not found"
    }
}

function global:diff {
    $exe = script:Get-GitBinPath 'diff'
    if ($exe) {
        & $exe @args
    } else {
        Write-Error "diff: GNU diff not found"
    }
}

function global:tee {
    $append = $false
    $files  = New-Object System.Collections.Generic.List[string]
    foreach ($a in $args) {
        $s = "$a"
        if ($s -eq '-a' -or $s -eq '--append') { $append = $true }
        elseif (-not $s.StartsWith('-')) { $files.Add((script:Resolve-LinuxPath $s)) }
    }
    $lines = @($input)
    $text  = ($lines -join [Environment]::NewLine)
    if ($lines.Count -gt 0) { $text += [Environment]::NewLine }
    foreach ($f in $files) {
        if ($append) {
            [System.IO.File]::AppendAllText($f, $text, $script:Utf8NoBom)
        } else {
            [System.IO.File]::WriteAllText($f, $text, $script:Utf8NoBom)
        }
    }
    $lines | ForEach-Object { Write-Output $_ }
}

function global:which {
    $showAll = $false
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($a in $args) {
        if ("$a" -eq '-a') { $showAll = $true }
        elseif (-not "$a".StartsWith('-')) { $names.Add("$a") }
    }
    if ($names.Count -eq 0) {
        Write-Error "which: missing command name"
        return
    }
    $exitCode = 0
    foreach ($n in $names) {
        $cmds = @(Get-Command -Name $n -All -ErrorAction SilentlyContinue)
        if ($cmds.Count -eq 0) {
            Write-Error "which: no $n in PATH"
            $exitCode = 1
            continue
        }
        $toShow = if ($showAll) { $cmds } else { @($cmds[0]) }
        foreach ($c in $toShow) {
            if ($c.CommandType -eq 'Application') {
                Write-Output $c.Source
            } elseif ($c.CommandType -eq 'Function') {
                Write-Output ("{0}: PowerShell function" -f $c.Name)
            } elseif ($c.CommandType -eq 'Alias') {
                Write-Output ("{0}: aliased to {1}" -f $c.Name, $c.ResolvedCommandName)
            } else {
                Write-Output ("{0}: {1}" -f $c.Name, $c.CommandType)
            }
        }
    }
    $global:LASTEXITCODE = $exitCode
}

function global:stat {
    $exe = script:Get-GitBinPath 'stat'
    if ($exe) {
        & $exe @args
    } else {
        foreach ($a in $args) {
            if ("$a".StartsWith('-')) { continue }
            $p = script:Resolve-LinuxPath "$a"
            $it = Get-Item -LiteralPath $p -Force
            Write-Output ("  File: {0}`n  Size: {1}`nModify: {2}" -f $it.FullName, $it.Length, $it.LastWriteTime)
        }
    }
}

function global:file {
    $exe = script:Get-GitBinPath 'file'
    if ($exe) {
        & $exe @args
    } else {
        Write-Error "file: GNU file not found"
    }
}

# ==============================================================================
# 5. Disk & System Monitoring:
#    du, df, free, top, ps, kill, pkill, uptime, uname, whoami, hostname,
#    lscpu, env, export, unset, history
# ==============================================================================
function global:du {
    $exe = script:Get-GitBinPath 'du'
    if ($exe) {
        & $exe @args
    } else {
        Write-Error "du: GNU du not found"
    }
}

function global:df {
    $human    = $false
    $showType = $false
    $targets  = New-Object System.Collections.Generic.List[string]
    foreach ($a in $args) {
        $s = "$a"
        if ($s.StartsWith('-')) {
            if ($s.Contains('h')) { $human = $true }
            if ($s.Contains('T')) { $showType = $true }
        } else {
            $targets.Add($s)
        }
    }
    $disks = @(Get-CimInstance -ClassName Win32_LogicalDisk -ErrorAction SilentlyContinue | Where-Object { $_.Size -gt 0 })
    if ($targets.Count -gt 0) {
        $roots = @($targets | ForEach-Object { [System.IO.Path]::GetPathRoot((script:Resolve-LinuxPath $_)).TrimEnd('\').ToUpper() })
        $disks = @($disks | Where-Object { $roots -contains $_.DeviceID.ToUpper() })
    }
    if ($showType) {
        Write-Output ("{0,-16} {1,-8} {2,10} {3,10} {4,10} {5,5} {6}" -f 'Filesystem', 'Type', 'Size', 'Used', 'Avail', 'Use%', 'Mounted on')
    } else {
        Write-Output ("{0,-16} {1,10} {2,10} {3,10} {4,5} {5}" -f 'Filesystem', 'Size', 'Used', 'Avail', 'Use%', 'Mounted on')
    }
    foreach ($d in $disks) {
        $total = [double]$d.Size
        $avail = [double]$d.FreeSpace
        $used  = $total - $avail
        $pct   = if ($total -gt 0) { [math]::Round(($used / $total) * 100) } else { 0 }
        $fs    = if ($d.VolumeName) { "$($d.DeviceID) ($($d.VolumeName))" } else { $d.DeviceID }
        if ($fs.Length -gt 16) { $fs = $fs.Substring(0, 16) }
        $sTot  = if ($human) { script:Format-HumanBytes $total } else { "{0:N0}" -f ($total / 1KB) }
        $sUse  = if ($human) { script:Format-HumanBytes $used }  else { "{0:N0}" -f ($used / 1KB) }
        $sAvl  = if ($human) { script:Format-HumanBytes $avail } else { "{0:N0}" -f ($avail / 1KB) }
        if ($showType) {
            Write-Output ("{0,-16} {1,-8} {2,10} {3,10} {4,10} {5,4}% {6}" -f $fs, $d.FileSystem, $sTot, $sUse, $sAvl, $pct, "$($d.DeviceID)\")
        } else {
            Write-Output ("{0,-16} {1,10} {2,10} {3,10} {4,4}% {5}" -f $fs, $sTot, $sUse, $sAvl, $pct, "$($d.DeviceID)\")
        }
    }
}

function global:free {
    $unit = 'K'
    $human = $false
    foreach ($a in $args) {
        $s = "$a"
        if ($s -eq '-h' -or $s -eq '--human') { $human = $true }
        elseif ($s -eq '-b') { $unit = 'B' }
        elseif ($s -eq '-k') { $unit = 'K' }
        elseif ($s -eq '-m') { $unit = 'M' }
        elseif ($s -eq '-g') { $unit = 'G' }
    }
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $memTotal = [double]$os.TotalVisibleMemorySize * 1024
    $memFree  = [double]$os.FreePhysicalMemory * 1024
    $memUsed  = $memTotal - $memFree

    $virtTotal = [double]$os.TotalVirtualMemorySize * 1024
    $virtFree  = [double]$os.FreeVirtualMemory * 1024
    $swapTotal = [math]::Max([double]0, $virtTotal - $memTotal)
    $swapFree  = [math]::Max([double]0, $virtFree - $memFree)
    $swapUsed  = [math]::Max([double]0, $swapTotal - $swapFree)

    $fmt = {
        param([double]$v)
        if ($human) { return script:Format-HumanBytes $v }
        switch ($unit) {
            'B' { return [string][long]$v }
            'K' { return [string][long]($v / 1KB) }
            'M' { return [string][long]($v / 1MB) }
            'G' { return [string][long]($v / 1GB) }
        }
    }

    Write-Output ("{0,-10} {1,12} {2,12} {3,12} {4,12}" -f '', 'total', 'used', 'free', 'available')
    Write-Output ("{0,-10} {1,12} {2,12} {3,12} {4,12}" -f 'Mem:', (& $fmt $memTotal), (& $fmt $memUsed), (& $fmt $memFree), (& $fmt $memFree))
    Write-Output ("{0,-10} {1,12} {2,12} {3,12} {4,12}" -f 'Swap:', (& $fmt $swapTotal), (& $fmt $swapUsed), (& $fmt $swapFree), '')
}

function global:top {
    $batch      = $false
    $iterations = 0
    $delaySec   = 2
    $sortBy     = 'CPU'
    $limit      = 20

    for ($i = 0; $i -lt $args.Count; $i++) {
        $s = "$($args[$i])"
        if ($s -eq '-b') { $batch = $true }
        elseif ($s -eq '-n' -and ($i + 1) -lt $args.Count) { $i++; $iterations = [int]$args[$i] }
        elseif ($s -match '^-n(\d+)$') { $iterations = [int]$Matches[1] }
        elseif ($s -eq '-d' -and ($i + 1) -lt $args.Count) { $i++; $delaySec = [double]$args[$i] }
        elseif ($s -eq '-m' -or ($s -eq '-o' -and ($i + 1) -lt $args.Count -and "$($args[$i+1])" -match 'mem')) {
            if ($s -eq '-o') { $i++ }
            $sortBy = 'MEM'
        }
        elseif ($s -match '^-bn(\d+)$') { $batch = $true; $iterations = [int]$Matches[1] }
        elseif ($s -match '^-nb$') { $batch = $true }
    }
    if ([Console]::IsOutputRedirected) {
        $batch = $true
        if ($iterations -le 0) { $iterations = 1 }
    }
    if ($batch -and $iterations -le 0) { $iterations = 1 }

    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $totalMemBytes = [double]$os.TotalVisibleMemorySize * 1024.0
    $iter = 0

    while ($true) {
        $iter++
        $now = Get-Date
        $up = $now - $os.LastBootUpTime
        $osCur = Get-CimInstance -ClassName Win32_OperatingSystem
        $freeMemBytes = [double]$osCur.FreePhysicalMemory * 1024.0
        $usedMemBytes = $totalMemBytes - $freeMemBytes
        $cpuLoad = (Get-CimInstance -ClassName Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
        if ($null -eq $cpuLoad) { $cpuLoad = 0 }

        $procs = @(Get-Process -ErrorAction SilentlyContinue)
        $sorted = if ($sortBy -eq 'MEM') {
            $procs | Sort-Object WorkingSet64 -Descending | Select-Object -First $limit
        } else {
            $procs | Sort-Object @{Expression={if ($null -ne $_.CPU) {$_.CPU} else {0}}; Descending=$true} | Select-Object -First $limit
        }

        if (-not $batch) { Clear-Host }
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add(("top - {0} up {1}d {2:D2}:{3:D2},  CPU load: {4:N1}%,  Tasks: {5} total  [sort: {6}]" -f $now.ToString('HH:mm:ss'), [int]$up.TotalDays, $up.Hours, $up.Minutes, $cpuLoad, $procs.Count, $sortBy))
        $lines.Add(("MiB Mem : {0,8:N1} total, {1,8:N1} free, {2,8:N1} used ({3:N1}%)" -f ($totalMemBytes/1MB), ($freeMemBytes/1MB), ($usedMemBytes/1MB), (($usedMemBytes/$totalMemBytes)*100)))
        $lines.Add("")
        $lines.Add(("{0,7} {1,9} {2,9} {3,6} {4,7}  {5}" -f 'PID', 'CPU(s)', 'MEM(MB)', 'MEM%', 'THRDS', 'COMMAND'))
        foreach ($p in $sorted) {
            $cpuVal = if ($null -ne $p.CPU) { [double]$p.CPU } else { 0.0 }
            $memMB  = $p.WorkingSet64 / 1MB
            $memPct = if ($totalMemBytes -gt 0) { ($p.WorkingSet64 / $totalMemBytes) * 100.0 } else { 0.0 }
            $thr    = if ($p.Threads) { $p.Threads.Count } else { 0 }
            $lines.Add(("{0,7} {1,9:N1} {2,9:N1} {3,5:N1}% {4,7}  {5}" -f $p.Id, $cpuVal, $memMB, $memPct, $thr, $p.ProcessName))
        }
        if (-not $batch) {
            $lines.Add("")
            $lines.Add("[Interactive: q=quit, c=sort CPU, m=sort MEM]")
        }
        $lines | ForEach-Object { Write-Output $_ }

        if ($iterations -gt 0 -and $iter -ge $iterations) { break }
        if ($batch) {
            Start-Sleep -Seconds $delaySec
        } else {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while ($sw.Elapsed.TotalSeconds -lt $delaySec) {
                if ([Console]::KeyAvailable) {
                    $key = [Console]::ReadKey($true)
                    if ($key.KeyChar -eq 'q' -or $key.KeyChar -eq 'Q') { return }
                    elseif ($key.KeyChar -eq 'm' -or $key.KeyChar -eq 'M') { $sortBy = 'MEM'; break }
                    elseif ($key.KeyChar -eq 'c' -or $key.KeyChar -eq 'C') { $sortBy = 'CPU'; break }
                }
                Start-Sleep -Milliseconds 100
            }
        }
    }
}

function global:ps {
    $mode = 'default'
    $filterPid = $null
    for ($i = 0; $i -lt $args.Count; $i++) {
        $s = "$($args[$i])"
        if ($s -match '^-?aux$') { $mode = 'aux' }
        elseif ($s -eq '-ef' -or $s -eq '-e' -or $s -eq '-f') { $mode = 'ef' }
        elseif ($s -eq '-p' -and ($i + 1) -lt $args.Count) { $i++; $filterPid = [int]$args[$i] }
    }
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $totalMem = [double]$os.TotalVisibleMemorySize * 1024.0
    $procs = if ($null -ne $filterPid) {
        @(Get-Process -Id $filterPid -ErrorAction SilentlyContinue)
    } else {
        @(Get-Process -ErrorAction SilentlyContinue | Sort-Object Id)
    }

    if ($mode -eq 'ef') {
        $cimProcs = @{}
        Get-CimInstance -ClassName Win32_Process -ErrorAction SilentlyContinue | ForEach-Object { $cimProcs[[int]$_.ProcessId] = $_ }
        Write-Output ("{0,-12} {1,7} {2,7} {3,8}  {4}" -f 'UID', 'PID', 'PPID', 'CPU(s)', 'CMD')
        foreach ($p in $procs) {
            $cp = $cimProcs[$p.Id]
            $ppid = if ($cp) { $cp.ParentProcessId } else { 0 }
            $cmd  = if ($cp -and $cp.CommandLine) { $cp.CommandLine } else { $p.ProcessName }
            $cpu  = if ($null -ne $p.CPU) { "{0:N1}" -f $p.CPU } else { "0.0" }
            Write-Output ("{0,-12} {1,7} {2,7} {3,8}  {4}" -f $env:USERNAME, $p.Id, $ppid, $cpu, $cmd)
        }
    } else {
        Write-Output ("{0,-12} {1,7} {2,8} {3,6} {4,9} {5,8}  {6}" -f 'USER', 'PID', 'CPU(s)', '%MEM', 'RSS(MB)', 'START', 'COMMAND')
        foreach ($p in $procs) {
            $cpu = if ($null -ne $p.CPU) { "{0:N1}" -f $p.CPU } else { "0.0" }
            $memPct = if ($totalMem -gt 0) { ($p.WorkingSet64 / $totalMem) * 100.0 } else { 0.0 }
            $rssMB  = $p.WorkingSet64 / 1MB
            $start  = try { $p.StartTime.ToString('HH:mm') } catch { '     ' }
            $cmd    = if ($p.Path) { $p.Path } else { $p.ProcessName }
            Write-Output ("{0,-12} {1,7} {2,8} {3,5:N1}% {4,9:N1} {5,8}  {6}" -f $env:USERNAME, $p.Id, $cpu, $memPct, $rssMB, $start, $cmd)
        }
    }
}

function global:kill {
    $force = $false
    $pids  = New-Object System.Collections.Generic.List[int]
    foreach ($a in $args) {
        $s = "$a"
        if ($s -eq '-l') {
            Write-Output " 1) SIGHUP   2) SIGINT   9) SIGKILL  15) SIGTERM"
            return
        } elseif ($s -in @('-9', '-KILL', '-SIGKILL')) {
            $force = $true
        } elseif ($s -in @('-15', '-TERM', '-SIGTERM')) {
            $force = $false
        } elseif ($s -eq '-s') {
            continue
        } elseif ($s -match '^\d+$') {
            $pids.Add([int]$s)
        }
    }
    if ($pids.Count -eq 0) {
        Write-Error "kill: usage: kill [-9|-15] <pid> [...]"
        return
    }
    foreach ($procId in $pids) {
        try {
            Stop-Process -Id $procId -Force:$force -ErrorAction Stop
        } catch {
            Write-Error "kill: ($procId) - $($_.Exception.Message)"
        }
    }
}

function global:pkill {
    $force    = $false
    $fullCmd  = $false
    $ignCase  = $false
    $pattern  = $null

    foreach ($a in $args) {
        $s = "$a"
        if ($s -in @('-9', '-KILL', '-SIGKILL')) { $force = $true }
        elseif ($s -eq '-f') { $fullCmd = $true }
        elseif ($s -eq '-i') { $ignCase = $true }
        elseif (-not $s.StartsWith('-')) { $pattern = $s }
    }
    if (-not $pattern) {
        Write-Error "pkill: missing process pattern"
        return
    }
    $matched = @()
    if ($fullCmd) {
        $matched = @(Get-CimInstance -ClassName Win32_Process | Where-Object {
            $txt = "$($_.Name) $($_.CommandLine)"
            if ($ignCase) { $txt -imatch $pattern } else { $txt -cmatch $pattern }
        } | Select-Object -ExpandProperty ProcessId)
    } else {
        $matched = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
            if ($ignCase) { $_.ProcessName -imatch $pattern } else { $_.ProcessName -cmatch $pattern }
        } | Select-Object -ExpandProperty Id)
    }
    $matched = @($matched | Where-Object { $_ -ne $PID })
    foreach ($procId in $matched) {
        Stop-Process -Id $procId -Force:$force -ErrorAction SilentlyContinue
    }
}

function global:uptime {
    $pretty = $false
    $since  = $false
    foreach ($a in $args) {
        if ("$a" -eq '-p' -or "$a" -eq '--pretty') { $pretty = $true }
        elseif ("$a" -eq '-s' -or "$a" -eq '--since') { $since = $true }
    }
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $boot = $os.LastBootUpTime
    $up = (Get-Date) - $boot
    if ($since) {
        Write-Output $boot.ToString('yyyy-MM-dd HH:mm:ss')
        return
    }
    if ($pretty) {
        Write-Output ("up {0} days, {1} hours, {2} minutes" -f [int]$up.TotalDays, $up.Hours, $up.Minutes)
        return
    }
    $cpuLoad = (Get-CimInstance -ClassName Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
    if ($null -eq $cpuLoad) { $cpuLoad = 0 }
    Write-Output (" {0} up {1} days, {2:D2}:{3:D2},  1 user,  CPU load: {4:N1}%" -f (Get-Date).ToString('HH:mm:ss'), [int]$up.TotalDays, $up.Hours, $up.Minutes, $cpuLoad)
}

function global:uname {
    $showS = $false; $showN = $false; $showR = $false; $showV = $false; $showM = $false; $showO = $false
    if ($args.Count -eq 0) { $showS = $true }
    foreach ($a in $args) {
        $s = "$a"
        if ($s -eq '-a' -or $s -eq '--all') {
            $showS = $showN = $showR = $showV = $showM = $showO = $true
        } elseif ($s.StartsWith('-')) {
            foreach ($ch in $s.Substring(1).ToCharArray()) {
                switch ($ch) {
                    's' { $showS = $true }
                    'n' { $showN = $true }
                    'r' { $showR = $true }
                    'v' { $showV = $true }
                    'm' { $showM = $true }
                    'o' { $showO = $true }
                }
            }
        }
    }
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $arch = if ([Environment]::Is64BitOperatingSystem) { 'x86_64' } else { 'x86' }
    $parts = New-Object System.Collections.Generic.List[string]
    if ($showS) { $parts.Add('Windows_NT') }
    if ($showN) { $parts.Add([System.Net.Dns]::GetHostName()) }
    if ($showR) { $parts.Add($os.Version) }
    if ($showV) { $parts.Add($os.Caption.Trim()) }
    if ($showM) { $parts.Add($arch) }
    if ($showO) { $parts.Add('Windows') }
    Write-Output ($parts -join ' ')
}

function global:whoami {
    Write-Output ([Environment]::UserName)
}

function global:hostname {
    $showIp = $false
    foreach ($a in $args) {
        if ("$a" -eq '-I' -or "$a" -eq '-i') { $showIp = $true }
    }
    if ($showIp) {
        $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -ne '127.0.0.1' -and $_.IPAddress -notlike '169.254.*' } | Select-Object -ExpandProperty IPAddress)
        Write-Output ($ips -join ' ')
    } else {
        Write-Output ([System.Net.Dns]::GetHostName())
    }
}

function global:lscpu {
    $cpus = @(Get-CimInstance -ClassName Win32_Processor)
    $first = $cpus[0]
    $arch = if ([Environment]::Is64BitOperatingSystem) { 'x86_64' } else { 'x86' }
    $totalLogical = ($cpus | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
    $totalCores   = ($cpus | Measure-Object -Property NumberOfCores -Sum).Sum
    $sockets      = $cpus.Count
    $threadsPerCore = if ($totalCores -gt 0) { [int]($totalLogical / $totalCores) } else { 1 }

    Write-Output ("{0,-24} {1}" -f 'Architecture:', $arch)
    Write-Output ("{0,-24} {1}" -f 'CPU op-mode(s):', $(if ($arch -eq 'x86_64') { '32-bit, 64-bit' } else { '32-bit' }))
    Write-Output ("{0,-24} {1}" -f 'CPU(s):', $totalLogical)
    Write-Output ("{0,-24} {1}" -f 'Thread(s) per core:', $threadsPerCore)
    Write-Output ("{0,-24} {1}" -f 'Core(s) per socket:', ($totalCores / [math]::Max(1, $sockets)))
    Write-Output ("{0,-24} {1}" -f 'Socket(s):', $sockets)
    Write-Output ("{0,-24} {1}" -f 'Vendor ID:', $first.Manufacturer)
    Write-Output ("{0,-24} {1}" -f 'Model name:', $first.Name.Trim())
    Write-Output ("{0,-24} {1}" -f 'CPU max MHz:', $first.MaxClockSpeed)
    Write-Output ("{0,-24} {1} KiB" -f 'L2 cache:', $first.L2CacheSize)
    Write-Output ("{0,-24} {1} KiB" -f 'L3 cache:', $first.L3CacheSize)
}

function global:env {
    if ($args.Count -eq 0) {
        Get-ChildItem Env: | Sort-Object Name | ForEach-Object { Write-Output ("{0}={1}" -f $_.Name, $_.Value) }
        return
    }
    $saved = @{}
    $cmdIdx = -1
    for ($i = 0; $i -lt $args.Count; $i++) {
        $s = "$($args[$i])"
        if ($s -eq '-u' -and ($i + 1) -lt $args.Count) {
            $i++
            $k = "$($args[$i])"
            $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
            [Environment]::SetEnvironmentVariable($k, $null, 'Process')
        } elseif ($s -match '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
            $k = $Matches[1]; $v = $Matches[2]
            $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
            [Environment]::SetEnvironmentVariable($k, $v, 'Process')
        } else {
            $cmdIdx = $i
            break
        }
    }
    try {
        if ($cmdIdx -ge 0) {
            $cmdName = "$($args[$cmdIdx])"
            $cmdArgs = if ($cmdIdx + 1 -lt $args.Count) { @($args[($cmdIdx + 1)..($args.Count - 1)]) } else { @() }
            & $cmdName @cmdArgs
        } else {
            Get-ChildItem Env: | Sort-Object Name | ForEach-Object { Write-Output ("{0}={1}" -f $_.Name, $_.Value) }
        }
    } finally {
        foreach ($kv in $saved.GetEnumerator()) {
            [Environment]::SetEnvironmentVariable($kv.Key, $kv.Value, 'Process')
        }
    }
}

function global:export {
    if ($args.Count -eq 0) {
        Get-ChildItem Env: | Sort-Object Name | ForEach-Object { Write-Output ("declare -x {0}=`"{1}`"" -f $_.Name, $_.Value) }
        return
    }
    foreach ($a in $args) {
        $s = "$a"
        if ($s -match '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
            $k = $Matches[1]
            $v = $Matches[2]
            if (($v.StartsWith('"') -and $v.EndsWith('"')) -or ($v.StartsWith("'") -and $v.EndsWith("'"))) {
                if ($v.Length -ge 2) { $v = $v.Substring(1, $v.Length - 2) }
            }
            [Environment]::SetEnvironmentVariable($k, $v, 'Process')
        }
    }
}

function global:unset {
    foreach ($a in $args) {
        $s = "$a"
        if ($s.StartsWith('-')) { continue }
        if (Test-Path "Env:$s") {
            Remove-Item "Env:$s" -ErrorAction SilentlyContinue
        }
        if (Test-Path "Variable:Global:$s") {
            Remove-Variable -Name $s -Scope Global -ErrorAction SilentlyContinue
        }
    }
}

function global:history {
    $count = $null
    $clear = $false
    foreach ($a in $args) {
        $s = "$a"
        if ($s -eq '-c') { $clear = $true }
        elseif ($s -match '^\d+$') { $count = [int]$s }
    }
    if ($clear) {
        Clear-History -ErrorAction SilentlyContinue
        return
    }
    $lines = New-Object System.Collections.Generic.List[string]
    try {
        $histPath = (Get-PSReadLineOption -ErrorAction Stop).HistorySavePath
        if ($histPath -and (Test-Path $histPath)) {
            foreach ($l in (Get-Content -LiteralPath $histPath -Encoding UTF8 -ErrorAction SilentlyContinue)) {
                $lines.Add($l)
            }
        }
    } catch {}
    if ($lines.Count -eq 0) {
        foreach ($h in (Get-History -ErrorAction SilentlyContinue)) {
            $lines.Add($h.CommandLine)
        }
    }
    $startIdx = 0
    if ($null -ne $count -and $count -lt $lines.Count) {
        $startIdx = $lines.Count - $count
    }
    for ($i = $startIdx; $i -lt $lines.Count; $i++) {
        Write-Output ("{0,5}  {1}" -f ($i + 1), $lines[$i])
    }
}

# ==============================================================================
# 6. Network & Utilities:
#    ifconfig, ip, curl, wget, tar, zip, unzip, md5sum, sha256sum, base64,
#    date, clear, linux-help, man
# ==============================================================================
function global:ifconfig {
    $filterIf = if ($args.Count -gt 0 -and -not "$($args[0])".StartsWith('-')) { "$($args[0])" } else { $null }
    $nics = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
    foreach ($nic in $nics) {
        if ($filterIf -and $nic.Name -ne $filterIf) { continue }
        $props = $nic.GetIPProperties()
        $status = if ($nic.OperationalStatus -eq 'Up') { 'UP,RUNNING' } else { 'DOWN' }
        $mtu = try { $props.GetIPv4Properties().Mtu } catch { 1500 }
        $mac = ($nic.GetPhysicalAddress().GetAddressBytes() | ForEach-Object { $_.ToString('x2') }) -join ':'
        $stats = $nic.GetIPv4Statistics()

        Write-Output ("{0}: flags=<{1}>  mtu {2}" -f $nic.Name, $status, $mtu)
        foreach ($ua in $props.UnicastAddresses) {
            if ($ua.Address.AddressFamily -eq 'InterNetwork') {
                Write-Output ("        inet {0}  netmask {1}" -f $ua.Address.IPAddressToString, $ua.IPv4Mask)
            } elseif ($ua.Address.AddressFamily -eq 'InterNetworkV6') {
                Write-Output ("        inet6 {0}  prefixlen {1}" -f $ua.Address.IPAddressToString, $ua.PrefixLength)
            }
        }
        if ($mac) { Write-Output ("        ether {0}" -f $mac) }
        Write-Output ("        RX bytes {0} ({1})  TX bytes {2} ({3})" -f $stats.BytesReceived, (script:Format-HumanBytes $stats.BytesReceived), $stats.BytesSent, (script:Format-HumanBytes $stats.BytesSent))
        Write-Output ""
    }
}

function global:ip {
    $sub = if ($args.Count -gt 0) { "$($args[0])".ToLower() } else { 'help' }
    if ($sub -in @('a', 'addr', 'address')) {
        $nics = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
        $idx = 1
        foreach ($nic in $nics) {
            $props = $nic.GetIPProperties()
            $state = if ($nic.OperationalStatus -eq 'Up') { 'UP' } else { 'DOWN' }
            $mtu = try { $props.GetIPv4Properties().Mtu } catch { 1500 }
            $mac = ($nic.GetPhysicalAddress().GetAddressBytes() | ForEach-Object { $_.ToString('x2') }) -join ':'
            Write-Output ("{0}: {1}: <{2}> mtu {3} state {2}" -f $idx, $nic.Name, $state, $mtu)
            if ($mac) { Write-Output ("    link/ether {0}" -f $mac) }
            foreach ($ua in $props.UnicastAddresses) {
                if ($ua.Address.AddressFamily -eq 'InterNetwork') {
                    Write-Output ("    inet {0}/{1}" -f $ua.Address.IPAddressToString, $ua.PrefixLength)
                } elseif ($ua.Address.AddressFamily -eq 'InterNetworkV6') {
                    Write-Output ("    inet6 {0}/{1}" -f $ua.Address.IPAddressToString, $ua.PrefixLength)
                }
            }
            $idx++
        }
    } elseif ($sub -in @('r', 'route')) {
        $routes = @(Get-NetRoute -ErrorAction SilentlyContinue | Sort-Object RouteMetric, DestinationPrefix)
        foreach ($r in $routes) {
            $dest = if ($r.DestinationPrefix -in @('0.0.0.0/0', '::/0')) { 'default' } else { $r.DestinationPrefix }
            $via  = if ($r.NextHop -notin @('0.0.0.0', '::')) { "via $($r.NextHop) " } else { '' }
            Write-Output ("{0} {1}dev {2} metric {3}" -f $dest, $via, $r.InterfaceAlias, $r.RouteMetric)
        }
    } elseif ($sub -in @('l', 'link')) {
        $nics = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
        $idx = 1
        foreach ($nic in $nics) {
            $state = if ($nic.OperationalStatus -eq 'Up') { 'UP' } else { 'DOWN' }
            $mac = ($nic.GetPhysicalAddress().GetAddressBytes() | ForEach-Object { $_.ToString('x2') }) -join ':'
            Write-Output ("{0}: {1}: state {2} link/ether {3}" -f $idx, $nic.Name, $state, $mac)
            $idx++
        }
    } else {
        Write-Output "Usage: ip [ a | addr | r | route | l | link ]"
    }
}

function global:curl {
    $curlExe = "$env:SystemRoot\System32\curl.exe"
    if (-not (Test-Path $curlExe)) { $curlExe = (Get-Command curl.exe -ErrorAction SilentlyContinue).Source }
    & $curlExe @args
}

function global:wget {
    $outFile = $null
    $outDir  = $null
    $quiet   = $false
    $spider  = $false
    $cont    = $false
    $urls    = New-Object System.Collections.Generic.List[string]

    for ($i = 0; $i -lt $args.Count; $i++) {
        $s = "$($args[$i])"
        if ($s -eq '--version') {
            Write-Output "wget (PowerShell curl-backed LinuxCmdTranslator 1.0)"
            return
        } elseif ($s -eq '-O' -and ($i + 1) -lt $args.Count) { $i++; $outFile = "$($args[$i])" }
        elseif ($s -eq '-P' -and ($i + 1) -lt $args.Count) { $i++; $outDir = "$($args[$i])" }
        elseif ($s -eq '-q' -or $s -eq '--quiet') { $quiet = $true }
        elseif ($s -eq '--spider') { $spider = $true }
        elseif ($s -eq '-c' -or $s -eq '--continue') { $cont = $true }
        elseif (-not $s.StartsWith('-')) { $urls.Add($s) }
    }
    if ($urls.Count -eq 0) {
        Write-Error "wget: missing URL"
        return
    }
    $curlExe = "$env:SystemRoot\System32\curl.exe"
    foreach ($u in $urls) {
        $cArgs = New-Object System.Collections.Generic.List[string]
        $cArgs.Add('-fL')
        if ($quiet) { $cArgs.Add('-sS') }
        if ($cont) { $cArgs.Add('-C'); $cArgs.Add('-') }
        if ($spider) {
            $cArgs.Add('-I')
            $cArgs.Add($u)
            & $curlExe @($cArgs.ToArray())
            continue
        }
        if ($outFile -eq '-') {
            $cArgs.Add('-sS')
            $cArgs.Add($u)
            & $curlExe @($cArgs.ToArray())
        } else {
            $dest = $outFile
            if (-not $dest) {
                $uri = [System.Uri]$u
                $leaf = [System.IO.Path]::GetFileName($uri.LocalPath)
                if ([string]::IsNullOrWhiteSpace($leaf)) { $leaf = 'index.html' }
                $dest = if ($outDir) { Join-Path (script:Resolve-LinuxPath $outDir) $leaf } else { script:Resolve-LinuxPath $leaf }
            } else {
                $dest = script:Resolve-LinuxPath $dest
            }
            $cArgs.Add('-o')
            $cArgs.Add($dest)
            $cArgs.Add($u)
            & $curlExe @($cArgs.ToArray())
            if (-not $quiet -and $LASTEXITCODE -eq 0) {
                Write-Output "Saved to: $dest"
            }
        }
    }
}

function global:tar {
    $tarExe = "$env:SystemRoot\System32\tar.exe"
    if (-not (Test-Path $tarExe)) { $tarExe = script:Get-GitBinPath 'tar' }
    & $tarExe @args
}

function global:zip {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $recursive = $false
    $quiet     = $false
    $junkPaths = $false
    $positional = New-Object System.Collections.Generic.List[string]

    foreach ($a in $args) {
        $s = "$a"
        if ($s.StartsWith('-')) {
            foreach ($ch in $s.Substring(1).ToCharArray()) {
                if ($ch -eq 'r') { $recursive = $true }
                elseif ($ch -eq 'q') { $quiet = $true }
                elseif ($ch -eq 'j') { $junkPaths = $true }
            }
        } else {
            $positional.Add($s)
        }
    }
    if ($positional.Count -lt 2) {
        Write-Error "zip: usage: zip [-r] [-q] archive.zip file1 [file2 ...]"
        return
    }
    $archiveArg = $positional[0]
    if (-not $archiveArg.ToLower().EndsWith('.zip')) { $archiveArg += '.zip' }
    $archivePath = script:Resolve-LinuxPath $archiveArg
    if (Test-Path -LiteralPath $archivePath) { Remove-Item -LiteralPath $archivePath -Force }

    $cwd = (Get-Location).ProviderPath.TrimEnd('\')
    $zipArchive = [System.IO.Compression.ZipFile]::Open($archivePath, [System.IO.Compression.ZipArchiveMode]::Create, $script:Utf8NoBom)
    try {
        for ($i = 1; $i -lt $positional.Count; $i++) {
            $src = script:Resolve-LinuxPath $positional[$i]
            if (-not (Test-Path -LiteralPath $src)) {
                Write-Error "zip: '$($positional[$i])': No such file or directory"
                continue
            }
            $item = Get-Item -LiteralPath $src -Force
            $filesToAdd = if ($item.PSIsContainer) {
                if ($recursive) { @(Get-ChildItem -LiteralPath $item.FullName -Recurse -File -Force) } else { @() }
            } else {
                @($item)
            }
            foreach ($f in $filesToAdd) {
                $entryName = if ($junkPaths) {
                    $f.Name
                } elseif ($f.FullName.StartsWith($cwd + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $f.FullName.Substring($cwd.Length + 1).Replace('\', '/')
                } else {
                    $f.Name
                }
                [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zipArchive, $f.FullName, $entryName, [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
                if (-not $quiet) { Write-Output "  adding: $entryName" }
            }
        }
    } finally {
        $zipArchive.Dispose()
    }
}

function global:unzip {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $destDir = (Get-Location).ProviderPath
    $listOnly = $false
    $quiet    = $false
    $archive  = $null

    for ($i = 0; $i -lt $args.Count; $i++) {
        $s = "$($args[$i])"
        if ($s -eq '-d' -and ($i + 1) -lt $args.Count) { $i++; $destDir = script:Resolve-LinuxPath "$($args[$i])" }
        elseif ($s -eq '-l') { $listOnly = $true }
        elseif ($s -eq '-q') { $quiet = $true }
        elseif ($s -eq '-o') { }
        elseif (-not $s.StartsWith('-') -and -not $archive) { $archive = script:Resolve-LinuxPath $s }
    }
    if (-not $archive -or -not (Test-Path -LiteralPath $archive)) {
        Write-Error "unzip: cannot find archive '$archive'"
        return
    }

    $zipArchive = [System.IO.Compression.ZipFile]::Open($archive, [System.IO.Compression.ZipArchiveMode]::Read, $script:Utf8NoBom)
    try {
        if ($listOnly) {
            Write-Output ("Archive:  {0}" -f $archive)
            Write-Output ("{0,10}  {1,-19}  {2}" -f 'Length', 'Date/Time', 'Name')
            Write-Output ("{0,10}  {1,-19}  {2}" -f '---------', '-------------------', '----')
            foreach ($e in $zipArchive.Entries) {
                Write-Output ("{0,10}  {1,-19}  {2}" -f $e.Length, $e.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'), $e.FullName)
            }
            return
        }
        New-Item -ItemType Directory -Force -Path $destDir | Out-Null
        foreach ($e in $zipArchive.Entries) {
            $rel = $e.FullName.Replace('/', '\').TrimStart('\')
            if ([string]::IsNullOrWhiteSpace($rel)) { continue }
            $outPath = Join-Path $destDir $rel
            if ($e.FullName.EndsWith('/')) {
                New-Item -ItemType Directory -Force -Path $outPath | Out-Null
            } else {
                $parent = Split-Path -Path $outPath -Parent
                if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                    New-Item -ItemType Directory -Force -Path $parent | Out-Null
                }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $outPath, $true)
                if (-not $quiet) { Write-Output "  inflating: $outPath" }
            }
        }
    } finally {
        $zipArchive.Dispose()
    }
}

function script:Invoke-HashSum {
    param([string]$Algorithm, [object[]]$RawArgs, [object[]]$PipeLines, [bool]$HasPipe)
    $checkMode = $false
    $files = New-Object System.Collections.Generic.List[string]
    foreach ($a in $RawArgs) {
        $s = "$a"
        if ($s -eq '-c' -or $s -eq '--check') { $checkMode = $true }
        elseif (-not $s.StartsWith('-')) { $files.Add($s) }
    }
    if ($checkMode) {
        $allOk = $true
        foreach ($f in $files) {
            $full = script:Resolve-LinuxPath $f
            foreach ($line in (Get-Content -LiteralPath $full -Encoding UTF8)) {
                if ($line -match '^([0-9a-fA-F]+)\s+(.+)$') {
                    $expected = $Matches[1].ToLower()
                    $target = $Matches[2].Trim()
                    $tFull = script:Resolve-LinuxPath $target
                    $actual = (Get-FileHash -LiteralPath $tFull -Algorithm $Algorithm).Hash.ToLower()
                    if ($actual -eq $expected) {
                        Write-Output ("{0}: OK" -f $target)
                    } else {
                        Write-Output ("{0}: FAILED" -f $target)
                        $allOk = $false
                    }
                }
            }
        }
        $global:LASTEXITCODE = if ($allOk) { 0 } else { 1 }
        return
    }
    if ($files.Count -eq 0 -and $HasPipe) {
        $text = ($PipeLines -join "`n")
        if ($PipeLines.Count -gt 0) { $text += "`n" }
        $bytes = $script:Utf8NoBom.GetBytes($text)
        $hasher = [System.Security.Cryptography.HashAlgorithm]::Create($Algorithm)
        $hash = ($hasher.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join ''
        Write-Output ("{0}  -" -f $hash)
        return
    }
    foreach ($f in $files) {
        $full = script:Resolve-LinuxPath $f
        if (-not (Test-Path -LiteralPath $full)) {
            Write-Error ("{0}sum: {1}: No such file or directory" -f $Algorithm.ToLower(), $f)
            continue
        }
        $h = (Get-FileHash -LiteralPath $full -Algorithm $Algorithm).Hash.ToLower()
        Write-Output ("{0}  {1}" -f $h, $f)
    }
}

function global:md5sum {
    $pipe = if ($MyInvocation.ExpectingInput) { @($input) } else { @() }
    script:Invoke-HashSum -Algorithm 'MD5' -RawArgs $args -PipeLines $pipe -HasPipe $MyInvocation.ExpectingInput
}

function global:sha256sum {
    $pipe = if ($MyInvocation.ExpectingInput) { @($input) } else { @() }
    script:Invoke-HashSum -Algorithm 'SHA256' -RawArgs $args -PipeLines $pipe -HasPipe $MyInvocation.ExpectingInput
}

function global:base64 {
    $decode = $false
    $wrap   = 76
    $files  = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $args.Count; $i++) {
        $s = "$($args[$i])"
        if ($s -eq '-d' -or $s -eq '--decode') { $decode = $true }
        elseif ($s -eq '-w' -and ($i + 1) -lt $args.Count) { $i++; $wrap = [int]$args[$i] }
        elseif ($s -match '^-w(\d+)$') { $wrap = [int]$Matches[1] }
        elseif (-not $s.StartsWith('-')) { $files.Add($s) }
    }
    if ($decode) {
        $b64 = if ($files.Count -gt 0) {
            [System.IO.File]::ReadAllText((script:Resolve-LinuxPath $files[0]), $script:Utf8NoBom)
        } else {
            (@($input) -join '')
        }
        $clean = ($b64 -replace '\s+', '')
        $bytes = [Convert]::FromBase64String($clean)
        $decoded = $script:Utf8NoBom.GetString($bytes).TrimEnd("`r", "`n")
        Write-Output $decoded
    } else {
        $bytes = if ($files.Count -gt 0) {
            [System.IO.File]::ReadAllBytes((script:Resolve-LinuxPath $files[0]))
        } else {
            $txt = (@($input) -join "`n")
            $script:Utf8NoBom.GetBytes($txt)
        }
        $encoded = [Convert]::ToBase64String($bytes)
        if ($wrap -gt 0 -and $encoded.Length -gt $wrap) {
            for ($pos = 0; $pos -lt $encoded.Length; $pos += $wrap) {
                $len = [math]::Min($wrap, $encoded.Length - $pos)
                Write-Output $encoded.Substring($pos, $len)
            }
        } else {
            Write-Output $encoded
        }
    }
}

function global:date {
    $exe = script:Get-GitBinPath 'date'
    if ($exe) {
        & $exe @args
    } else {
        Write-Output (Get-Date).ToString('ddd MMM dd HH:mm:ss zzz yyyy')
    }
}

function global:clear {
    if (-not [Console]::IsOutputRedirected) {
        Clear-Host
    } else {
        Write-Output "$([char]27)[2J$([char]27)[H"
    }
}

$script:LinuxHelpRegistry = @(
    @{ Cat = '目录与文件浏览'; Cmd = 'ls';         Usage = 'ls [-l|-a|-la|-lh|-lt|-ltr|-R] [path]  彩色列出文件与目录' },
    @{ Cat = '目录与文件浏览'; Cmd = 'll';         Usage = 'll [path]                              长格式+人类可读大小列出全部文件' },
    @{ Cat = '目录与文件浏览'; Cmd = 'la';         Usage = 'la [path]                              列出含隐藏文件（不含 . / ..）' },
    @{ Cat = '目录与文件浏览'; Cmd = 'l';          Usage = 'l [path]                               紧凑分类列出目录内容' },
    @{ Cat = '目录与文件浏览'; Cmd = 'pwd';        Usage = 'pwd [-P]                               打印当前工作目录路径' },
    @{ Cat = '目录与文件浏览'; Cmd = 'tree';       Usage = 'tree [-L depth] [-a] [-d] [path]       以树形结构展示目录' },
    @{ Cat = '目录与文件浏览'; Cmd = 'realpath';   Usage = 'realpath <path> [...]                  解析规范化绝对路径' },

    @{ Cat = '文件与目录操作'; Cmd = 'touch';      Usage = 'touch [-c] <file> [...]                创建空文件或更新时间戳' },
    @{ Cat = '文件与目录操作'; Cmd = 'mkdir';      Usage = 'mkdir [-p] [-v] <dir> [...]            创建目录（-p 递归创建）' },
    @{ Cat = '文件与目录操作'; Cmd = 'rm';         Usage = 'rm [-r|-f|-rf|-v] <target> [...]       删除文件或目录' },
    @{ Cat = '文件与目录操作'; Cmd = 'cp';         Usage = 'cp [-r|-f|-v] <src>... <dst>           复制文件或目录' },
    @{ Cat = '文件与目录操作'; Cmd = 'mv';         Usage = 'mv [-f|-n|-v] <src>... <dst>           移动或重命名文件/目录' },
    @{ Cat = '文件与目录操作'; Cmd = 'ln';         Usage = 'ln [-s] [-f] <target> <link>           创建符号链接或硬链接' },

    @{ Cat = '文本查看与处理'; Cmd = 'cat';        Usage = 'cat [-n] <file> [...]                  查看/连接文件内容' },
    @{ Cat = '文本查看与处理'; Cmd = 'head';       Usage = 'head [-n N] <file>                     查看文件前 N 行' },
    @{ Cat = '文本查看与处理'; Cmd = 'tail';       Usage = 'tail [-n N] [-f] <file>                查看文件尾 N 行或实时追踪' },
    @{ Cat = '文本查看与处理'; Cmd = 'wc';         Usage = 'wc [-l|-w|-c] <file>                   统计行数、单词数、字节数' },
    @{ Cat = '文本查看与处理'; Cmd = 'grep';       Usage = 'grep [-i|-r|-n|-v|-E] <pat> [path]     文本正则搜索' },
    @{ Cat = '文本查看与处理'; Cmd = 'find';       Usage = 'find <path> -name <pat> [-type f|d]    GNU 风格文件查找' },
    @{ Cat = '文本查看与处理'; Cmd = 'sed';        Usage = 'sed [-i|-E|-n] <script> [file]         流编辑器文本替换' },
    @{ Cat = '文本查看与处理'; Cmd = 'awk';        Usage = 'awk [-F sep] <program> [file]          字段文本处理分析' },
    @{ Cat = '文本查看与处理'; Cmd = 'cut';        Usage = 'cut -d <sep> -f <fields> [file]        按列/字符截取文本' },
    @{ Cat = '文本查看与处理'; Cmd = 'sort';       Usage = 'sort [-r|-n|-u|-k N] [file]            文本行排序' },
    @{ Cat = '文本查看与处理'; Cmd = 'uniq';       Usage = 'uniq [-c|-d|-u|-i] [file]              去重相邻重复行' },
    @{ Cat = '文本查看与处理'; Cmd = 'tr';         Usage = 'tr [-d|-s] <set1> [set2]               字符替换或删除' },
    @{ Cat = '文本查看与处理'; Cmd = 'diff';       Usage = 'diff [-u|-r|-i|-q] <f1> <f2>           比较文件差异' },
    @{ Cat = '文本查看与处理'; Cmd = 'tee';        Usage = 'cmd | tee [-a] <file>                  同时输出到终端与文件' },
    @{ Cat = '文本查看与处理'; Cmd = 'which';      Usage = 'which [-a] <cmd>                       查找命令位置或类型' },
    @{ Cat = '文本查看与处理'; Cmd = 'stat';       Usage = 'stat <path>                            显示文件详细元数据' },
    @{ Cat = '文本查看与处理'; Cmd = 'file';       Usage = 'file <path>                            识别文件类型与编码' },

    @{ Cat = '磁盘与系统监控'; Cmd = 'du';         Usage = 'du [-h|-s|-sh|-d N|--max-depth=N]      统计目录磁盘占用' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'df';         Usage = 'df [-h|-T] [path]                      查看文件系统磁盘空间' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'free';       Usage = 'free [-h|-m|-g|-k]                     查看内存与交换区使用情况' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'top';        Usage = 'top [-b] [-n N] [-d sec] [-m]          实时/快照进程与系统监控' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'ps';         Usage = 'ps [aux|-ef|-p PID]                    查看进程列表' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'kill';       Usage = 'kill [-9|-15|-l] <pid>                 终止指定 PID 进程' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'pkill';      Usage = 'pkill [-9|-f|-i] <pattern>             按名称/命令行终止进程' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'uptime';     Usage = 'uptime [-p|-s]                         查看系统运行时长与负载' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'uname';      Usage = 'uname [-a|-s|-n|-r|-m|-o]              查看系统内核与架构信息' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'whoami';     Usage = 'whoami                                 显示当前用户名' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'hostname';   Usage = 'hostname [-I]                          显示主机名或本机 IP' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'lscpu';      Usage = 'lscpu                                  查看 CPU 架构与核心信息' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'env';        Usage = 'env [KEY=VAL cmd]                      查看或临时设置环境变量' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'export';     Usage = 'export [KEY=VAL]                       导出当前会话环境变量' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'unset';      Usage = 'unset <KEY>                            删除环境变量或全局变量' },
    @{ Cat = '磁盘与系统监控'; Cmd = 'history';    Usage = 'history [N|-c]                         查看或清空命令历史' },

    @{ Cat = '网络与常用工具'; Cmd = 'ifconfig';   Usage = 'ifconfig [iface]                       查看网络接口配置与流量' },
    @{ Cat = '网络与常用工具'; Cmd = 'ip';         Usage = 'ip [a|addr|r|route|l|link]             查看 IP 地址、路由与链路' },
    @{ Cat = '网络与常用工具'; Cmd = 'curl';       Usage = 'curl [options] <url>                   原生 curl.exe 网络请求' },
    @{ Cat = '网络与常用工具'; Cmd = 'wget';       Usage = 'wget [-O file|-P dir|-q|--spider] URL  下载网络文件' },
    @{ Cat = '网络与常用工具'; Cmd = 'tar';        Usage = 'tar [-czf|-xzf|-tzf|-C] ...            归档与压缩/解压' },
    @{ Cat = '网络与常用工具'; Cmd = 'zip';        Usage = 'zip [-r|-q|-j] <out.zip> <src>...      创建 UTF-8 ZIP 压缩包' },
    @{ Cat = '网络与常用工具'; Cmd = 'unzip';      Usage = 'unzip [-d dir|-l|-q] <archive.zip>     解压或查看 ZIP 压缩包' },
    @{ Cat = '网络与常用工具'; Cmd = 'md5sum';     Usage = 'md5sum [-c] <file>                     计算或校验 MD5 哈希' },
    @{ Cat = '网络与常用工具'; Cmd = 'sha256sum';  Usage = 'sha256sum [-c] <file>                  计算或校验 SHA256 哈希' },
    @{ Cat = '网络与常用工具'; Cmd = 'base64';     Usage = 'base64 [-d|-w N] [file]                Base64 编码与解码' },
    @{ Cat = '网络与常用工具'; Cmd = 'date';       Usage = 'date [+FORMAT|-u]                      显示或格式化日期时间' },
    @{ Cat = '网络与常用工具'; Cmd = 'clear';      Usage = 'clear                                  清空终端屏幕' },
    @{ Cat = '网络与常用工具'; Cmd = 'linux-help'; Usage = 'linux-help [keyword]                   列出全部 Linux 翻译命令' },
    @{ Cat = '网络与常用工具'; Cmd = 'man';        Usage = 'man <cmd>                              查询 Linux 命令或 PS 帮助' }
)

function global:linux-help {
    $filter = if ($args.Count -gt 0) { "$($args[0])" } else { $null }
    $items = if ($filter) {
        @($script:LinuxHelpRegistry | Where-Object { $_.Cmd -like "*$filter*" -or $_.Usage -like "*$filter*" -or $_.Cat -like "*$filter*" })
    } else {
        $script:LinuxHelpRegistry
    }
    Write-Output "=== Linux Command Translator for Windows PowerShell ($($script:LinuxHelpRegistry.Count) commands) ==="
    $currentCat = ''
    foreach ($it in $items) {
        if ($it.Cat -ne $currentCat) {
            $currentCat = $it.Cat
            Write-Output ""
            Write-Output "[$currentCat]"
        }
        Write-Output ("  {0,-12} {1}" -f $it.Cmd, $it.Usage)
    }
}

function global:man {
    if ($args.Count -eq 0) {
        linux-help
        return
    }
    $topic = "$($args[0])"
    $hit = $script:LinuxHelpRegistry | Where-Object { $_.Cmd -eq $topic }
    if ($hit) {
        Write-Output ("NAME`n    {0} - Linux translator command ({1})`n`nSYNOPSIS`n    {2}" -f $hit.Cmd, $hit.Cat, $hit.Usage)
    } else {
        Get-Help @args
    }
}
