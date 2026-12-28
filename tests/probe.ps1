$ProgressPreference = 'SilentlyContinue'
$ErrorActionPreference = 'Stop'
$version = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$os = Get-CimInstance Win32_OperatingSystem
$devices = Get-CimInstance Win32_PnPEntity -Filter "Service='viostor' OR Service='netkvm'"
$network = Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True' |
    Where-Object ServiceName -eq netkvm
@{
    name = $env:COMPUTERNAME
    user = $env:USERNAME
    os = $os.Caption
    boot = $os.LastBootUpTime.ToUniversalTime().ToString('o')
    edition = $version.EditionID
    installation = $version.InstallationType
    build = $version.CurrentBuild
    imageState = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\State').ImageState
    devices = @($devices | Select-Object Service,Name,ConfigManagerErrorCode,PNPDeviceID)
    dhcp = $network.DHCPEnabled
    ip = $network.IPAddress
    sshd = (Get-Service sshd).Status.ToString()
    firewall = (Get-NetFirewallRule -Name OpenSSH-Server-In-TCP).Enabled.ToString()
    previousShutdown = (Get-WinEvent -FilterHashtable @{LogName='System';Id=6006,6008} -MaxEvents 1 -ErrorAction SilentlyContinue).Id
} | ConvertTo-Json -Depth 5 -Compress
