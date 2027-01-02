$ErrorActionPreference='Stop'
$os=Get-CimInstance Win32_OperatingSystem
$desktop=Get-Process explorer | Select-Object -First 1
$boot=($desktop.StartTime-$os.LastBootUpTime).TotalSeconds
Start-Sleep -Seconds 90
$samples=1..15 | ForEach-Object {
    $cpu=(Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
    $free=(Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory
    [pscustomobject]@{CPU=$cpu; UsedMiB=($os.TotalVisibleMemorySize-$free)/1024}
    Start-Sleep -Seconds 2
}
$disk=Get-PSDrive C
$proc=Get-Process
$services=Get-Service | Where-Object Status -eq Running
$tasks=Get-ScheduledTask
$pkgs=Get-WindowsPackage -Online | Where-Object PackageState -eq Installed
$features=Get-WindowsOptionalFeature -Online
$caps=Get-WindowsCapability -Online | Where-Object State -eq Installed
[ordered]@{
    BootToExplorerSec=$boot
    UsedBytes=$disk.Used
    Processes=$proc.Count
    NoWindow=@($proc | Where-Object MainWindowHandle -eq 0).Count
    Services=$services.Count
    Tasks=$tasks.Count
    InstalledPackages=$pkgs.Count
    Features=$features.Count
    Enabled=@($features | Where-Object State -eq Enabled).Count
    Capabilities=$caps.Count
    UsedMiB=($samples | Measure-Object UsedMiB -Average).Average
    CPU=($samples | Measure-Object CPU -Average).Average
} | ConvertTo-Json -Compress
$caps.Name
