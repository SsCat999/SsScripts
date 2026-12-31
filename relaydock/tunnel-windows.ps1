# Install rd-tunnel on Windows.
# Panel-hosted:
#   irm https://panel.example.com/install/tunnel-windows.ps1 | iex
# Start in background after install by setting RELAYDOCK_CLIENT_TOKEN or the legacy relay variables.
# Optional env:
#   RELAYDOCK_VERSION=v0.1.25
#   RELAYDOCK_PACKAGE_BASE=https://raw.githubusercontent.com/SsCat999/SsScripts/main/packages/v0.1.25
#   RELAYDOCK_INSTALL_DIR=D:\RelayDock\bin
#   RELAYDOCK_SKIP_CHECKSUM=1
#   RELAYDOCK_FORCE_DOWNLOAD=1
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


$Repo = if ($env:RELAYDOCK_REPO) { $env:RELAYDOCK_REPO } else { "SsCat999/SsScripts" }
$Version = if ($env:RELAYDOCK_VERSION) {
    $env:RELAYDOCK_VERSION
} elseif ($env:RELAYDOCK_TUNNEL_VERSION) {
    $env:RELAYDOCK_TUNNEL_VERSION
} else {
    "v0.1.25"
}
$InstallDir = if ($env:RELAYDOCK_INSTALL_DIR) {
    $env:RELAYDOCK_INSTALL_DIR
} else {
    Join-Path $env:LOCALAPPDATA "RelayDock\bin"
}
$PackageBase = if ($env:RELAYDOCK_PACKAGE_BASE) {
    $env:RELAYDOCK_PACKAGE_BASE.TrimEnd("/")
} else {
    "https://raw.githubusercontent.com/$Repo/main/packages/$Version"
}
$SkipChecksum = $env:RELAYDOCK_SKIP_CHECKSUM -eq "1"
$BinaryName = "rd-tunnel.exe"

$Architecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
$Arch = switch ($Architecture.ToString()) {
    "X64" { "amd64" }
    "Arm64" { "arm64" }
    default { throw "Unsupported CPU architecture: $Architecture" }
}

$Asset = "rd-tunnel-windows-$Arch.exe"
$InstalledBinary = Join-Path $InstallDir $BinaryName
$TempFile = Join-Path ([System.IO.Path]::GetTempPath()) ("rd-tunnel-{0}.exe" -f [System.Guid]::NewGuid().ToString("N"))
$ChecksumFile = "$TempFile.sha256"
$ForceDownload = $env:RELAYDOCK_FORCE_DOWNLOAD -eq "1"
$PanelURL = Unwrap-RelayDockValue ([string]$env:RELAYDOCK_PANEL_URL)
$ClientToken = Unwrap-RelayDockValue ([string]$env:RELAYDOCK_CLIENT_TOKEN)
$ClientID = Unwrap-RelayDockValue ([string]$env:RELAYDOCK_CLIENT_ID)
$RelayID = Unwrap-RelayDockValue ([string]$env:RELAYDOCK_RELAY_ID)
$RelayToken = Unwrap-RelayDockValue ([string]$env:RELAYDOCK_TOKEN)
$RelayTarget = Unwrap-RelayDockValue ([string]$env:RELAYDOCK_TARGET)

function Get-RelayDockProxyCandidates {
    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($value in @(
        $env:RELAYDOCK_DOWNLOAD_PROXY,
        $env:ALL_PROXY,
        $env:HTTPS_PROXY,
        $env:HTTP_PROXY,
        "socks5://127.0.0.1:1080",
        "socks5://127.0.0.1:10808",
        "http://127.0.0.1:7890",
        "http://127.0.0.1:7897"
    )) {
        if ($value -and -not $candidates.Contains($value)) {
            $candidates.Add($value)
        }
    }
    return $candidates
}

