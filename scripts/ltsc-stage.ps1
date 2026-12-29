param([Parameter(Mandatory)][ValidatePattern('^[A-Z]:\\$')][string]$Root)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$repo = Split-Path $PSScriptRoot
if ($Root -eq "$env:SystemDrive\" -or !(Test-Path "${Root}Windows\System32\config\SYSTEM")) {
    throw 'Expected an offline Windows partition'
}
$core = "${Root}Core"
New-Item -ItemType Directory $core | Out-Null
icacls.exe $core /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX'
$driver = "$repo\dist\v1\driver\venera.inf_amd64_d3399aef217f189c"
$files = Get-Content "$repo\config\v2\driver.json" -Raw | ConvertFrom-Json
New-Item -ItemType Directory "$core\driver" | Out-Null
foreach ($file in $files) {
    $path = Join-Path $driver $file.name
    if ((Get-FileHash $path).Hash -ne $file.sha256) { throw "Venera mismatch $path" }
    Copy-Item -LiteralPath $path "$core\driver"
}
$signer = (Get-AuthenticodeSignature "$core\driver\venera.cat").SignerCertificate
[IO.File]::WriteAllBytes("$core\signer.cer",$signer.RawData)
Copy-Item "$repo\overlay\ltsc\setup.ps1" $core
& "$PSScriptRoot\ltsc-session.ps1" -Root $Root
& "$PSScriptRoot\ltsc-apps.ps1" -Root $Root
icacls.exe "$core\apps\chromium" /grant:r '*S-1-15-2-1:(OI)(CI)RX' '*S-1-15-2-2:(OI)(CI)RX'
$loader = "$repo\dist\m20\ucrt64\bin\vulkan-1.dll"
if ((Get-FileHash $loader).Hash -ne 'B475E2B0F4AB0E15B9C3098FEB433DA68B27F1D898E1B47E049611F9DDF19C9E') {
    throw 'Vulkan loader mismatch'
}
Copy-Item $loader "$core\shell"
