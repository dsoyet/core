# Run once on an otherwise unused v2:lab. Its disposable system overlay retains the test profile.
param([string]$Root = "$PSScriptRoot\..")
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$dist = (Resolve-Path "$Root\dist").Path
$state = Get-Content "$dist\v2\test\vm.json" -Raw | ConvertFrom-Json
$run = $state.run
if ([IO.Path]::GetRelativePath("$dist\v2\test",$run) -notmatch '^build-[0-9a-f]{32}\\lab\\[0-9a-f]{32}$' -or
    (Get-Process -Id $state.pid).StartTime.Ticks -ne $state.ticks) {
    throw 'Expected running V2 lab'
}
$opts = @('-F','none','-o','Port=2213','-o','BatchMode=yes','-o','ConnectTimeout=3',
    '-o','StrictHostKeyChecking=yes','-o',"UserKnownHostsFile=$run\known_hosts")
$target = 'Administrator@127.0.0.1'
$env:PATH = "$dist\m20\ucrt64\bin;$env:PATH"
gcc.exe -Wall -Wextra -Werror -Os -s "$PSScriptRoot\logon.c" -o "$run\logon.exe" -ladvapi32 -lnetapi32 -lbcrypt -luserenv
$destination = $target + ':C:/Core/desktop.cmd'
$desktop = "$run\desktop-original.cmd"
scp.exe @opts $destination $desktop
if ((Get-Content $desktop | Out-String) -cne (Get-Content "$PSScriptRoot\..\config\v2\desktop.cmd" | Out-String) -or
    (ssh.exe @opts $target 'ls C:\Core | get name | any { |x| $x =~ "logon" }') -ne 'false') {
    throw 'Expected a clean V2 lab desktop'
}
scp.exe @opts "$run\logon.exe" ($target + ':C:/Core/logon.exe')
if ((ssh.exe @opts $target 'open --raw C:\Core\logon.exe | hash sha256') -ne (Get-FileHash "$run\logon.exe").Hash) {
    throw 'Probe mismatch'
}
@(
    '@C:\Core\logon.exe > C:\Core\logon.log 2>&1'
    '@echo status=%errorlevel% >> C:\Core\logon.log'
    Get-Content $desktop
) | Set-Content "$run\desktop.cmd" -Encoding ascii
try {
    scp.exe @opts "$run\desktop.cmd" $destination
    ssh.exe @opts $target 'shutdown.exe /r /t 2'
    Start-Sleep 5
    $PSNativeCommandUseErrorActionPreference = $false
    foreach ($i in 1..45) {
        $log = ssh.exe @opts $target 'open --raw C:\Core\logon.log' 2>> "$run\logon.err"
        if (!$LASTEXITCODE -and $log -match '^status=') { break }
        Start-Sleep 2
    }
} finally {
    $PSNativeCommandUseErrorActionPreference = $true
    scp.exe @opts $desktop $destination
}
$log | Tee-Object "$run\logon.log"
if (!($log -match '^status=0\s*$') -or $log -notcontains 'admin=0' -or
    !($log -match '^CreateProcessAsUser=') -or !($log -match '^CreateProcessWithToken=') -or
    !($log -match '^CreateProcessWithLogon=')) { throw 'Incomplete probe' }
