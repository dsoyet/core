param([switch]$V0,[switch]$V1,[switch]$V2,[ValidateSet("v1","dx","theme","monitor","support","lsm","gui","no-monitor","diagnostic")][string]$Preset="v1")
. "$PSScriptRoot/common.ps1"
if ($V2) { $V1 = $true; $Preset = 'no-monitor' }
$variant = if ($V2) { 'v2' } elseif ($V1) { 'v1' } else { 'v0' }
if ($V1) { $V0 = $true }
if ($V0) { $out += "\$variant"; CheckDirectory $out }
if (!$admin) { throw 'Run task build from elevated PowerShell' }
$diagnostic = !$V2 -and $V1 -and $Preset -in "lsm","gui","no-monitor","diagnostic"
if (!$diagnostic -and (Test-Path "$out\vm.json")) {
    $vm = Get-Content "$out\vm.json" -Raw | ConvertFrom-Json
    $active = Get-Process -Id $vm.pid -ErrorAction Ignore
    if ($active -and $active.StartTime.Ticks -eq $vm.ticks) { throw 'Stop the current VM before rebuilding' }
}
# Offline candidates can be built while a disposable test child is running.
# Provisioning checks both ports before it can promote a new candidate.
$timer = [Diagnostics.Stopwatch]::StartNew()
$key = PublicKey
$profile = Get-Content config/m1.json -Raw | ConvertFrom-Json
$nu = $profile.nushell
$archive = "$root\dist\nu-$($nu.version)-x86_64-pc-windows-msvc.zip"
if (!(Test-Path $archive)) {
    $url = "https://github.com/nushell/nushell/releases/download/$($nu.version)/$(Split-Path $archive -Leaf)"
    curl.exe --fail --location --silent --show-error --retry 2 -o "$archive.part" $url
    if ((Get-FileHash "$archive.part").Hash -ne $nu.sha256) { throw 'Nushell download verification failed' }
    Move-Item -LiteralPath "$archive.part" -Destination $archive
}
if ((Get-FileHash $archive).Hash -ne $nu.sha256) { throw 'Invalid Nushell archive' }
$id = [guid]::NewGuid().ToString('N')
$work = "$out\build-$id"
New-Item -ItemType Directory $work | Out-Null
icacls.exe $work /inheritance:r /grant:r "*$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value):(OI)(CI)F" '*S-1-5-18:(OI)(CI)F'
$vhd = "$work\disk.vhdx"
$base = "$work\base.qcow2"
$mounted = [Collections.Generic.Stack[string]]::new()
$report = @{
    id = $id
    tools = Toolchain
    stage = "M1"
    profile = $profile
    sources = Get-FileHash scripts/*.ps1,config/*.json,overlay/*.*,Taskfile.yml | Select-Object Path,Hash
}
function Media($path) {
    if (!(Get-DiskImage -ImagePath $path).Attached) {
        Mount-DiskImage -ImagePath $path -Access ReadOnly | Out-Null
        $mounted.Push($path)
    }
    $letter = (Get-DiskImage -ImagePath $path | Get-Volume).DriveLetter
    if (!$letter) { throw "No volume for $path" }
    "$letter"+':'
}
function Target {
    CheckDirectory $out
    CheckDirectory $work
    $file = Get-Item -LiteralPath $vhd
    if ($file.FullName -notin "$out\build-$id\disk.vhdx","$out\build-$id\system.vhdx" -or $file.LinkType) { throw 'Unsafe image path' }
    $image = Get-DiskImage -ImagePath $vhd
    if (!$image.Attached -or $image.ImagePath -ne $vhd -or $image.Size -ne 64GB -or
        $image.DevicePath -notmatch '^\\\\\.\\PhysicalDrive(\d+)$') { throw 'Unexpected VHDX association' }
    $disk = Get-Disk -Number ([int]$Matches[1])
    if ($disk.BusType -ne 'File Backed Virtual' -or $disk.IsBoot -or $disk.IsSystem -or
        $disk.Size -ne 64GB -or !$disk.Path -or ($identity -and $disk.Path -ne $identity) -or
        ($guid -and $disk.Guid -ne $guid)) { throw 'Disk identity mismatch' }
    $disk
}
function Verify($part) {
    $d = Target
    $p = Get-Partition -DriveLetter $part.DriveLetter
    if ($p.DiskNumber -ne $d.Number -or !$part.Guid -or $p.Guid -ne $part.Guid -or
        $p.IsBoot -or $p.IsSystem -or $p.DriveLetter -eq $env:SystemDrive[0]) { throw 'Partition mismatch' }
}
function NewDisk {
    if (Test-Path $vhd) { throw 'VHDX already exists' }
    'create vdisk file="' + $vhd + '" maximum=65536 type=expandable' | Set-Content "$work\create.txt" -Encoding ascii
    diskpart.exe /s "$work\create.txt"
    Mount-DiskImage -ImagePath $vhd -NoDriveLetter | Out-Null
    $mounted.Push($vhd)
    $identity = (Target).Path
    if ((Target).PartitionStyle -ne 'RAW') { throw 'Expected blank disk' }
    Target | Initialize-Disk -PartitionStyle GPT
    $guid = (Target).Guid
    if (!$guid) { throw 'Missing disk GUID' }
}
function OfflineReg {
    Verify $os
    $hive = "HKLM\Core$id"
    reg.exe load $hive "$win\Windows\System32\config\SYSTEM"
    try {
        Verify $os
        reg.exe add "$hive\ControlSet001\Services\sshd" /v Start /t REG_DWORD /d 2 /f
        Verify $os
        $environment = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
            "Core$id\ControlSet001\Control\Session Manager\Environment", $true)
        try {
            $rawPath = $environment.GetValue('Path', $null, 'DoNotExpandEnvironmentNames')
            if (!$rawPath) { throw 'Missing guest PATH' }
            if ($V2) {
                $rawPath += ';C:\Core\apps\git\cmd;C:\Core\apps\acp;C:\Core\apps\ssh;C:\Core\apps\zed'
                $map = [byte[]]([Text.Encoding]::ASCII.GetBytes('DMIO:ID:') + $dataGuid.ToByteArray())
                $devices = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey("Core$id\MountedDevices")
                try { $devices.SetValue('\DosDevices\U:', $map) } finally { $devices.Dispose() }
            }
            $environment.SetValue('Path', $rawPath.TrimEnd(';') + ';C:\Core', $environment.GetValueKind('Path'))
        } finally { $environment.Dispose() }
        foreach ($service in $profile.disabledServices) {
            Verify $os
            $path = "$hive\ControlSet001\Services\$service"
            reg.exe query $path /v Start | Out-Null
            reg.exe add $path /v Start /t REG_DWORD /d 4 /f
        }
    } finally { reg.exe unload $hive }
    Verify $os
    reg.exe load $hive "$win\Windows\System32\config\SOFTWARE"
    try {
        Verify $os
        reg.exe add "$hive\OpenSSH" /v DefaultShell /t REG_SZ /d 'C:\Core\nu.exe' /f
        Verify $os
        reg.exe add "$hive\OpenSSH" /v DefaultShellCommandOption /t REG_SZ /d '-c' /f
    } finally { reg.exe unload $hive }
}
function ServiceImage([string[]]$options) {
    Verify $os
    $PSNativeCommandUseErrorActionPreference = $false
    dism.exe /English /Image:$win\ /LogPath:$work\dism.log /NoRestart @options
    if ($LASTEXITCODE -notin 0,3010) { throw "DISM $options failed: $LASTEXITCODE" }
}
try {
    if ($V0) {
        . "$PSScriptRoot/validation.ps1"
    } else {
        $wim = "$(Media $windows)\sources\install.wim"
        $drivers = Media $virtio
        $images = Get-WindowsImage -ImagePath $wim
        $images | Format-Table ImageIndex,ImageName,ImageDescription
        $match = @($images | Where-Object ImageName -eq 'Windows Server 2025 Standard')
        if ($match.Count -ne 1) { throw 'Expected one Standard image' }
        $info = Get-WindowsImage -ImagePath $wim -Index $match[0].ImageIndex
        $report.wim = $info | Select-Object ImageIndex,ImageName,Version,Architecture,InstallationType,EditionId,Languages
        $report.wim | Format-List
        if ($info.InstallationType -ne 'Server Core' -or $info.EditionId -ne 'ServerStandard' -or
            $info.Architecture -notin '9','x64','amd64' -or $info.Languages -notcontains 'en-US') { throw 'Wrong WIM metadata' }
    }
    $report.media = Get-FileHash $windows,$virtio | Select-Object Path,Hash
    if ($V2 -and $report.media[1].Hash -ne 'E14CF2B94492C3E925F0070BA7FDFEDEB2048C91EEA9C5A5AFB30232A3976331') { throw 'Unexpected VirtIO ISO' }
    $infs = foreach ($driver in 'viostor','NetKVM') {
        Get-Item "$drivers\$driver\2k25\amd64\$driver.inf"
    }
    $report.drivers = foreach ($inf in $infs) {
        @{
            name = $inf.Name
            version = (Select-String -Path $inf.FullName -Pattern '^\s*DriverVer\s*=').Line
            files = Get-FileHash "$($inf.DirectoryName)\*" | Select-Object Path,Hash
        }
    }
    . NewDisk
    if ($V2) { . "$PSScriptRoot/v2-data.ps1" }
    $initial = @(Target | Get-Partition)
    if ($initial.Count) {
        if ($initial.Count -ne 1 -or $initial[0].Type -ne 'Reserved' -or $initial[0].IsBoot -or $initial[0].IsSystem) { throw 'Unexpected initial partitions' }
        $null = Target
        Remove-Partition -InputObject $initial[0] -Confirm:$false
    }
    $letters = @(90..68 | ForEach-Object { [char]$_ } | Where-Object { !([IO.DriveInfo]::GetDrives().Name -contains "$($_):\") })
    $efi = Target | New-Partition -Size 260MB -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
    $reserved = @(Target | Get-Partition | Where-Object Type -eq Reserved)
    if (!$reserved.Count) {
        $reserved = @(Target | New-Partition -Size 16MB -GptType '{e3c9e316-0b5c-4db8-817d-f92df00215ae}')
    }
    if ($reserved.Count -ne 1 -or $reserved[0].Size -ne 16MB) { throw 'Unexpected MSR' }
    $os = Target | New-Partition -UseMaximumSize
    foreach ($p in $efi,$os) {
        $null = Target
        $letter = if ($p.Guid -eq $efi.Guid) { $letters[0] } else { $letters[1] }
        Add-PartitionAccessPath -InputObject $p -AccessPath "$letter`:\"
    }
    $efi = Get-Partition -DiskNumber (Target).Number -PartitionNumber $efi.PartitionNumber
    $os = Get-Partition -DiskNumber (Target).Number -PartitionNumber $os.PartitionNumber
    foreach ($p in $efi,$os) {
        Verify $p
        $fs = if ($p.Guid -eq $efi.Guid) { 'FAT32' } else { 'NTFS' }
        Format-Volume -Partition $p -FileSystem $fs -Confirm:$false | Out-Null
    }
    $win = "$($os.DriveLetter):"
    $esp = "$($efi.DriveLetter):"
    Verify $os
    $start = $timer.Elapsed.TotalSeconds
    dism.exe /English /Apply-Image /ImageFile:$wim /Index:$($info.ImageIndex) /ApplyDir:$win\ /LogPath:$work\dism.log
    $report.applySeconds = $timer.Elapsed.TotalSeconds - $start
    foreach ($inf in $infs) {
        Verify $os
        dism.exe /English /Image:$win\ /Add-Driver /Driver:$($inf.FullName) /LogPath:$work\dism.log
    }
    Verify $os
    if (!$V0) {
        $cap = 'OpenSSH.Server~~~~0.0.1.0'
        $status = dism.exe /English /Image:$win\ /Get-CapabilityInfo /CapabilityName:$cap /LogPath:$work\dism.log
        $status | Write-Host
        if (!($status -match '^State\s*:\s*Installed\s*$')) {
            Verify $os
            dism.exe /English /Image:$win\ /Add-Capability /CapabilityName:$cap /LimitAccess /LogPath:$work\dism.log
        }
        if (!(Test-Path "$win\Windows\System32\OpenSSH\sshd.exe")) { throw 'Missing OpenSSH server' }
        $report.ssh = $cap
        foreach ($feature in $profile.removeFeatures) {
            ServiceImage @('/Disable-Feature',"/FeatureName:$feature",'/Remove')
        }
        foreach ($capability in $profile.removeCapabilities) {
            ServiceImage @('/Remove-Capability',"/CapabilityName:$capability")
        }
    } else {
        Verify $os
        $packages = dism.exe /English /Image:$win\ /Get-Packages /LogPath:$work\dism.log
        $report.packages = @($packages -match "^Package Identity :" -replace "^Package Identity : ","")
        $driverList = dism.exe /English /Image:$win\ /Get-Drivers /All /LogPath:$work\dism.log
        $report.driverCount = @($driverList -match "^Published Name :").Count
        if (!$report.packages.Count -or !$report.driverCount) { throw "Missing inventory" }
    }
    OfflineReg
    Verify $os
    $sshDir = "$win\ProgramData\ssh"
    New-Item -ItemType Directory -Force $sshDir,"$win\Core","$win\Windows\Panther" | Out-Null
    # Only administrators and SYSTEM may write to the guest executable directory.
    Verify $os
    icacls.exe "$win\Core" /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX'
    $nuConfig = "$win\Users\Default\AppData\Roaming\nushell"
    New-Item -ItemType Directory -Force $nuConfig | Out-Null
    Copy-Item overlay/config.nu $nuConfig
    if ($V0) {
        Copy-Item overlay/config.nu "$win\Core"
        if (!(Test-Path "$win\Windows\System32\OpenSSH\sshd.exe")) { throw "Missing sshd" }
        $report.ssh = "Inbox OpenSSH Server"
    }
    tar.exe -xf $archive -C "$win\Core" nu.exe LICENSE
    $report.nuBinary = (Get-FileHash "$win\Core\nu.exe").Hash
    if ($V0) { . "$PSScriptRoot/catalog.ps1" } else {
        Copy-Item config/m1.json "$win\Core"
        Copy-Item overlay/init.ps1 "$win\Core"
    }
    if ($V2) {
        Verify $os
        $report.sources += Get-FileHash config/v2/*,config/v2-*.json,overlay/v2-dev/*,shell/Cargo.*,shell/src/*,shell/user.c,shell/zed-dxvk.* | Select-Object Path,Hash
        if (!(Test-Path "$out\stage\apps\zed\Zed.exe")) { throw 'Run task v2:build to stage applications' }
        $dxvk = Get-Content config/v2-dxvk.json -Raw | ConvertFrom-Json -AsHashtable
        foreach ($file in $dxvk.files.Keys) {
            if ((Get-FileHash "$out\stage\apps\zed\$file").Hash -ne $dxvk.files[$file]) { throw "Invalid Zed library $file" }
        }
        New-Item -ItemType Directory "$win\Core\apps" | Out-Null
        foreach ($app in 'zed','acp','ssh','git','defaults','chromium','browser-test.html') {
            Copy-Item "$out\stage\apps\$app" "$win\Core\apps" -Recurse
        }
        New-Item -ItemType Directory "$win\Core\shell" | Out-Null
        Copy-Item "$out\stage\shell\shell.exe" "$win\Core\shell"
        # The sandboxed renderer needs read/execute access to its own installation.
        icacls.exe "$win\Core\apps\chromium" /grant:r '*S-1-15-2-1:(OI)(CI)RX' '*S-1-15-2-2:(OI)(CI)RX'

        $report.payload = @(Get-ChildItem "$win\Core" -Recurse -File | ForEach-Object {
            @{name=$_.FullName.Substring(3);sha256=(Get-FileHash $_).Hash}
        })
        Get-ChildItem "$win\Windows\System32" -File -Name | Set-Content "$work\system32.txt"
    }
    Copy-Item overlay/sshd_config $sshDir
    Set-Content "$sshDir\administrators_authorized_keys" $key -Encoding ascii
    if (!$V0) {
        $password = 'Aa9!' + [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
        (Get-Content overlay/answer.xml -Raw).Replace('__PASSWORD__',$password) |
            Set-Content "$win\Windows\Panther\unattend.xml"
        Clear-Variable password
    }
    Verify $os
    Verify $efi
    bcdboot.exe "$win\Windows" /s $esp /f UEFI
    if ($V0) { $report.fallbackHash = (Get-FileHash "$esp\EFI\BOOT\BOOTX64.EFI").Hash }
    if (!(Test-Path "$esp\EFI\BOOT\BOOTX64.EFI")) { throw 'Missing fallback loader' }
    Verify $os
    Dismount-DiskImage -ImagePath $vhd | Out-Null
    $null = $mounted.Pop()
    $start = $timer.Elapsed.TotalSeconds
    & $img convert -f vhdx -O qcow2 $vhd $base
    $report.convertSeconds = $timer.Elapsed.TotalSeconds - $start
    (Get-Item $base).IsReadOnly = $true
    $report.image = & $img info --output=json $base | ConvertFrom-Json
    $report.bytes = (Get-Item $base).Length
    $report.buildSeconds = $timer.Elapsed.TotalSeconds
    SaveJson $report "build-$id\build"
    $pointer = if ($V2) { 'candidate' } elseif ($diagnostic) { $Preset } else { "current" }
    Set-Content "$out\$pointer" $id
} finally {
    while ($mounted.Count) {
        try { Dismount-DiskImage -ImagePath $mounted.Pop() | Out-Null }
        catch { Write-Error $_ -ErrorAction Continue; $cleanupFailed = $true }
    }
    if ($V0 -and (Test-Path $vhd) -and !(Get-DiskImage -ImagePath $vhd).Attached) { Remove-Item -LiteralPath $vhd }
    if ($cleanupFailed) { throw 'Unmount failed' }
}
