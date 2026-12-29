$pins = @{
    "$m23\d3d-m23.exe" = "2331704E4E00B564EB27F61B7D41485D44A71CA167FD512F454D139C52E5D957"
    "$m23\draw-m23.exe" = "6C67D4C50FF83998FBBE08D16EE440A8FBF3C9D8075016C4EE11A23CAA1A8A7A"
    "$root\dist\m20\ucrt64\bin\vulkan-1.dll" = "B475E2B0F4AB0E15B9C3098FEB433DA68B27F1D898E1B47E049611F9DDF19C9E"
}
foreach ($file in $pins.Keys) {
    if ((Get-FileHash $file).Hash -ne $pins[$file]) { throw "Probe mismatch $file" }
}
$driver = "$root\dist\v1\driver\venera.inf_amd64_d3399aef217f189c"
if ($V2) {
    $files = Get-Content config/v2/driver.json -Raw | ConvertFrom-Json
    if (@(Get-ChildItem $driver -Force).Count -ne $files.Count) { throw 'Unexpected driver package' }
    foreach ($item in $files) {
        if ((Get-FileHash "$driver\$($item.name)").Hash -ne $item.sha256) { throw "Driver mismatch $($item.name)" }
    }
}
$cat = "$driver\venera.cat"
if ((Get-FileHash $cat).Hash -ne '1A97AE955B4BD8CBD71CF3DCC43AEBED5E4CB94AF978593E336570C4540A86AA') { throw 'Unexpected M2.0 catalog' }
[IO.File]::WriteAllBytes("$run\signer.cer",(Get-AuthenticodeSignature $cat).SignerCertificate.RawData)
gcc.exe -Os -Wall -s tests/signer.c -o "$run\signer.exe" -lcrypt32
gcc.exe -Os -Wall -s tests/device.c -o "$run\device.exe" -lcfgmgr32
scp.exe @opts "$run\device.exe" "$run\signer.exe" "$run\signer.cer" "$m23\d3d-m23.exe" "$m23\draw-m23.exe" "$root\dist\m20\ucrt64\bin\vulkan-1.dll" tests/sign.nu 'Administrator@127.0.0.1:C:/Core/'
scp.exe @opts -r $driver 'Administrator@127.0.0.1:C:/Core/driver'
Guest 'nu C:\Core\sign.nu'
RestartGuest
function Probe($command,$name) {
    $result = Guest ("($command | complete) | to json -r") | ConvertFrom-Json
    if ($null -eq $result.exit_code) { throw "No exit status for $name" }
    $result | ConvertTo-Json | Set-Content "$run\$name.json"
    $result | Format-List | Out-Host
    $result.exit_code
}
Guest 'C:\Core\signer.exe'
$exit = Probe 'pnputil.exe /add-driver C:\Core\driver\venera.inf /install' install
if ($exit -notin 0,3010) {
    Guest 'open --raw C:\Windows\INF\setupapi.dev.log | lines | last 100' | Set-Content "$run\setup.log"
    throw "Setup failed $exit"
}
Get-Content config/validation-os/start.cmd | Set-Content "$run\start.cmd" -Encoding ascii
Add-Content "$run\start.cmd" 'call C:\Core\gpu.cmd'
scp.exe @opts tests/gpu.cmd 'Administrator@127.0.0.1:C:/Core/'
scp.exe @opts "$run\start.cmd" 'Administrator@127.0.0.1:C:/Windows/start.cmd'
& "$run\window.exe" list | Set-Content "$run\adapters.txt"
$counter = Start-Job -FilePath "$root\tests\engines.ps1" -ArgumentList $p.Id,22
RestartGuest
ValidationAudit
$driverState = Guest 'sc.exe query VioGpu3D'
$driverState | Set-Content "$run\driver.txt"
if (!($driverState -match 'RUNNING')) { throw 'VioGpu3D not running' }
Guest 'pnputil.exe /enum-devices /class Display' | Tee-Object "$run\display.txt"
$problem = Probe 'C:\Core\device.exe' pnp
Guest 'reg.exe query HKLM\SYSTEM\CurrentControlSet\Control\Class /s /v VulkanDriverName' | Tee-Object "$run\icd.txt"
foreach ($n in 1..60) {
    if ((Guest 'ls C:\Core | where name =~ done.txt | is-not-empty') -eq 'true') { break }
    Start-Sleep 1
}
$failed = @()
foreach ($name in 'devices','d3d11','d3d12','vk0','vk1') {
    $lines = Guest "open --raw C:\Core\$name.txt"
    $lines | Set-Content "$run\$name.txt"
    $lines | Select-String 'center=|failed:|failed 8|device\[' | Select-Object -First 4 | ForEach-Object Line
    $expected = if ($name -like 'vk*') { 6 } else { 1 }
    if ($name -eq 'devices') {
        if (!($lines -match '10de:27e0') -or !($lines -match '8086:a788')) { $failed += $name }
    } elseif (@($lines -match 'center=ff0000ff corner=ffff0000').Count -ne $expected) { $failed += $name }
    if ($name -like 'vk*') {
        $vendor = if ($name -eq 'vk0') { 'NVIDIA' } else { 'Intel' }
        if (@($lines -match 'VENUS-DRAW-PASS').Count -ne 6 -or
            @($lines -match "^GPU .*V(enus|irtio).*$vendor.*driver venus").Count -ne 6) { $failed += $name }
    } elseif ($name -like 'd3d*' -and !($lines -match 'Venera .*1af4:1050 flags=0')) { $failed += $name }
}
$activity = Receive-Job $counter -Wait -AutoRemoveJob
$activity | Select-Object time,engine,percent | Export-Csv "$run\engines.csv"
$adapters = @(Get-Content "$run\adapters.txt" | Where-Object { $_ -match '^adapter=(10de:27e0|8086:a788)' })
if ($adapters.Count -ne 2) { throw 'Expected both host adapters' }
foreach ($adapter in $adapters) {
    $luid = ($adapter -split ' ')[2]
    if (!($activity.engine -match "$($luid)_.*engtype_3d")) { $failed += $luid }
}
if ($problem -or $failed) { throw "PnP=$problem failed probes $failed" }
