$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$services = Get-Service | ForEach-Object {
    [pscustomobject]@{name=$_.Name;mode="$($_.StartType)";status="$($_.Status)"
        requires=@($_.ServicesDependedOn | ForEach-Object Name)
        dependents=@($_.DependentServices | ForEach-Object Name)}
}
$tasks = Get-ScheduledTask | ForEach-Object {
    [pscustomobject]@{path=$_.TaskPath+$_.TaskName;state="$($_.State)"
        executables=@($_.Actions | ForEach-Object Execute)}
}
@{
    services = $services
    tasks = $tasks
    startup = @(Get-CimInstance Win32_StartupCommand | Select-Object Name,Location)
    processes = @(Get-Process | Select-Object Name,Id,WorkingSet64)
    packages = @(Get-WindowsPackage -Online | Select-Object PackageName,@{n='state';e={$_.PackageState.ToString()}})
    roles = @(Get-WindowsFeature | Where-Object Installed | Select-Object Name,Parent,DependsOn)
} | ConvertTo-Json -Depth 5 -Compress
