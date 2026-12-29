# Specialize, called from setup.ps1 after validating the LTSC data volume.
$ErrorActionPreference = 'Stop'
$path = [Environment]::GetEnvironmentVariable('Path', 'Machine')
[Environment]::SetEnvironmentVariable('Path',
    "C:\Core;C:\Core\apps\git\cmd;C:\Core\apps\ssh;C:\Core\apps\acp;$path", 'Machine')

# Never follow links or update user data on a reused volume.
if ($fresh) {
    foreach ($dir in 'Projects','Zed\config','Git','Codex','SSH','Chromium','Config\nushell','Downloads') {
        New-Item -ItemType Directory "D:\$dir" -Force | Out-Null
    }
    Copy-Item C:\Core\config.nu D:\Config\nushell
    Copy-Item C:\Core\apps\defaults\*.json D:\Zed\config
    Copy-Item C:\Core\apps\defaults\ssh_config D:\SSH\config
    "[core]`npager = cat" | Set-Content D:\Git\.gitconfig -Encoding ascii
}
