@echo off
netsh advfirewall firewall show rule name=v0-ssh >nul || netsh advfirewall firewall add rule name=v0-ssh dir=in action=allow protocol=tcp localport=22 remoteip=10.0.2.2
if not exist "%APPDATA%\nushell" mkdir "%APPDATA%\nushell"
if not exist "%APPDATA%\nushell\config.nu" copy C:\Core\config.nu "%APPDATA%\nushell\config.nu"
(net user & sc query sshd & ipconfig /all & nu.exe --version) >C:\Core\startup.log 2>&1
type C:\Core\startup.log
if exist C:\Core\local-nu nu.exe
