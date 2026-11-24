$ErrorActionPreference = "Continue"
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, "Local\AstrChatCloudflareBridgeWatchdog", [ref]$createdNew)
if (-not $createdNew) {
    exit 0
}

try {
    $bridgeDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    Set-Location $bridgeDir
    $logFile = Join-Path $bridgeDir "bridge_watchdog.log"
    $pyExe = Join-Path $bridgeDir ".venv\Scripts\python.exe"
    if (-not (Test-Path $pyExe)) {
        $pyExe = "python"
    }

    while ($true) {
        $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        Add-Content -Path $logFile -Value "[$ts] Starting astrbot_bridge.py" -Encoding UTF8
        & $pyExe (Join-Path $bridgeDir "astrbot_bridge.py") --config (Join-Path $bridgeDir "bridge_config.json") 2>&1 | Tee-Object -FilePath $logFile -Append
        $ts2 = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        Add-Content -Path $logFile -Value "[$ts2] astrbot_bridge exited ($LASTEXITCODE), restarting in 5s..." -Encoding UTF8
        Start-Sleep -Seconds 5
    }
} finally {
    if ($mutex) {
        $mutex.ReleaseMutex()
        $mutex.Dispose()
    }
}
