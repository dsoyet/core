# Reuse the guarded, freshly created system VHDX once to seed a separate data disk.
# Never mount, repartition or convert an existing user disk.
$data = "$out\data.qcow2"
if (Test-Path $data) {
    if ((Get-Item $data).LinkType) { throw 'Unexpected data link' }
    if (!(Get-Item "$out\seed.qcow2").IsReadOnly) { throw 'Missing immutable data template' }
    $dataGuid = [guid](Get-Content "$out\data.guid")
} else {
    if (Test-Path "$out\data.guid") { throw 'Missing user disk, restore it before rebuilding' }
    $part = Target | New-Partition -UseMaximumSize
    $null = Target
    if (!$part.Guid -or $part.IsBoot -or $part.IsSystem) { throw 'Unexpected data partition' }
    Format-Volume -Partition $part -FileSystem NTFS -NewFileSystemLabel CoreData -Confirm:$false | Out-Null
    $dataGuid = [guid]$part.Guid
    $null = Target
    Dismount-DiskImage -ImagePath $vhd | Out-Null
    $null = $mounted.Pop()
    & $img convert -f vhdx -O qcow2 $vhd "$work\seed.qcow2"
    Set-Content "$out\data.guid" $dataGuid
    Copy-Item -LiteralPath "$work\seed.qcow2" -Destination $data
    Move-Item -LiteralPath "$work\seed.qcow2" -Destination "$out\seed.qcow2"
    (Get-Item "$out\seed.qcow2").IsReadOnly = $true
    $vhd = "$work\system.vhdx"
    $identity = $guid = $null
    . NewDisk
}
$report.dataPartition = $dataGuid
