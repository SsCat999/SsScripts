$ErrorActionPreference = "Stop"

$Repo = if ($env:RELAYDOCK_REPO) { $env:RELAYDOCK_REPO } else { "ShunziMe/relaydock" }
$Version = if ($env:RELAYDOCK_TUNNEL_VERSION) { $env:RELAYDOCK_TUNNEL_VERSION } else { "latest" }
$InstallDir = if ($env:RELAYDOCK_INSTALL_DIR) {
    $env:RELAYDOCK_INSTALL_DIR
} else {
    Join-Path $env:LOCALAPPDATA "RelayDock\bin"
}
$BinaryName = "rd-tunnel.exe"

$Architecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
$Arch = switch ($Architecture.ToString()) {
    "X64" { "amd64" }
    "Arm64" { "arm64" }
    default {
        throw "Unsupported CPU architecture: $Architecture"
    }
}

function Get-ReleaseUrl([string]$AssetName) {
    if ($Version -eq "latest") {
        return "https://github.com/$Repo/releases/latest/download/$AssetName"
    }
    return "https://github.com/$Repo/releases/download/$Version/$AssetName"
}

$Asset = "rd-tunnel-windows-$Arch.exe"
$DownloadUrl = Get-ReleaseUrl $Asset

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
$TempFile = Join-Path ([System.IO.Path]::GetTempPath()) ("rd-tunnel-{0}.exe" -f [System.Guid]::NewGuid())
$ChecksumFile = "$TempFile.sha256"
$InstalledBinary = Join-Path $InstallDir $BinaryName

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $Downloaded = $false
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $DownloadUrl -OutFile $TempFile
        $Downloaded = $true
    } catch {
        if (Get-Command go -ErrorAction SilentlyContinue) {
            Write-Host "Prebuilt release was not available; installing from Go source."
            $PreviousGoBin = $env:GOBIN
            try {
                $env:GOBIN = $InstallDir
                & go install "github.com/$Repo/cmd/rd-tunnel@$Version"
                if ($LASTEXITCODE -ne 0) {
                    throw "go install failed for rd-tunnel"
                }
            } finally {
                $env:GOBIN = $PreviousGoBin
            }
            if (-not (Test-Path -LiteralPath $InstalledBinary)) {
                throw "go install completed without creating $InstalledBinary"
            }
            Write-Host "Installed rd-tunnel to $InstalledBinary"
            return
        }
        Write-Host "Unable to download $DownloadUrl" -ForegroundColor Red
        Write-Host "Install Go 1.26+ or download a release binary manually:" -ForegroundColor Yellow
        Write-Host "https://github.com/$Repo/releases/latest"
        throw
    }

    $ChecksumAvailable = $false
    try {
        Invoke-WebRequest -UseBasicParsing -Uri "$DownloadUrl.sha256" -OutFile $ChecksumFile
        $ChecksumAvailable = $true
    } catch {
        Write-Warning "Checksum file was not available; continuing without verification."
    }
    if ($ChecksumAvailable) {
        $ExpectedHash = ((Get-Content -LiteralPath $ChecksumFile -TotalCount 1) -split "\s+")[0].ToLowerInvariant()
        $ActualHash = (Get-FileHash -LiteralPath $TempFile -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($ExpectedHash -and $ExpectedHash -ne $ActualHash) {
            throw "Checksum verification failed for $Asset"
        }
    }

    Copy-Item -LiteralPath $TempFile -Destination $InstalledBinary -Force

    $UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $PathParts = @($UserPath -split ";" | Where-Object { $_ })
    if ($PathParts -notcontains $InstallDir) {
        [Environment]::SetEnvironmentVariable(
            "Path",
            (($PathParts + $InstallDir) -join ";"),
            "User"
        )
    }
    if (($env:Path -split ";") -notcontains $InstallDir) {
        $env:Path = "$InstallDir;$env:Path"
    }

    Write-Host "Installed rd-tunnel to $InstalledBinary"
    Write-Host "Open a new terminal if the rd-tunnel command is not found."
} finally {
    Remove-Item -LiteralPath $TempFile -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $ChecksumFile -Force -ErrorAction SilentlyContinue
}
