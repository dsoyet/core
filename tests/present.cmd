@echo off
cd /d C:\Core
echo ready>phase.txt
:wait
if not exist go.txt (
    ping.exe -n 2 127.0.0.1 >nul
    goto wait
)
for %%v in (11 12) do (
    echo %%v>phase.txt
    present.exe %%v > p%%v.txt 2>&1
    echo %%v-full>phase.txt
    present.exe %%v full > p%%v-full.txt 2>&1
)
echo vk>phase.txt
draw.exe 0 > pvk.txt 2>&1
echo vk-full>phase.txt
set CORE_FULLSCREEN=1
draw.exe 0 > pvk-full.txt 2>&1
echo done>phase.txt
