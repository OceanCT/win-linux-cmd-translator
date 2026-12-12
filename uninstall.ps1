# ==============================================================================
# uninstall.ps1
# Remove win-linux-cmd-translator loader block from PowerShell 5.1 & 7+ profiles
# ==============================================================================
[CmdletBinding()]
param(
    [switch]$KeepFiles,
    [string]$InstallDir = (Join-Path $env:USERPROFILE '.config\win-linux-cmd-translator')
)

$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$beginMarker = '# >>> win-linux-cmd-translator >>>'
$endMarker   = '# <<< win-linux-cmd-translator <<<'
$blockRegex  = [regex]::new("(?s)\r?\n?$([regex]::Escape($beginMarker)).*?$([regex]::Escape($endMarker))\r?\n?")

$profilePaths = @(
    (Join-Path $env:USERPROFILE 'Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1'),
    (Join-Path $env:USERPROFILE 'Documents\PowerShell\Microsoft.PowerShell_profile.ps1')
)

foreach ($profPath in $profilePaths) {
    if (-not (Test-Path -LiteralPath $profPath)) { continue }
    $existing = Get-Content -LiteralPath $profPath -Encoding UTF8 -Raw
    if ($null -eq $existing) { continue }
    if (-not $existing.Contains($beginMarker)) { continue }

    $cleaned = $blockRegex.Replace($existing, '').TrimEnd("`r", "`n")
    $updated = if ([string]::IsNullOrWhiteSpace($cleaned)) { '' } else { $cleaned + "`r`n" }
    [System.IO.File]::WriteAllText($profPath, $updated, $utf8NoBom)
    Write-Host "[OK] Removed loader from: $profPath"
}

if (-not $KeepFiles -and (Test-Path -LiteralPath $InstallDir)) {
    Remove-Item -LiteralPath $InstallDir -Recurse -Force
    Write-Host "[OK] Removed install dir: $InstallDir"
}

Write-Host "Uninstall complete. Open a new PowerShell window to restore default aliases."
