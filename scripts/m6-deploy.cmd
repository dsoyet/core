@echo off
if /i not "%SystemDrive%"=="X:" exit /b 1
reg query HKLM\HARDWARE\DESCRIPTION\System\BIOS /f CoreM6Q35 /d /e || exit /b 1
for %%i in (D E F) do if exist %%i:\sources\install.wim set "media=%%i:"
if not defined media exit /b 1
diskpart /s %~dp0disk.txt || exit /b 1
dism /apply-image /imagefile:%media%\sources\install.wim /index:1 /applydir:W:\ || exit /b 1
bcdboot W:\Windows /s S: /f UEFI || exit /b 1
mkdir W:\Windows\Panther
copy %~dp0answer.xml W:\Windows\Panther\unattend.xml || exit /b 1
copy %~dp0audit.cmd W:\audit.cmd || exit /b 1
wpeutil reboot


