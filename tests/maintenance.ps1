$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$health = dism.exe /English /Online /Cleanup-Image /CheckHealth
if ($LASTEXITCODE -or !($health -match 'No component store corruption detected')) { throw "DISM failed: $health" }
$feature = dism.exe /English /Online /Get-FeatureInfo /FeatureName:NetFx4
if ($LASTEXITCODE -or !($feature -match '^State : Enabled')) { throw '.NET servicing failed' }
$cmd = cmd.exe /d /c ver
if ($LASTEXITCODE) { throw 'cmd failed' }
$services = @(Get-Service sshd,Winmgmt,EventLog,WinRM,WinDefend,mpssvc,Schedule,PlugPlay)
if ($services.Where({$_.Status -ne 'Running'})) { throw 'Required service stopped' }
$files = 'd3d11.dll','d3d12.dll','dxgi.dll','user32.dll','gdi32.dll','WindowsPowerShell\v1.0\powershell.exe'
foreach ($file in $files) {
    if (!(Test-Path "$env:windir\System32\$file")) { throw "Missing $file" }
}
@{
    dism = $health -match 'No component store corruption detected'
    cmd = $cmd -join ''
    drives = @(Get-Volume -DriveLetter C | Select-Object DriveLetter,FileSystem,HealthStatus)
    network = @(Get-NetAdapter | Where-Object Status -eq Up | ForEach-Object Name)
    services = $services.Name
    files = $files
    shell = (Get-ItemProperty HKLM:\SOFTWARE\OpenSSH).DefaultShell
    initRemoved = !(Test-Path C:\Core\init.ps1)
} | ConvertTo-Json -Compress -Depth 4
