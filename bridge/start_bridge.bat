@echo off
chcp 65001 >nul
cd /d "%~dp0"
if not exist ".venv\Scripts\python.exe" (
    echo [INFO] Creating Python virtual environment...
    python -m venv .venv
    ".venv\Scripts\python.exe" -m pip install -r requirements.txt
)
if not exist "bridge_config.json" (
    copy bridge_config.example.json bridge_config.json >nul
    echo [HINT] Created bridge_config.json from template. Please edit cloud.base_url and cloud.token, then re-run.
    pause
    exit /b 1
)
".venv\Scripts\python.exe" astrbot_bridge.py --config bridge_config.json
pause
