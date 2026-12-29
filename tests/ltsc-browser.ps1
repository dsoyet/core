# Check the native browser with the user's default download directory and sandbox.
$env:PATH = "$root\dist\m20\ucrt64\bin;$env:PATH"
gcc.exe -Os -s tests/screen.c -o "$out\screen.exe" -lgdi32
gcc.exe -Os -s tests/v2-modules.c -o "$out\modules.exe"
scp.exe @opts "$out\modules.exe" "${target}:C:/Core/"
Guest @'
if (Get-Process chrome -ErrorAction Ignore) { throw 'Close Chromium before the smoke test' }
if (Test-Path C:\Users\core\Downloads\core-test.txt) { throw 'Expected a clean download destination' }
'@
& "$PSScriptRoot\v2-window.ps1" -Ltsc -Keys 'ctrl-alt-spc,b' -Delay 500
Guest @'
foreach ($i in 1..30) {
    $socket = Get-NetTCPConnection -State Listen -LocalPort 9222 -ErrorAction Ignore
    if ($socket) { break }
    Start-Sleep 1
}
if (!$socket -or $socket.LocalAddress -ne '127.0.0.1' -or
    (Get-Process -Id $socket.OwningProcess -IncludeUserName).UserName -ne "$env:COMPUTERNAME\core") {
    throw 'Expected Chromium loopback listener owned by core'
}
'@
$forward = @('-N','-o','ExitOnForwardFailure=yes','-L','127.0.0.1:9223:127.0.0.1:9222')
$tunnel = Start-Process ssh.exe -ArgumentList ($opts + $forward + $target) -WindowStyle Hidden -PassThru -RedirectStandardError "$out\browser-ssh.log"
try {
    if ($tunnel.WaitForExit(1200)) { throw 'SSH forwarding failed' }
    $PSNativeCommandUseErrorActionPreference = $false
    bun tests/v2-browser.js $p.Id $out $sshPort "$out\known_hosts"
    $ok = !$LASTEXITCODE
    $PSNativeCommandUseErrorActionPreference = $true
    $result = Get-Content "$out\browser.json" -Raw | ConvertFrom-Json
    if ($result.download.state -eq 'completed') {
        $digest = Guest '(Get-FileHash C:\Users\core\Downloads\core-test.txt).Hash'
        if ($digest -ne '457D45AEBF0555D0490EEC3FD2356E6ABBAC5AAE0BBCA19C373ED7E175A50178') {
            throw 'Download hash mismatch'
        }
        $result | Add-Member downloadSha256 $digest
        SaveJson $result browser
    }
    if (!$ok -or !$result.passed) { throw 'Inspect dist/ltsc/browser.json for individual results' }
} finally {
    if (!$tunnel.HasExited) { $tunnel.Kill() }
}
