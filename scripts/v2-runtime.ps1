if (!$unified) {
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
}
if ((Get-FileHash $img).Hash -ne 'D248C5850385C93E74EEB6D33B86052733D03F4C73C89513757998DE0CA00F9A' -or
    (Get-FileHash $code).Hash -ne '3C50FF1F61152D1D859C091714B2EB491FCABA53AEFDB6449714DE12CC31DFAE') {
    throw 'Unexpected QEMU disk utility or UEFI firmware'
}

# Opt in only on a fresh provisioning overlay. Keep the helper off the guest
# after installation. An administrator can copy it back and invoke remove.
function Install-BrowserNetwork {
    $source = "$root\shell\browser-net.c"
    $helper = "$run\browser-net.exe"
    cl.exe /nologo /std:c17 /W4 /WX /MT /O1 /Brepro "/Fo:$run\browser-net.obj" "/Fe:$helper" $source advapi32.lib fwpuclnt.lib
    scp.exe @opts $helper 'Administrator@127.0.0.1:C:/Core/'
    try {
        if ((Guest 'open --raw C:\Core\browser-net.exe | hash sha256') -ne (Get-FileHash $helper).Hash) {
            throw 'Browser network installer mismatch'
        }
        if ((Guest 'C:\Core\browser-net.exe install') -ne 'Installed Chromium web policy') {
            throw 'Guest browser policy installation failed'
        }
        Get-FileHash $source,$helper | Select-Object Path,Hash | ConvertTo-Json | Set-Content "$run\browser-net.json"
    } finally {
        Guest 'rm C:\Core\browser-net.exe'
    }
}
