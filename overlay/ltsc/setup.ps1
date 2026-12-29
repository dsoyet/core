# Specialize, LocalSystem. Only the dedicated 32 GiB VirtIO volume may be provisioned.
$ErrorActionPreference = 'Stop'
$disk = @(Get-Disk | Where-Object { ([string]$_.SerialNumber).Trim() -eq 'CoreLTSCData' -and $_.Size -eq 32GB })
if ($disk.Count -ne 1 -or $disk[0].IsBoot -or $disk[0].IsSystem -or $PSScriptRoot -ne 'C:\Core') {
    throw 'Expected LTSC data disk'
}
$fresh = $disk[0].PartitionStyle -eq 'RAW'
if ($fresh) {
    $disk[0] | Initialize-Disk -PartitionStyle GPT -PassThru |
        New-Partition -UseMaximumSize -DriveLetter D |
        Format-Volume -FileSystem NTFS -NewFileSystemLabel CoreLTSC -Confirm:$false | Out-Null
}
if ((Get-Partition -DriveLetter D).DiskNumber -ne $disk[0].Number -or (Get-Volume -DriveLetter D).FileSystemLabel -ne 'CoreLTSC') {
    throw 'Unexpected D: volume'
}
$sid = (Get-LocalUser core).SID.Value
icacls.exe D:\ /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "*${sid}:(OI)(CI)M" /remove:g '*S-1-5-32-545' '*S-1-5-11' '*S-1-1-0'
if ($LASTEXITCODE) { throw 'Cannot secure data volume' }

foreach ($store in 'Root','TrustedPublisher') {
    certutil.exe -addstore -f $store C:\Core\signer.cer
    if ($LASTEXITCODE) { throw "Cannot import Venera signer into $store" }
}
pnputil.exe /add-driver C:\Core\driver\venera.inf /install
if ($LASTEXITCODE -notin 0,3010) { throw "Venera installation failed: $LASTEXITCODE" }
& C:\Core\apps.ps1
exit 0
