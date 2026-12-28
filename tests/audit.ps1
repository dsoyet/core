$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$cpu = 1..5 | ForEach-Object {
    Start-Sleep 1
    (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
}
$os = Get-CimInstance Win32_OperatingSystem
$disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
$services = @(Get-Service | Where-Object Status -eq Running | ForEach-Object Name)
$processes = @(Get-Process | ForEach-Object Name)
$features = @(Get-WindowsOptionalFeature -Online | Where-Object State -eq Enabled | ForEach-Object FeatureName)
$capabilities = @(Get-WindowsCapability -Online | Where-Object State -eq Installed | ForEach-Object Name)
$drivers = @(Get-WindowsDriver -Online -All | Select-Object Driver,ProviderName,ClassName,@{n='version';e={$_.Version.ToString()}})
@{
    cpuSamplesPercent = $cpu
    cpuMeanPercent = ($cpu | Measure-Object -Average).Average
    freeKiB = $os.FreePhysicalMemory
    usedKiB = $os.TotalVisibleMemorySize - $os.FreePhysicalMemory
    diskUsedBytes = $disk.Size - $disk.FreeSpace
    services = $services
    processes = $processes
    features = $features
    capabilities = $capabilities
    drivers = $drivers
    counts = @{
        services = $services.Count
        processes = $processes.Count
        features = $features.Count
        capabilities = $capabilities.Count
        drivers = $drivers.Count
    }
} | ConvertTo-Json -Depth 5 -Compress
