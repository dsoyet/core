param([switch]$Scan)
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/offline.ps1"
$out += '\ltsc'
CheckDirectory $out
$id = [guid]::NewGuid().ToString('N')
if (!$admin) {
    $log = "$out\build-$id.log"
    $cmd = 'try {{ & ''{0}'' -Scan:{1} *> ''{2}'' }} catch {{ Add-Content -LiteralPath ''{2}'' -Value ($_.Exception.Message + $_.ScriptStackTrace); exit 1 }}'
    $cmd = $cmd -f $PSCommandPath.Replace("'","''"),('$'+$Scan),$log.Replace("'","''")
    $args64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
    $p = Start-Process "$PSHOME\pwsh.exe" -Verb RunAs -WindowStyle Hidden -PassThru -Wait -ArgumentList "-NoProfile -EncodedCommand $args64"
    Get-Content -LiteralPath $log
    exit $p.ExitCode
}

$profile = Get-Content config/ltsc.json -Raw | ConvertFrom-Json
$mounted = [Collections.Generic.Stack[string]]::new()
function Find-LtscImage {
    $images = foreach ($iso in Get-ChildItem (Split-Path $profile.iso) -Filter *.iso -File -Recurse) {
        try {
            $drive = Media $iso.FullName
            foreach ($file in 'install.wim','install.esd') {
                $path = "$drive\sources\$file"
                if (!(Test-Path -LiteralPath $path)) { continue }
                $hash = $null
                foreach ($entry in Get-WindowsImage -ImagePath $path) {
                    $info = Get-WindowsImage -ImagePath $path -Index $entry.ImageIndex
                    if ($info.InstallationType -ne 'Client' -or $info.Build -lt 22000) { continue }
                    if (!$hash) { $hash = (Get-FileHash -LiteralPath $iso.FullName).Hash }
                    [pscustomobject]@{
                        iso = $iso.FullName
                        sha256 = $hash
                        image = $file
                        index = $info.ImageIndex
                        name = $info.ImageName
                        edition = $info.EditionId
                        version = $info.Version
                        language = $info.Languages[$info.DefaultLanguageIndex]
                        architecture = $info.Architecture
                    }
                }
            }
        } catch {
            Write-Warning "$($iso.Name): $_"
        } finally {
            if ($mounted.Count) { Dismount-DiskImage -ImagePath $mounted.Pop() | Out-Null }
        }
    }
    SaveJson @($images) 'media'
    $images | Format-Table name,edition,version,language,index,architecture
    $choice = $images | Where-Object {
        $_.edition -in 'EnterpriseS','IoTEnterpriseS' -and $_.architecture -eq 9
    } | Sort-Object @{Expression={$_.edition -eq 'EnterpriseS'};Descending=$true},
        @{Expression={$_.language -eq 'en-US'};Descending=$true},
        @{Expression={[version]$_.version};Descending=$true},iso,index | Select-Object -First 1
    if (!$choice) { throw 'No Windows 11 Enterprise LTSC AMD64 found' }
    $choice | Format-List
    if ($choice.edition -eq 'IoTEnterpriseS') { Write-Warning 'IoT Enterprise LTSC only. Check fixed-purpose licensing before use.' }
}
if ($Scan) { Find-LtscImage; return }

$work = "$out\build-$id"
$base = "$out\base.qcow2"
if (Test-Path $base) { throw 'LTSC base already exists. Keep it with its overlays and use a clean LTSC output directory for a rebuild.' }
New-Item -ItemType Directory $work | Out-Null
icacls.exe $work /inheritance:r /grant:r "*$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value):(OI)(CI)F" '*S-1-5-18:(OI)(CI)F'
$vhd = "$work\disk.vhdx"
$report = @{ profile = $profile }
try {
    $iso = Media $profile.iso
    $drivers = Media $virtio
    if ((Get-FileHash -LiteralPath $profile.iso).Hash -ne $profile.sha256 -or
        (Get-FileHash -LiteralPath $virtio).Hash -ne $profile.virtioSha256) { throw 'Unexpected LTSC or VirtIO installation media' }
    $wim = "$iso\sources\$($profile.image)"
    $info = Get-WindowsImage -ImagePath $wim -Index $profile.index
    if ($info.InstallationType -ne 'Client' -or $info.EditionId -ne $profile.edition -or
        $info.ImageName -ne $profile.name -or $info.Version -ne $profile.version -or
        $info.Architecture -ne $profile.architecture -or
        $info.Languages[$info.DefaultLanguageIndex] -ne $profile.language) { throw 'Wrong LTSC image metadata' }
    $infs = foreach ($driver in 'viostor','NetKVM') { Get-Item "$drivers\$driver\w11\amd64\$driver.inf" }
    $report.drivers = foreach ($inf in $infs) {
        @{ name=$inf.Name; version=(Select-String -Path $inf.FullName -Pattern '^\s*DriverVer\s*=').Line }
    }
    . NewDisk
    . NewSystemPartitions
    dism.exe /English /Apply-Image /ImageFile:$wim /Index:$($info.ImageIndex) /ApplyDir:$win\ /LogPath:$work\dism.log
    foreach ($inf in $infs) { ServiceImage @('/Add-Driver',"/Driver:$($inf.FullName)") }
    ServiceImage @('/Enable-Feature','/FeatureName:Client-EmbeddedShellLauncher','/All','/LimitAccess')
    Verify $os
    $report.rollup = @(Get-ChildItem "$win\Windows\servicing\Packages\Package_for_RollupFix*.mum" | ForEach-Object {
        $assembly = ([xml](Get-Content -LiteralPath $_.FullName -Raw)).assembly
        @{ kb=$assembly.package.identifier; version=$assembly.assemblyIdentity.version }
    })
    if ($profile.rollup -notin $report.rollup.kb) { throw 'Missing LTSC cumulative update' }
    Write-Host "Stage on $win"
    & "$PSScriptRoot/ltsc-stage.ps1" -Root "$win\"
    Verify $os
    Verify $efi
    bcdboot.exe "$win\Windows" /s $esp /f UEFI
    if (!(Test-Path "$esp\EFI\BOOT\BOOTX64.EFI")) { throw 'Missing fallback loader' }
    bcdedit.exe /store "$esp\EFI\Microsoft\Boot\BCD" /set '{default}' testsigning on
    Dismount-DiskImage -ImagePath $vhd | Out-Null
    $null = $mounted.Pop()
    & $img convert -f vhdx -O qcow2 $vhd "$work\base.qcow2"
    $report.image = & $img info --output=json "$work\base.qcow2" | ConvertFrom-Json
    SaveJson $report "build-$id\build"
    (Get-Item "$work\base.qcow2").IsReadOnly = $true
    [IO.File]::Move("$work\base.qcow2",$base)
    Remove-Item -LiteralPath $vhd
} finally {
    while ($mounted.Count) {
        try { Dismount-DiskImage -ImagePath $mounted.Pop() | Out-Null }
        catch { Write-Error $_ -ErrorAction Continue; $cleanupFailed = $true }
    }
    if ($cleanupFailed) { throw 'Unmount failed' }
}
