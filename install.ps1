# ==============================================================================
# install.ps1
# Install LinuxCmdTranslator.ps1 into Windows PowerShell 5.1 & PowerShell 7+
# ==============================================================================
[CmdletBinding()]
param(
    [switch]$InPlace,
    [string]$InstallDir = (Join-Path $env:USERPROFILE '.config\win-linux-cmd-translator')
)

$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$sourceScript = Join-Path $PSScriptRoot 'LinuxCmdTranslator.ps1'
if (-not (Test-Path -LiteralPath $sourceScript)) {
    throw "LinuxCmdTranslator.ps1 not found at: $sourceScript"
}

if ($InPlace) {
    $targetScript = (Resolve-Path -LiteralPath $sourceScript).Path
} else {
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    $targetScript = Join-Path $InstallDir 'LinuxCmdTranslator.ps1'
    Copy-Item -LiteralPath $sourceScript -Destination $targetScript -Force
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

    [System.IO.File]::WriteAllText($profPath, $updated, $utf8NoBom)
    Write-Host "[OK] Updated profile: $profPath"
}

Write-Host ""
Write-Host "Installation complete!"
Write-Host "Translator script: $targetScript"
Write-Host "Restart PowerShell or run: . `$PROFILE"
