@echo off
setlocal
if /i not "%username%"=="LabUser" exit /b 1
mode COM1: baud=115200 parity=n data=8 stop=1
if "%1"=="restarted" (
  call :audit >C:\second.txt 2>&1
  type C:\second.txt >COM1
  goto finish
)
call :audit >C:\audit.txt 2>&1
type C:\audit.txt >COM1
reg add HKLM\Software\Microsoft\Windows\CurrentVersion\RunOnce /v CoreCheck /t REG_SZ /d "cmd /c C:\audit.cmd restarted" /f
sfc /verifyonly > C:\sfc.txt
echo SFC=%errorlevel% >COM1
powershell -NoProfile -Command "Get-Content C:\sfc.txt -Encoding Unicode -Tail 5" >COM1
shutdown /r /t 45
exit /b
:finish
echo RebootComplete >COM1
shutdown /s /t 45
exit /b
:audit
echo Desktop %date% %time%
whoami
tasklist /fi "imagename eq explorer.exe"
powershell -NoProfile -Command "Get-CimInstance Win32_OperatingSystem | fl Caption,BuildNumber,LastBootUpTime; Get-ComputerInfo -Property BiosFirmwareType; Get-AppxProvisionedPackage -Online | select -Expand DisplayName; Get-AppxPackage | select -Expand Name; Get-WindowsOptionalFeature -Online | where FeatureName -match 'Hyper-V-All|HypervisorPlatform|Recall' | ft FeatureName,State; Get-WindowsCapability -Online | where Name -match 'Hello|OpenSSH' | ft Name,State; Get-Service AppXSvc,NgcSvc,NgcCtnrSvc,VaultSvc,WebAuthn*,TermService,wuauserv,TrustedInstaller,WinDefend,ssh-agent,WlanSvc,bthserv,Audiosrv,Power | ft Name,Status,StartType; Get-Item $env:windir\system32\webauthn.dll,$env:windir\system32\termsrv.dll | select Name,Length"
where winget
winget --version
ssh -V
if exist "%LocalAppData%\Microsoft\OneDrive\OneDrive.exe" echo OneDrive local installed
if exist "%ProgramFiles%\Microsoft OneDrive\OneDrive.exe" echo OneDrive machine installed
reagentc /info
powercfg /a
dism /online /cleanup-image /checkhealth
echo CheckHealth=%errorlevel%
echo AuditReady
exit /b
