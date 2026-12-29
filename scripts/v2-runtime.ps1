$bundle = "$root\dist\m20\display.zip"
if ((Get-FileHash $bundle).Hash -ne '5C9F3F900E60F9B43C08A36B8DC01741417B5CB1FB0A6A4D195DD7D489A30ECC') { throw 'Unexpected display archive' }
$runtime = "$root\dist\m20\display"
if (!(Test-Path $runtime)) {
    CheckDirectory $runtime
    tar.exe -xf $bundle -C $runtime
}
if ((Get-FileHash "$runtime\build.json").Hash -ne '9E9C04D6FE2B3261AD607ADC62EC79C4015C369C83087E94C71D87CFFB94F305') { throw 'Unexpected display metadata' }
$meta = Get-Content "$runtime\build.json" -Raw | ConvertFrom-Json
if ((Get-FileHash "$runtime\runtime.json").Hash -ne $meta.runtimeSHA256) { throw 'Runtime manifest mismatch' }
foreach ($entry in $meta.firmware + @(Get-Content "$runtime\runtime.json" -Raw | ConvertFrom-Json)) {
    if ((Get-FileHash "$runtime\$($entry.name)").Hash -ne $entry.Hash) { throw "Display mismatch $($entry.name)" }
}
if ((Get-FileHash $img).Hash -ne 'D248C5850385C93E74EEB6D33B86052733D03F4C73C89513757998DE0CA00F9A' -or
    (Get-FileHash $code).Hash -ne '3C50FF1F61152D1D859C091714B2EB491FCABA53AEFDB6449714DE12CC31DFAE') {
    throw 'Unexpected QEMU disk utility or UEFI firmware'
}
