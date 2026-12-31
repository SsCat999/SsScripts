# Detect Windows, then run the Windows rd-tunnel installer.
# Windows and Unix installers are separate files so quoting and charset stay native.
#
# Panel-hosted:
#   irm https://panel.example.com/install/tunnel | iex
$ErrorActionPreference = "Stop"

function Unwrap-RelayDockValue([string]$Value) {
    $text = [string]$Value
    if ($text.Length -ge 2) {
        $first = $text.Substring(0, 1)
        $last = $text.Substring($text.Length - 1, 1)
        if (($first -eq "'" -and $last -eq "'") -or ($first -eq '"' -and $last -eq '"')) {
            return $text.Substring(1, $text.Length - 2).Trim()
        }
    }
    return $text.Trim()
}

$onWindows = $env:OS -eq "Windows_NT"
if (-not $onWindows) {
    throw "This installer is for Windows PowerShell. On Linux, macOS, or WSL use the shell installer."
}

$panelURL = Unwrap-RelayDockValue ([string]$env:RELAYDOCK_PANEL_URL)
$scriptBase = Unwrap-RelayDockValue ([string]$env:RELAYDOCK_SCRIPT_BASE)
$scriptName = "tunnel-windows.ps1"
if (-not $scriptBase -and $panelURL) {
    $scriptBase = $panelURL.TrimEnd("/") + "/install"
}
if (-not $scriptBase) {
    $scriptBase = "https://raw.githubusercontent.com/SsCat999/SsScripts/main/relaydock"
    $scriptName = "install-rd-tunnel-windows.ps1"
}
if ($panelURL) {
    $env:RELAYDOCK_PANEL_URL = $panelURL
}
if ($scriptBase) {
    $env:RELAYDOCK_SCRIPT_BASE = $scriptBase
}

$scriptURL = $scriptBase.TrimEnd("/") + "/" + $scriptName
Write-Host "Detected Windows; running $scriptName"
$tmpFile = Join-Path ([System.IO.Path]::GetTempPath()) ("rd-tunnel-windows-{0}.ps1" -f [System.Guid]::NewGuid().ToString("N"))
try {
    Invoke-WebRequest -UseBasicParsing -Uri $scriptURL -OutFile $tmpFile
    . $tmpFile
} finally {
    Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
}
