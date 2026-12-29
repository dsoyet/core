$profile = Get-Content config/validation-os/profile.json -Raw | ConvertFrom-Json
if ($V1) { $profile.packages = "$Preset.pkg" }
if ($V2) { $profile.packages = 'v2.pkg' }
$windows = $profile.iso
if ((Get-FileHash $windows).Hash -ne $profile.sha256) { throw 'Unexpected Validation ISO' }
$iso = Media $windows

$source = "$iso\ValidationOS.wim"
$images = foreach ($entry in Get-WindowsImage -ImagePath $source) {
    Get-WindowsImage -ImagePath $source -Index $entry.ImageIndex |
        Select-Object ImageIndex,ImageName,ImageDescription,ImageSize,Version,Architecture,Languages,EditionId
}
$images | Format-List
$report.stage = $variant.ToUpperInvariant()
$report.profile = $profile
$report.nushell = $nu
$qemu = "$root\dist\m20\base\qemu-system-x86_64.exe"
if ($V1) { $qemu = "$root\dist\m20\winq\qemu-system-x86_64.exe" }
if ($V2) {
    . "$PSScriptRoot/v2-runtime.ps1"
    $qemu = "$runtime\qemu-system-x86_64.exe"
}
$report.tools = Toolchain
$report.wim = $images[0]
$report.sourceBytes = (Get-Item $source).Length
$report.sources += Get-FileHash config/validation-os/* | Select-Object Path,Hash
$info = $images[0]
if ($info.ImageName -ne "ValidationOS_Install" -or $info.ImageIndex -ne 1 -or $info.Version -ne '10.0.26100.10068' -or
    $info.Architecture -notin '9','x64','amd64' -or $info.Languages -notcontains 'en-US') { throw 'Wrong Validation WIM' }
$gen = "$iso\GenImage\GenImage.cmd"
$dest = "$work\gen"
$mount = "$dest\mnt"
$start = $timer.Elapsed.TotalSeconds
$pkg = "$root\config\validation-os\$($profile.packages)"
$selected = @(Get-Content $pkg)
if (!$selected.Count -or ($selected -notmatch '^Microsoft-[A-Za-z0-9-]+-Package$')) { throw 'Expected explicit CAB names' }
foreach ($package in $selected) {
    if (!(Test-Path "$iso\cabs\Common\neutral\$package.cab") -and
        !($V2 -and (Test-Path "$iso\cabs\Extra\neutral\$package.cab"))) { throw "Missing $package" }
}
foreach ($name in 'VOS_SYSTEM','VOS_SOFTWARE') {
    if (Test-Path "HKLM:\$name") { throw 'GenImage hive name in use' }
}
try {
    & $gen -wim "-PackagesList:$pkg" -SkipDeviceFeatures -NoWait "-OutPath:$dest" "-MountDir:$mount" "-StartupCommand:$root\config\validation-os\start.cmd" > "$work\gen.log"
} finally {
    if (Get-WindowsImage -Mounted | Where-Object Path -eq $mount) {
        Dismount-WindowsImage -Path $mount -Discard
    }
}
$report.genSeconds = $timer.Elapsed.TotalSeconds - $start
$wim = "$dest\ValidationOS-1.wim"
$report.customBytes = (Get-Item $wim).Length
$drivers = Media $virtio
