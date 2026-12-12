# ==============================================================================
# install.ps1
# Install LinuxCmdTranslator.ps1 into Windows PowerShell 5.1 & PowerShell 7+
# Supports both local execution and one-line remote install:
#   irm https://raw.githubusercontent.com/OceanCT/win-linux-cmd-translator/main/install.ps1 | iex
# ==============================================================================
[CmdletBinding()]
param(
    [switch]$InPlace,
    [string]$InstallDir = (Join-Path $env:USERPROFILE '.config\win-linux-cmd-translator'),
    [string]$RawBaseUrl = 'https://raw.githubusercontent.com/OceanCT/win-linux-cmd-translator/main'
)

$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$utf8Bom   = New-Object System.Text.UTF8Encoding($true)

$localScript = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'LinuxCmdTranslator.ps1' } else { '' }
$hasLocalScript = (-not [string]::IsNullOrWhiteSpace($localScript)) -and (Test-Path -LiteralPath $localScript)

if ($InPlace) {
    if (-not $hasLocalScript) {
        throw "Cannot use -InPlace during remote install; LinuxCmdTranslator.ps1 was not found locally."
    }
    $targetScript = (Resolve-Path -LiteralPath $localScript).Path
} else {
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    $targetScript = Join-Path $InstallDir 'LinuxCmdTranslator.ps1'
    if ($hasLocalScript) {
        Copy-Item -LiteralPath $localScript -Destination $targetScript -Force
        Write-Host "[OK] Copied local script to: $targetScript"
    } else {
        $downloadUrl = "$($RawBaseUrl.TrimEnd('/'))/LinuxCmdTranslator.ps1"
        Write-Host "[INFO] Downloading LinuxCmdTranslator.ps1 from $downloadUrl ..."
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        } catch {}
        $wc = New-Object System.Net.WebClient
        $wc.Encoding = $utf8NoBom
        $content = $wc.DownloadString($downloadUrl).TrimStart([char]0xFEFF)
        if ([string]::IsNullOrWhiteSpace($content) -or $content -notmatch 'function\s+global:linux-help') {
            throw "Downloaded content from $downloadUrl does not look like LinuxCmdTranslator.ps1"
        }
        [System.IO.File]::WriteAllText($targetScript, $content, $utf8Bom)
        Write-Host "[OK] Downloaded script to: $targetScript"
    }
}

$beginMarker = '# >>> win-linux-cmd-translator >>>'
$endMarker   = '# <<< win-linux-cmd-translator <<<'
$escapedPath = $targetScript.Replace("'", "''")

$loaderBlock = @"
$beginMarker
`$script:_LinuxCmdTranslator = '$escapedPath'
if (Test-Path -LiteralPath `$script:_LinuxCmdTranslator) {
    . `$script:_LinuxCmdTranslator
}
$endMarker
"@

$profilePaths = @(
    (Join-Path $env:USERPROFILE 'Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1'),
    (Join-Path $env:USERPROFILE 'Documents\PowerShell\Microsoft.PowerShell_profile.ps1')
)

$blockRegex = [regex]::new("(?s)\r?\n?$([regex]::Escape($beginMarker)).*?$([regex]::Escape($endMarker))\r?\n?")

foreach ($profPath in $profilePaths) {
    $profDir = Split-Path -Parent $profPath
    New-Item -ItemType Directory -Force -Path $profDir | Out-Null

    $existing = ''
    if (Test-Path -LiteralPath $profPath) {
        $existing = Get-Content -LiteralPath $profPath -Encoding UTF8 -Raw
        if ($null -eq $existing) { $existing = '' }
    }

    $cleaned = $blockRegex.Replace($existing, '').TrimEnd("`r", "`n")
    $updated = if ([string]::IsNullOrWhiteSpace($cleaned)) {
        $loaderBlock + "`r`n"
    } else {
        $cleaned + "`r`n`r`n" + $loaderBlock + "`r`n"
    }

    [System.IO.File]::WriteAllText($profPath, $updated, $utf8Bom)
    Write-Host "[OK] Updated profile: $profPath"
}

Write-Host ""
Write-Host "Installation complete!"
Write-Host "Translator script: $targetScript"
Write-Host "Restart PowerShell or run: . `$PROFILE"