function Invoke-RelayDockDownload {
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)][string]$OutFile
    )
    $isGitHub = $Uri -match "github\.com|githubusercontent\.com|jsdelivr\.net"
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        if ($isGitHub) {
            Write-Host "Checking GitHub connectivity for $Uri"
            & curl.exe -fsSL --noproxy "*" --retry 2 --connect-timeout 8 -o $OutFile $Uri
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $OutFile)) {
                Write-Host "GitHub is reachable directly."
                return
            }
            Write-Host "GitHub is not reachable directly; looking for a proxy..."
            foreach ($proxy in Get-RelayDockProxyCandidates) {
                Write-Host "Trying proxy $proxy"
                & curl.exe -fsSL --proxy $proxy --retry 2 --connect-timeout 6 -o $OutFile $Uri
                if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $OutFile)) {
                    Write-Host "Downloaded through proxy $proxy"
                    return
                }
            }
            Write-Host "无法直连 GitHub，也没有找到可用代理。" -ForegroundColor Red
            Write-Host "请开启 SOCKS5 或 HTTP 代理后重试，例如: `$env:ALL_PROXY='socks5://127.0.0.1:1080'" -ForegroundColor Yellow
            throw "Unable to download $Uri"
        }
        & curl.exe -fsSL --retry 3 --connect-timeout 15 -o $OutFile $Uri
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $OutFile)) {
            return
        }
        throw "Unable to download $Uri"
    }
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $OutFile
        return
    } catch {
        if (-not $isGitHub) {
            throw
        }
    }
    foreach ($proxy in Get-RelayDockProxyCandidates) {
        if ($proxy -like "socks5*") {
            continue
        }
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $OutFile -Proxy $proxy
            return
        } catch {
        }
    }
    Write-Host "无法直连 GitHub，也没有找到可用代理。" -ForegroundColor Red
    Write-Host "请开启 SOCKS5 或 HTTP 代理后重试，例如: `$env:ALL_PROXY='socks5://127.0.0.1:1080'" -ForegroundColor Yellow
    throw "Unable to download $Uri"
}

function Test-Checksum([string]$AssetUrl) {
    if ($SkipChecksum) {
        Write-Host "Checksum verification skipped (RELAYDOCK_SKIP_CHECKSUM=1)."
        return
    }
    try {
        Invoke-RelayDockDownload -Uri "$AssetUrl.sha256" -OutFile $ChecksumFile
    } catch {
        Write-Warning "Checksum file was not available; continuing without verification."
        return
    }
    $expected = ((Get-Content -LiteralPath $ChecksumFile -TotalCount 1) -split "\s+")[0].ToLowerInvariant()
    $actual = (Get-FileHash -LiteralPath $TempFile -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($expected -and $expected -ne $actual) {
        throw "Checksum verification failed for $Asset"
    }
}

function Add-InstallDirToPath {
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $pathParts = @($userPath -split ";" | Where-Object { $_ })
    if ($pathParts -notcontains $InstallDir) {
        [Environment]::SetEnvironmentVariable(
            "Path",
            (($pathParts + $InstallDir) -join ";"),
            "User"
        )
    }
    if (($env:Path -split ";") -notcontains $InstallDir) {
        $env:Path = "$InstallDir;$env:Path"
    }
}

function Get-ExistingTunnelBinary {
    if (Test-Path -LiteralPath $InstalledBinary) {
        return $InstalledBinary
    }
    $command = Get-Command rd-tunnel.exe -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }
    return ""
}

function Get-TunnelStateDir {
    return (Join-Path $env:LOCALAPPDATA "RelayDock")
}

function Get-TunnelInstanceKey {
    if ($ClientID) {
        return "client-$ClientID"
    }
    if ($RelayID) {
        return "relay-$RelayID"
    }
    return "default"
}

