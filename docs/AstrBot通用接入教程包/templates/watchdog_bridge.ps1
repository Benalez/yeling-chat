$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $Root

$Py = Join-Path $Root ".venv\Scripts\python.exe"
$Script = Join-Path $Root "astrbot_bridge.py"
$Cfg = Join-Path $Root "bridge_config.json"
$Log = Join-Path $Root "bridge_watchdog.log"

while ($true) {
  $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
  if (-not (Test-Path $Py)) {
    Add-Content -Path $Log -Value "[$ts] Creating venv and installing dependencies..."
    & python -m venv .venv
    & (Join-Path $Root ".venv\Scripts\pip.exe") install -r (Join-Path $Root "requirements.txt")
  }
  Add-Content -Path $Log -Value "[$ts] Starting AstrChat-Bridge..."
  $p = Start-Process -FilePath $Py -ArgumentList "`"$Script`" --config `"$Cfg`"" -NoNewWindow -PassThru -Wait
  $code = $p.ExitCode
  $ts2 = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
  Add-Content -Path $Log -Value "[$ts2] Bridge exited with code $code; restarting in 5s..."
  Start-Sleep -Seconds 5
}
