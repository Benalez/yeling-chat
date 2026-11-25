@echo off
chcp 65001 >nul
cd /d "%~dp0"

if not exist "bridge_config.json" (
  echo [提示] 未找到 bridge_config.json！请先将 bridge_config.example.json 复制重命名为 bridge_config.json 并填入你的域名与 Token。
  pause
  exit /b 1
)

if not exist ".venv\Scripts\python.exe" (
  echo [1/2] 首次运行：正在创建 Python 虚拟环境并安装依赖...
  python -m venv .venv
  if errorlevel 1 (
    echo [错误] 未检测到 Python，请先安装 Python 3.11+ 并勾选 Add to PATH。
    pause
    exit /b 1
  )
  ".venv\Scripts\pip.exe" install -r requirements.txt
)

echo [2/2] 正在启动 AstrChat-Bridge...
".venv\Scripts\python.exe" astrbot_bridge.py --config bridge_config.json
pause
