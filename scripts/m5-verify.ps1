param([Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$RunId)
. "$PSScriptRoot/common.ps1"
$run = "$out\m5\$RunId"
$cfg = Get-Content config/m5.json -Raw | ConvertFrom-Json
$iso = Get-Item "$run\baseline.iso"
$hash = (Get-FileHash $iso).Hash
if ($hash -ne (Get-Content "$run\baseline.sha256")) { throw 'ISO transfer mismatch' }
$check = "$run\check"
CheckDirectory $check
7z.exe x -y $iso.FullName "-o$check" sources/install.wim sources/boot.wim efi/boot/bootx64.efi | Out-Null
foreach ($name in 'sources/install.wim','sources/boot.wim','efi/boot/bootx64.efi') {
    if (!(Get-Item "$check\$name").Length) { throw "Missing $name" }
}
$wim = Get-Item "$check\sources\install.wim"
$listing = 7z.exe l -slt $wim.FullName 'Program Files\WindowsApps\Microsoft.WindowsStore_*' `
    'Program Files\WindowsApps\Microsoft.DesktopAppInstaller_*' 'Windows\System32\Recovery\Winre.wim' |
    Where-Object { $_ -match '^Comment = <WIM>|^Path = Program Files\\WindowsApps\\[^\\]+$|^Path = Windows\\System32\\Recovery\\Winre.wim$' }
$listing | Set-Content "$run\wim.txt"
$xml = [xml](($listing -match '^Comment = ') -replace '^Comment = ','')[0]
$windows = $xml.WIM.IMAGE.WINDOWS
$build = "$($windows.VERSION.BUILD).$($windows.VERSION.SPBUILD)"
if ($build -ne $cfg.build -or $windows.EDITIONID -ne $cfg.edition -or $windows.ARCH -ne '9' -or
    $windows.LANGUAGES.DEFAULT -ne $cfg.lang -or $xml.WIM.IMAGE.NAME -ne 'Windows 11 Pro') { throw 'Unexpected WIM metadata' }
foreach ($item in 'Microsoft.WindowsStore_', 'Microsoft.DesktopAppInstaller_', 'Winre.wim') {
    if (!($listing -like "*$item*")) { throw "Missing $item" }
}
[ordered]@{
    build=$build; edition=$windows.EDITIONID; lang=$windows.LANGUAGES.DEFAULT
    isoBytes=$iso.Length; wimBytes=$wim.Length; isoSha256=$hash
    index=$xml.WIM.IMAGE.INDEX; arch=$cfg.arch; updateId=$cfg.id; converter=$cfg.converter
    builderSeconds=[math]::Round(((Get-Item "$run\builder.qcow2").LastWriteTimeUtc - (Get-Item "$run\qemu.log").CreationTimeUtc).TotalSeconds)
    builder=[ordered]@{
        qemu=(qemu-system-x86_64.exe --version | Select-Object -First 1)
        qemuSha256=(Get-FileHash (Get-Command qemu-system-x86_64.exe).Source).Hash
        accelerator='WHPX'; cpuCount=8; ramGiB=8; diskGiB=128
        overlayBytes=(Get-Item "$run\builder.qcow2").Length
    }
    scriptSha256=(Get-FileHash "$PSScriptRoot/m5.ps1").Hash
    checks=@('ISO transfer SHA256','UEFI loader','boot.wim','WIM metadata','WindowsStore and DesktopAppInstaller directories','WinRE image path')
    changes='First untrimmed UUP baseline. No custom drivers, features or application exclusions.'
    failures=@()
    untested=@('installation','runtime resources and hardware','functional regression','post-install servicing','repeatability across builds')
    limitations='Static media checks only. Builder time excludes fetch and verification. Component paths do not establish runtime functionality.'
    manifest=$cfg.manifest; converterSha256=$cfg.sha256
    configSha256=(Get-FileHash "$run\source\ConvertConfig.ini").Hash
    batchSha256=(Get-FileHash "$run\source\convert-UUP.cmd").Hash
} | ConvertTo-Json | Tee-Object "$run\baseline.json"
