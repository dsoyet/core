# Seal a new, read-only system overlay. Never run the daily guest or promote
# this layer into the V2 current, active or provisioned slots.
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/v2-runtime.ps1"
$v2 = "$out\v2"
$build = Get-Content "$v2\current"
if ($build -notmatch '^[a-f0-9]{32}$') { throw 'Invalid V2 build ID' }
$base = "$v2\build-$build"
$parent = Get-Content "$base\provisioned"
if ($parent -notmatch '^[a-f0-9]{32}$') { throw 'Invalid V2 driver layer ID' }
$metadata = Get-Content "$base\build.json" -Raw | ConvertFrom-Json
if ($metadata.id -ne $build -or $metadata.stage -ne 'V2' -or $metadata.profile.packages -ne 'v2.pkg' -or
    $metadata.dataPartition -ne (Get-Content "$v2\data.guid")) { throw 'Unexpected V2 configuration' }
$driver = "$base\$parent\run.qcow2"
$seed = "$v2\seed.qcow2"
foreach ($disk in "$base\base.qcow2",$driver,$seed) {
    $inputDisk = Get-Item -LiteralPath $disk
    if (!$inputDisk.IsReadOnly -or $inputDisk.LinkType) { throw "Unsafe image input $disk" }
}
$image = [guid]::NewGuid().ToString('N')
$folder = "$out\v26\images\$image"
CheckDirectory "$out\v26"
CheckDirectory "$out\v26\images"
New-Item -ItemType Directory $folder | Out-Null
$system = "$folder\system.qcow2"
Write-Host $folder

function Guest([string]$command) {
    ssh.exe @sshArgs $command 2>> "$run\browser-net-ssh.err"
}
function Wait-Guest([string]$previous) {
    $PSNativeCommandUseErrorActionPreference = $false
    foreach ($i in 1..60) {
        if ($qemuProcess.HasExited) { throw 'QEMU exited before SSH became available' }
        $stamp = Guest 'ps -l | where name == winlogon.exe | get start_time | first | format date "%+"'
        if (!$LASTEXITCODE -and $stamp -and $stamp -ne $previous) { return $stamp }
        Start-Sleep 2
    }
    throw 'No new Winlogon session'
}

& "$PSScriptRoot/vm.ps1" lab -V2 | Out-Host
try {
    $vm = Get-Content "$v2\test\vm.json" -Raw | ConvertFrom-Json
    $qemuProcess = Get-Process -Id $vm.pid
    $run = $vm.run
    if ($qemuProcess.StartTime.Ticks -ne $vm.ticks -or
        $run -ne "$v2\test\build-$build\lab\$(Get-Content "$v2\test\build-$build\lab\active")" -or
        $vm.args -notcontains "if=none,id=data,format=qcow2,file=$run\data.qcow2") { throw 'Unexpected lab VM' }
    $common = @('-F','none','-o','BatchMode=yes','-o','ConnectTimeout=3','-o','StrictHostKeyChecking=yes',
        '-o',"UserKnownHostsFile=$run\known_hosts",'-o','PreferredAuthentications=publickey')
    $opts = @('-P','2213') + $common
    $sshArgs = @('-p','2213') + $common + 'Administrator@127.0.0.1'
    $first = Wait-Guest
    Install-BrowserNetwork
    Guest 'shutdown.exe /r /t 2'
    Start-Sleep 5
    $second = Wait-Guest $first
    $filters = Guest 'netsh.exe wfp show filters file=- dir=out verbose=on'
    $filters | Set-Content "$run\browser-net-filters.txt"
    if (@($filters -match '<name>Core Chromium Network Service InternetClient</name>').Count -ne 3 -or
        !($filters -match 'UWP Default Outbound Block Rule')) { throw 'Unexpected persisted policy' }
} finally {
    & "$PSScriptRoot/vm.ps1" stop -V2 -Lab
}
foreach ($pair in @(@("$run\run.qcow2",$driver),@("$run\data.qcow2",$seed))) {
    $info = & $img info --output=json -f qcow2 $pair[0] | ConvertFrom-Json
    if ($info.'full-backing-filename' -ne $pair[1] -or $info.'dirty-flag') { throw 'Unexpected disk chain' }
}
Copy-Item -LiteralPath "$run\run.qcow2" -Destination $system
& $img check -q -f qcow2 $system
(Get-Item $system).IsReadOnly = $true
$manifest = [ordered]@{
    version = 'V2.6-network'
    build = $build
    provisioned = $parent
    image = $image
    sha256 = (Get-FileHash $system).Hash
    dataPartition = $metadata.dataPartition
    seedSha256 = (Get-FileHash $seed).Hash
    provisionedSha256 = (Get-FileHash $driver).Hash
    baseSha256 = (Get-FileHash "$base\base.qcow2").Hash
    metadataSha256 = (Get-FileHash "$base\build.json").Hash
    source = git rev-parse HEAD
    chromium = (Get-Content config/v2-chromium.json -Raw | ConvertFrom-Json).version
    browserNetwork = Get-Content "$run\browser-net.json" -Raw | ConvertFrom-Json | Select-Object @{n='file';e={ Split-Path -Leaf $_.Path }},Hash
    installerQemu = (Get-FileHash "$runtime\qemu-system-x86_64.exe").Hash
    lab = Split-Path -Leaf $run
    boots = @($first,$second)
}
$manifest | ConvertTo-Json -Depth 5 | Set-Content "$folder\image.json"
$manifest
