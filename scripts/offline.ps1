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
function ServiceImage([string[]]$options) {
    Verify $os
    $PSNativeCommandUseErrorActionPreference = $false
    dism.exe /English /Image:$win\ /LogPath:$work\dism.log /NoRestart @options
    if ($LASTEXITCODE -notin 0,3010) { throw "DISM $options failed: $LASTEXITCODE" }
}
function NewSystemPartitions {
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
}
