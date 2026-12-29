$ErrorActionPreference = 'Stop'
$os = Get-CimInstance Win32_OperatingSystem
$processes = Get-Process
$shell = Get-Process shell -IncludeUserName
$profile = Get-CimInstance Win32_UserProfile -Filter "SID='$((Get-LocalUser core).SID.Value)'"
$admin = (Get-LocalGroupMember -SID S-1-5-32-544).SID -contains $profile.SID
if ($shell.UserName -ne "$env:COMPUTERNAME\core" -or !$profile.Loaded -or $admin -or !$shell.SessionId -or
    (Get-Process explorer -ErrorAction Ignore)) { throw 'Unexpected desktop session' }
[ordered]@{
    version = $os.Version
    ubr = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
    usedMiB = (8GB - 1KB * $os.FreePhysicalMemory) / 1MB
    processes = $processes.Count
    services = @(Get-Service | Where-Object Status -eq Running).Count
    shellWorkingSet = $shell.WorkingSet64
    account = $shell.UserName
    profile = $profile.LocalPath
    sid = $profile.SID
    session = $shell.SessionId
    admin = $admin
    launcher = ([wmiclass]'\\.\root\standardcimv2\embedded:WESL_UserSetting').IsEnabled().Enabled
    shellGPU = @($shell.Modules.ModuleName -match 'venera|vulkan')
    dwm = (Get-Process dwm).Id
} | ConvertTo-Json -Compress
