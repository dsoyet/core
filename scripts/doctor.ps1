. "$PSScriptRoot/common.ps1"
Get-Command pwsh,task,dism.exe,diskpart,bcdboot,reg.exe,ssh,ssh-add,git,Mount-DiskImage,Get-WindowsImage,New-Partition,Format-Volume |
    Select-Object Name,Version,Source | Format-Table
Get-Item $windows,$virtio | Select-Object FullName,Length | Format-List
Toolchain | ConvertTo-Json -Depth 4
$null = PublicKey
ssh-add -l
$hostInfo = Get-CimInstance Win32_ComputerSystem
$hostInfo | Select-Object Name,HypervisorPresent,TotalPhysicalMemory
if (!$hostInfo.HypervisorPresent) { throw 'No hypervisor' }
if (!$admin) { throw 'Build requires an elevated PowerShell session' }
