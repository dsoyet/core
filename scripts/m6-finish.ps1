$ErrorActionPreference='Stop'
$dir=(Resolve-Path "$PSScriptRoot\..\dist\m6").Path
Set-Location $dir
Start-Transcript "$dir\finish.log" -Append
$mount="$dir\mount"
if (!(Test-Path $mount)) { New-Item $mount -ItemType Directory | Out-Null }
$wim="$dir\ISOFOLDER\sources\install.wim"
Mount-WindowsImage -Path $mount -ImagePath $wim -Index 1
try {
    $features=Get-WindowsOptionalFeature -Path $mount
    $features | Where-Object FeatureName -Match 'Recall|Copilot|Defender|HypervisorPlatform|Hyper-V-All' | Format-Table FeatureName,State
    Get-WindowsPackage -Path $mount | Where-Object PackageName -Match 'Defender|Recall|Copilot|OneDrive' | Format-Table PackageName,PackageState -Wrap
    $recall=$features | Where-Object FeatureName -eq Recall
    if ($recall -and $recall.State -notlike 'Disabled*') {
        Disable-WindowsOptionalFeature -Path $mount -FeatureName Recall -Remove -NoRestart
        Get-WindowsOptionalFeature -Path $mount -FeatureName Recall | Format-List FeatureName,State
        $save=$true
    }
} finally {
    if ($save) { Dismount-WindowsImage -Path $mount -Save }
    else { Dismount-WindowsImage -Path $mount -Discard }
}
if ($save) {
    & .\bin\cdimage.exe '-bootdata:2#p0,e,bISOFOLDER\boot\etfsboot.com#pEF,e,bISOFOLDER\efi\Microsoft\boot\efisys.bin' -o -m -u2 -udfver102 '-t12/09/2026,00:00:00' -lCORE_W11_X64 ISOFOLDER serviced.iso
    if ($LASTEXITCODE) { throw 'Repack failed' }
    Move-Item minimal.iso initial.iso
    Move-Item serviced.iso minimal.iso
}
Stop-Transcript