function Stop-ExistingTunnelInstance([string]$PidFile) {
    if (-not (Test-Path -LiteralPath $PidFile)) {
        return
    }
    $oldPid = (Get-Content -LiteralPath $PidFile -TotalCount 1).Trim()
    if ($oldPid) {
        $process = Get-Process -Id $oldPid -ErrorAction SilentlyContinue
        if ($process) {
            Stop-Process -Id $oldPid -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
}

function Invoke-TunnelBinary {
    param(
        [Parameter(Mandatory = $true)][string]$BinaryPath,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = & $BinaryPath @Arguments 2>&1
        $text = (
            $output | ForEach-Object {
                if ($_ -is [System.Management.Automation.ErrorRecord]) {
                    $_.ToString()
                } else {
                    "$_"
                }
            }
        ) -join [Environment]::NewLine
        return @{
            ExitCode = $LASTEXITCODE
            Text     = $text
        }
    } finally {
        $ErrorActionPreference = $previousPreference
    }
}

function Start-TunnelClient([string]$BinaryPath) {
    $shouldStart = $ClientToken -or ($RelayID -and $RelayToken -and $RelayTarget)
    if (-not $shouldStart) {
        return
    }
    if (-not $PanelURL) {
        throw "Missing panel URL. Re-run the command copied from the panel."
    }

    $stateDir = Get-TunnelStateDir
    New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
    $pidFile = Join-Path $stateDir ("rd-tunnel-{0}.pid" -f (Get-TunnelInstanceKey))
    Stop-ExistingTunnelInstance $pidFile

    $startArgs = @("--server", $PanelURL)
    if ($ClientToken) {
        $startArgs += @("--client-token", $ClientToken)
    } else {
        $startArgs += @("--relay-id", $RelayID, "--token", $RelayToken, "--target", $RelayTarget)
    }

    $helpResult = Invoke-TunnelBinary -BinaryPath $BinaryPath -Arguments @("--help")
    if ($helpResult.Text -match '(^|\s)-{1,2}daemon(\s|=|$)') {
        $startResult = Invoke-TunnelBinary -BinaryPath $BinaryPath -Arguments (@("--daemon") + $startArgs)
        if ($startResult.Text) {
            Write-Host $startResult.Text.TrimEnd()
        }
        if ($startResult.ExitCode -ne 0) {
            throw "rd-tunnel failed to start in the background"
        }
        if ($startResult.Text -match "pid\s+(\d+)") {
            Set-Content -LiteralPath $pidFile -Value $Matches[1]
        }
        return
    }

    $logOut = Join-Path $stateDir "rd-tunnel.out.log"
    $logErr = Join-Path $stateDir "rd-tunnel.err.log"
    $process = Start-Process -FilePath $BinaryPath -ArgumentList $startArgs -WindowStyle Hidden -RedirectStandardOutput $logOut -RedirectStandardError $logErr -PassThru
    Set-Content -LiteralPath $pidFile -Value $process.Id
    Write-Host "rd-tunnel started in background, pid $($process.Id), log $logOut"
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

$binaryPath = ""
if (-not $ForceDownload) {
    $binaryPath = Get-ExistingTunnelBinary
}
if ($binaryPath) {
    Write-Host "Found existing $binaryPath; skip download"
} else {
    $candidateUrls = New-Object System.Collections.Generic.List[string]
    $candidateUrls.Add("$PackageBase/$Asset") | Out-Null
    if ($Repo -eq "SsCat999/SsScripts" -and -not $env:RELAYDOCK_PACKAGE_BASE) {
        $candidateUrls.Add("https://cdn.jsdelivr.net/gh/$Repo@main/packages/$Version/$Asset") | Out-Null
    }

    try {
        $downloaded = $false
        foreach ($url in $candidateUrls) {
            Write-Host "Trying $url"
            try {
                Invoke-RelayDockDownload -Uri $url -OutFile $TempFile
                if (-not (Test-Path -LiteralPath $TempFile) -or (Get-Item -LiteralPath $TempFile).Length -le 0) {
                    throw "download empty"
                }
                Test-Checksum $url
                $downloaded = $true
                break
            } catch {
                Remove-Item -LiteralPath $TempFile -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $ChecksumFile -Force -ErrorAction SilentlyContinue
                Write-Warning "Download failed: $url"
            }
        }

        if (-not $downloaded) {
            Write-Host "Unable to download $Asset" -ForegroundColor Red
            Write-Host "Public packages: https://github.com/$Repo/tree/main/packages/$Version" -ForegroundColor Yellow
            Write-Host "The public mirror currently publishes Linux tunnel builds; Windows packages may be missing." -ForegroundColor Yellow
            Write-Host "Workarounds:" -ForegroundColor Yellow
            Write-Host "  1) Upload $Asset (+ .sha256) to SsScripts/packages/$Version/"
            Write-Host "  2) Set RELAYDOCK_PACKAGE_BASE to a host that serves $Asset"
            Write-Host "  3) Copy a prebuilt binary to $InstalledBinary"
            throw "rd-tunnel install failed"
        }

        Copy-Item -LiteralPath $TempFile -Destination $InstalledBinary -Force
        Add-InstallDirToPath
        Write-Host "Installed rd-tunnel to $InstalledBinary"
        Write-Host "Open a new terminal if the rd-tunnel command is not found."
        $binaryPath = $InstalledBinary
    } finally {
        Remove-Item -LiteralPath $TempFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $ChecksumFile -Force -ErrorAction SilentlyContinue
    }
}

Start-TunnelClient $binaryPath
