@echo off
chcp 65001 >nul
cd /d "%~dp0"

set PUB_HOST=frp-cup.com
set PUB_PORT=56670
set /p INPUT_HOST=请输入 SakuraFrp 公网域名 [直接回车默认 frp-cup.com]: 
if not "%INPUT_HOST%"=="" set PUB_HOST=%INPUT_HOST%
set /p INPUT_PORT=请输入 SakuraFrp 公网端口 [直接回车默认 56670]: 
if not "%INPUT_PORT%"=="" set PUB_PORT=%INPUT_PORT%

".venv\Scripts\python.exe" main.py --config gateway_config.json --public-host "%PUB_HOST%" --public-port "%PUB_PORT%"
pause
