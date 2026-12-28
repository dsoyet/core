. "$PSScriptRoot/common.ps1"
$v0 = "$out\v0"
$own = !(Get-DiskImage -ImagePath $windows).Attached
try {
    if ($own) { Mount-DiskImage -ImagePath $windows -Access ReadOnly | Out-Null }
    $letter = (Get-DiskImage -ImagePath $windows | Get-Volume).DriveLetter
    if (!$letter) { throw 'No Server Core ISO drive' }
    $sourceBytes = (Get-Item "${letter}:\sources\install.wim").Length
} finally {
    if ($own) { Dismount-DiskImage -ImagePath $windows | Out-Null }
}
$rows = foreach ($stage in 'M0','M1','V0') {
    $validation = $stage -eq 'V0'
    $parent = if ($validation) { $v0 } else { "$v0\controls" }
    $id = switch ($stage) {
        M0 { 'cfea26dd4ce34c559620dfc6117135ce' }
        M1 { '311062a72a0c41b4bc2f96d84a6cc89a' }
        V0 { Get-Content "$v0\current" }
    }
    $dir = if ($validation) { "$v0\build-$id" } else { "$out\build-$id" }
    $build = Get-Content "$dir\build.json" -Raw | ConvertFrom-Json
    $run = Get-Content "$parent\build-$id\active"
    $test = Get-Content "$parent\build-$id\$run\test.json" -Raw | ConvertFrom-Json
    if (!$test.passed -or $test.build -ne $id -or $test.boots.Count -ne 8 -or !$test.counts.files -or
        $test.binary.Hash -ne (Get-FileHash "$out\m20\base\qemu-system-x86_64.exe").Hash) {
        throw "$stage requires an accepted official run"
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
SaveJson $rows 'v0\comparison'
$rows | Format-Table stage,buildSeconds,allocatedBytes,firstSeconds,coldSeconds,warmSeconds
