param([string]$Mount)
$ErrorActionPreference='Stop'
if (!$Mount -or !(Test-Path "$Mount\Windows\System32\config\SOFTWARE")) { throw 'Expected offline Windows' }
$hive='HKU\CoreM6Default'
reg.exe load $hive "$Mount\Users\Default\NTUSER.DAT"
if ($LASTEXITCODE) { throw 'Cannot load offline profile' }
try {
    $run="$hive\Software\Microsoft\Windows\CurrentVersion\Run"
    reg.exe query $run /v OneDriveSetup
    if (!$LASTEXITCODE) {
        reg.exe delete $run /v OneDriveSetup /f
        if ($LASTEXITCODE) { throw 'Cannot remove OneDrive enrollment' }
    }
} finally {
    reg.exe unload $hive
    if ($LASTEXITCODE) { throw 'Cannot unload offline profile' }
}

Get-AppxProvisionedPackage -Path $Mount | Select-Object -ExpandProperty DisplayName
Get-WindowsPackage -Path $Mount | Where-Object PackageName -Match 'Defender|OneDrive|Recall' | Format-Table PackageName,PackageState -Wrap
$features=Get-WindowsOptionalFeature -Path $Mount
$features | Where-Object FeatureName -Match 'Defender|OneDrive|Recall' | Format-Table FeatureName,State
if ($features.FeatureName -contains 'Recall') {
    Disable-WindowsOptionalFeature -Path $Mount -FeatureName Recall -Remove -NoRestart
    Get-WindowsOptionalFeature -Path $Mount -FeatureName Recall | Format-List FeatureName,State
}

