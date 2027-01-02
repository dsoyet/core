$ErrorActionPreference='Stop'
$root=(Resolve-Path "$PSScriptRoot\..").Path
$iso=(Get-Item 'E:\ISO\en-us_windows_server_2025_updated_dec_2026_x64_dvd_fb0e1986.iso').FullName
if ((Get-DiskImage -ImagePath $iso).Attached) {throw 'Already in use'}
$path="$root\dist\m7\server-readonly"
New-Item $path -ItemType Directory | Out-Null
Start-Transcript "$root\dist\m7\server-readonly.log"
$img=Mount-DiskImage -ImagePath $iso -Access ReadOnly -PassThru
try {
    $wim=($img | Get-Volume).DriveLetter+':\sources\install.wim'
    Mount-WindowsImage -Path $path -ImagePath $wim -Index 2 -ReadOnly
    try {
        $caps=Get-WindowsCapability -Path $path | Where-Object State -eq Installed
        $features=Get-WindowsOptionalFeature -Path $path
        $pkgs=Get-WindowsPackage -Path $path | Where-Object PackageState -eq Installed
        [ordered]@{
            ISO=(Get-Item $iso).Length
            Wim=(Get-Item $wim).Length
            InstalledPackages=$pkgs.Count
            Features=$features.Count
            Enabled=@($features | Where-Object State -eq Enabled).Count
            Capabilities=$caps.Count
            Names=$caps.Name
        } | ConvertTo-Json | Set-Content "$root\evidence\m7\server.json" -Encoding UTF8
    } finally { Dismount-WindowsImage -Path $path -Discard }
} finally { Dismount-DiskImage -ImagePath $iso }
Stop-Transcript
