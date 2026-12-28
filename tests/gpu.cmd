@echo off
cd /d C:\Core
if exist done.txt exit /b 0
draw-m23.exe --list > devices.txt 2>&1
d3d-m23.exe > d3d11.txt 2>&1
d3d-m23.exe 12 > d3d12.txt 2>&1
for %%i in (0 1) do (
    for /l %%n in (1,1,6) do draw-m23.exe %%i >> vk%%i.txt 2>&1
)
echo done>done.txt
