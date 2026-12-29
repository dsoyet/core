# Independent reproduction of the browser GPU process signature policy.
# Do not change the browser, driver or system policy.
. "$PSScriptRoot\..\scripts\ltsc.ps1" run
cl.exe /nologo /std:c++20 /O1 /MT /EHsc /DCORE_DXGI_ONLY "/Fo$out\dxgi.obj" "/Fe$out\dxgi.exe" tests/v26-dawn.cpp dxgi.lib d3d12.lib
scp.exe @opts "$out\dxgi.exe" "${target}:C:/Core/"
Guest @'
$ErrorActionPreference = 'Stop'
$driver = @(Get-ChildItem C:\Windows\System32\DriverStore\FileRepository\venera.inf_amd64_*\venera_d3d12.dll)
if ($driver.Count -ne 1 -or (Get-FileHash $driver[0].FullName).Hash -ne '7873997217834C8C416CABA9C06894259A9BCD1494D222A8D0BFCA8345D10202') {
    throw 'Unexpected Venera D3D12 driver'
}
$id = [guid]::NewGuid().ToString('N')
$log = "C:\Users\core\AppData\Local\Temp\$id.txt"
$commands = foreach ($mode in 'normal','signed') {
    "C:\Core\dxgi.exe dxgi $mode"
    "C:\Core\dxgi.exe module $mode $($driver[0].FullName)"
}
$action = New-ScheduledTaskAction -Execute cmd.exe -Argument ("/d /c (" + ($commands -join ' & ') + " & echo done) > $log 2>&1")
$principal = New-ScheduledTaskPrincipal -UserId core -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName $id -Action $action -Principal $principal | Out-Null
try {
    Start-ScheduledTask $id
    foreach ($i in 1..30) {
        Start-Sleep 1
        if ((Test-Path $log) -and (Get-Content $log -Tail 1) -eq 'done') {
            Get-Content $log
            return
        }
    }
    throw 'DXGI probe timeout'
} finally { Unregister-ScheduledTask $id -Confirm:$false }
'@ | Tee-Object "$out\dxgi.txt"
