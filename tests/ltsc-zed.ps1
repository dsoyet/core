# Invoked by scripts/ltsc.ps1 on a fresh LTSC test volume only.
function Send-ZedKeys([string]$Keys,[int]$Delay = 250) {
    & "$PSScriptRoot\v2-window.ps1" -Ltsc -Keys $Keys -Delay $Delay
}
function Save-ZedFrame([string]$Name) {
    $image = & "$PSScriptRoot\v2-window.ps1" -Ltsc -Capture "zed-$Name"
    $report.frames[$Name] = (Get-FileHash $image).Hash
}
function Wait-UserProcess([string]$Name) {
    $query = @'
foreach ($i in 1..30) {
    if (Get-Process NAME -IncludeUserName -ErrorAction Ignore | Where-Object UserName -like '*\core') {
        Start-Sleep 1
        return
    }
    Start-Sleep 1
}
throw 'Timed out waiting for NAME'
'@
    Guest ($query.Replace('NAME',$Name))
}

$report = [ordered]@{frames=[ordered]@{}}
$seed = '核心-' + [guid]::NewGuid().ToString('N').Substring(0,8)
$encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($seed))
$prepare = @'
$ErrorActionPreference = 'Stop'
if ((Get-Process Zed,nu,codex-acp -ErrorAction Ignore | Where-Object SessionId -gt 0) -or
    (Get-ChildItem D:\Projects,D:\Codex -Force) -or
    !(Get-Process shell -IncludeUserName | Where-Object UserName -like '*\core')) {
    throw 'Requires a new LTSC desktop and blank project and Codex directories'
}
[IO.File]::WriteAllBytes('D:\Projects\edit.txt',[Convert]::FromBase64String('__BYTES__'))
'@
Guest ($prepare.Replace('__BYTES__',$encoded))
try {
    $monitor = Start-Job -FilePath "$PSScriptRoot\engines.ps1" -ArgumentList $p.Id,60
    Send-ZedKeys 'alt-f2,z' 550
    Start-Sleep 10
    Save-ZedFrame project
    $report.graphics = Guest @'
$ErrorActionPreference = 'Stop'
$proc = Get-Process Zed
@{
    modules=@($proc.Modules.ModuleName -match '^(?:dwrite|d3d11|dxgi|dxvk|vulkan|venera_)')
    selection=@(Get-Content D:\Zed\logs\Zed.log | Where-Object {$_ -match 'Using GPU:'} | Select-Object -Last 2 | ForEach-Object { $_.ToString() })
} | ConvertTo-Json -Compress
'@ | ConvertFrom-Json
    Send-ZedKeys 'ret' 1200
    Send-ZedKeys 'ctrl-p' 600
    Send-ZedKeys 'e,d,i,t,dot,t,x,t,ret' 220
    Start-Sleep 1
    Send-ZedKeys 'ctrl-a,ctrl-c,ctrl-end,ctrl-v,x,ctrl-s'
    Start-Sleep 1
    Save-ZedFrame edited
    $saved = Guest "[Convert]::ToBase64String([IO.File]::ReadAllBytes('D:\Projects\edit.txt'))"
    $report.utf8ClipboardSave = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($saved)).TrimEnd() -ceq "$seed$($seed)x"
    if (!$report.utf8ClipboardSave) { throw 'Zed clipboard or UTF-8 save failed' }

    scp.exe @opts "$PSScriptRoot\v2-git.nu" "$($target):D:/Projects/g.nu"
    $script = @'
mkdir gitlab
let result = (^nu g.nu gitlab | from json)
$result | save git.json
$result
'@
    $script | Set-Content "$out\t.nu" -Encoding utf8NoBOM
    scp.exe @opts "$out\t.nu" "$($target):D:/Projects/"
    Send-ZedKeys 'ctrl-grave_accent'
    Wait-UserProcess nu
    Send-ZedKeys 'n,u,spc,t,dot,n,u,ret' 180
    $report.git = Guest @'
foreach ($i in 1..30) {
    if (Test-Path D:\Projects\git.json) {
        Start-Sleep 1
        Get-Content D:\Projects\git.json -Raw
        return
    }
    Start-Sleep 1
}
throw 'Timed out waiting for Git'
'@ | ConvertFrom-Json
    Save-ZedFrame terminal
    Send-ZedKeys 'ctrl-grave_accent' 500
    # The external thread requests initialization and authentication. Do not sign in.
    Send-ZedKeys 'ctrl-alt-c'
    Wait-UserProcess codex-acp
    Save-ZedFrame acp
    $report.processes = @(Guest @'
Get-Process shell,Zed,nu,codex-acp -IncludeUserName -ErrorAction Ignore |
    Where-Object SessionId -gt 0 | Select-Object Name,Id,SessionId,UserName,WorkingSet64 | ConvertTo-Json -Compress
'@ | ConvertFrom-Json)
    foreach ($name in 'shell','Zed','nu','codex-acp') {
        if (!($report.processes | Where-Object { $_.Name -eq $name -and $_.UserName -like '*\core' })) {
            throw "Missing user process $name"
        }
    }
    if (!$report.git.clean -or !$report.git.utf8 -or $report.git.commits -ne 2) { throw 'Git smoke test failed' }
    if (!($report.graphics.selection -match 'is_software_emulated: false') -or
        $report.graphics.modules -notcontains 'venera_vulkan_virtio.dll' -or
        $report.graphics.modules -notcontains 'dxvk_d3d11.dll' -or $report.graphics.modules -notcontains 'dwrite.dll') {
        throw 'Zed hardware rendering not confirmed'
    }
    Write-Host 'Review zed-edited.png, zed-terminal.png and zed-acp.png for display and sign-in options.'
    Send-ZedKeys 'alt-f4' 1000
} catch {
    $report.failure = $_.Exception.Message
    throw
} finally {
    if ($monitor) {
        Stop-Job $monitor
        $samples = Receive-Job $monitor | Where-Object engine -like '*engtype_3D'
        Remove-Job $monitor
        $report.host3dPeakPercent = ($samples | Measure-Object percent -Maximum).Maximum
    }
    SaveJson $report zed
}
