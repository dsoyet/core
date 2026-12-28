. "$PSScriptRoot/common.ps1"
$source = "$out\m20\venera-c863fc43aa7841afa68f78c1dea6c181"
$test = Get-Content "$source\test.json" -Raw | ConvertFrom-Json
$qemu = "$out\m20\winq\qemu-system-x86_64.exe"
if ((Get-FileHash $qemu).Hash -ne $test.binary.Hash) { throw 'QEMU mismatch' }
$dir = "$out\v1\driver"
CheckDirectory $dir
$opts = @('-F','none','-o','Port=2206','-o','BatchMode=yes','-o','ConnectTimeout=3','-o','StrictHostKeyChecking=yes',
    '-o','HostKeyAlias=[127.0.0.1]:2201','-o',"UserKnownHostsFile=$($test.parent)\known_hosts")
$login = 'Administrator@127.0.0.1'
$params = $test.args -replace '22201','2206'
$p = Start-Process $qemu -ArgumentList ($params + '-snapshot') -WorkingDirectory $source -PassThru -WindowStyle Hidden -RedirectStandardError "$dir\qemu.err"
try {
    $PSNativeCommandUseErrorActionPreference = $false
    foreach ($attempt in 1..45) {
        if ($p.HasExited) { throw 'Snapshot exited' }
        $name = ssh.exe @opts $login hostname.exe
        if (!$LASTEXITCODE -and $name -eq 'CORE-M1') { break }
        Start-Sleep 2
    }
    $PSNativeCommandUseErrorActionPreference = $true
    if ($name -ne 'CORE-M1') { throw 'Missing M1' }
    scp.exe @opts -r "${login}:/C:/Windows/System32/DriverStore/FileRepository/venera.inf_amd64_d3399aef217f189c" $dir
} finally {
    if (!$p.HasExited -and $name -eq 'CORE-M1') { ssh.exe @opts $login 'shutdown.exe /s /t 2'; $p.WaitForExit(90000) }
}
