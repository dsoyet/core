@echo off
cd /d C:\Core
setlocal enabledelayedexpansion
:wait
if not exist go.txt (
    ping.exe -n 2 127.0.0.1 >nul
    goto wait
)
for %%v in (vulkan dx12) do (
    echo %%v>phase.txt
    gui.exe %%v > p%%v.txt 2>&1
    if not "!errorlevel!"=="0" echo FAIL !errorlevel!>> p%%v.txt
)
echo done>phase.txt
