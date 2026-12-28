param([switch]$V1)
. "$PSScriptRoot/common.ps1"
$v0 = "$out\v0"
if (!$V1) {
    $own = !(Get-DiskImage -ImagePath $windows).Attached
    try {
        if ($own) { Mount-DiskImage -ImagePath $windows -Access ReadOnly | Out-Null }
        $letter = (Get-DiskImage -ImagePath $windows | Get-Volume).DriveLetter
        if (!$letter) { throw 'No Server Core ISO drive' }
        $sourceBytes = (Get-Item "${letter}:\sources\install.wim").Length
    } finally {
        if ($own) { Dismount-DiskImage -ImagePath $windows | Out-Null }
    }
}
$stages = if ($V1) { 'V0','V1' } else { 'M0','M1','V0' }
$rows = foreach ($stage in $stages) {
    $validation = $stage -in 'V0','V1'
    $parent = if ($validation) { "$out\$($stage.ToLowerInvariant())" } else { "$v0\controls" }
    $id = switch ($stage) {
        M0 { 'cfea26dd4ce34c559620dfc6117135ce' }
        M1 { '311062a72a0c41b4bc2f96d84a6cc89a' }
        default { Get-Content "$parent\current" }
    }
    $dir = if ($validation) { "$parent\build-$id" } else { "$out\build-$id" }
    $build = Get-Content "$dir\build.json" -Raw | ConvertFrom-Json
    $run = Get-Content "$parent\build-$id\active"
    $backend = if ($stage -eq "V1") { "winq" } else { "base" }
    $test = Get-Content "$parent\build-$id\$run\test.json" -Raw | ConvertFrom-Json
    if (!$test.passed -or $test.build -ne $id -or $test.boots.Count -ne 8 -or !$test.counts.files -or
        $test.binary.Hash -ne (Get-FileHash "$out\m20\$backend\qemu-system-x86_64.exe").Hash) {
        throw "$stage requires an accepted $backend run"
    }
    if ($validation) {
        $state = Get-Content "$dir\$run\audit.json" -Raw | ConvertFrom-Json
        $packageSource = "offline DISM"
        $packages = $build.packages.Count
        $drivers = $build.driverCount
    } else {
        $accepted = Get-Content "$dir\active"
        $packageSource = "online DISM $accepted"
        $packages = (Get-Content "$dir\$accepted\inventory.json" -Raw | ConvertFrom-Json).packages.Count
        $drivers = (Get-Content "$dir\$accepted\audit.json" -Raw | ConvertFrom-Json).counts.drivers
    }
    $image = & $img info --output=json "$dir\base.qcow2" | ConvertFrom-Json
    [pscustomobject]@{
        apis=if ($validation) { (Get-Content "$dir\api.json" -Raw | ConvertFrom-Json).apis }
        stage=$stage; build=$id; run=$run; qemu=$test.binary.Hash
        wimBytes=if ($validation) { $build.sourceBytes } else { $sourceBytes }
        customWimBytes=$build.customBytes; qcowBytes=$build.bytes; allocatedBytes=$image.'actual-size'
        genSeconds=$build.genSeconds; applySeconds=$build.applySeconds; convertSeconds=$build.convertSeconds
        buildSeconds=$build.buildSeconds; firstSeconds=$test.boots[0].sshSeconds
        coldSeconds=($test.boots[6..7].sshSeconds | Measure-Object -Average).Average
        warmSeconds=($test.boots[1..5].sshSeconds | Measure-Object -Average).Average
        packages=$packages; drivers=$drivers; packageSource=$packageSource; sample=$test.counts
        pagingFiles=if ($validation) { @($state.root | Where-Object name -match "(pagefile|swapfile)\.sys$") }
        shell=if ($stage -eq "M0") { "cmd" } else { "Nushell" }
        powershell=if ($validation) { ($state.tools | Where-Object name -eq "powershell.exe").present } else { $true }
    }
}
if ($V1) { SaveJson $rows 'v1\comparison' } else { SaveJson $rows 'v0\comparison' }
$rows | Format-Table stage,buildSeconds,allocatedBytes,firstSeconds,coldSeconds,warmSeconds
