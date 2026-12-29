param([string]$Root = "$PSScriptRoot/..")
$reports = (Resolve-Path -LiteralPath "$Root/dist" -ErrorAction Stop).Path
. "$PSScriptRoot/common.ps1"
CheckDirectory "$out/v2"
$v1 = '35336652e69948f6b59ad5b950793c6d'

function Read-Report($file) {
    if (Test-Path -LiteralPath $file) { Get-Content -LiteralPath $file -Raw | ConvertFrom-Json }
}
function Read-Id($file) {
    if (!(Test-Path -LiteralPath $file)) { return }
    $value = (Get-Content -LiteralPath $file -Raw).Trim()
    if ($value -notmatch '^[0-9a-f]{32}$') { throw 'Invalid build or run ID' }
    $value
}
function Get-Allocation($file) {
    if (Test-Path -LiteralPath $file) {
        (& $img info -U -f qcow2 --output=json $file | ConvertFrom-Json).'actual-size'
    }
}
function Get-PowerRow($stage,$id,$run) {
    $v2 = $stage -eq 'V2'
    $folder = if ($v2) { "$reports/v2" } else { "$reports/v1" }
    $build = "$folder/build-$id"
    $source = Read-Report "$build/build.json"
    if ($source.id -ne $id) { throw "Invalid build for $stage" }
    $p = if ($run) { Read-Report "$run/power.json" }
    if ($p -and ($p.build -ne $id -or $p.clone -ne (Split-Path $run -Leaf))) { throw "Invalid power test for $stage" }
    if ($v2) {
        $parent = Read-Id "$build/provisioned"
        $data = Get-Allocation "$folder/data.qcow2"
        if ($parent) { $parentBytes = Get-Allocation "$build/$parent/run.qcow2" }
    } elseif ($p.parent -match '^[a-f0-9]{32}$') {
        $parentBytes = Get-Allocation "$folder/gpu/build-$id/$($p.parent)/run.qcow2"
    }
    $status = if (!$p) { 'build only' } elseif ($p.passed -and $p.boots.Count -eq 8 -and $p.native) {
        'native power passed'
    } else { 'failed or incomplete' }
    $present = @(foreach ($boot in $p.boots) {
        if (($boot.shell -join " ") -match '\bfirst_present_us=(\d+)') { [long]$Matches[1] / 1000 }
    })
    $last = $p.boots | Select-Object -Last 1
    $adapters = foreach ($a in $last.kmt.adapters) {
        $samples = @($p.idle3d | Where-Object { $_.InstanceName -like "*_luid_$($a.luid)_*" })
        [ordered]@{
            vendor=$a.vendor; localBytes=$a.local.usageBytes; nonlocalBytes=$a.nonlocal.usageBytes
            idle3dMeanPercent=($samples | Measure-Object CookedValue -Average).Average
        }
    }
    $cabs = @(Select-String -LiteralPath "$build/gen.log" -Pattern '\[FilterPackages\]\s+\+ \[.+\.cab\]')
    [pscustomobject]@{
        stage=$stage;build=$id;run=$p.clone;status=$status;qemu=($p.runtime | Select-Object -First 1).Hash
        sourceWimBytes=$source.sourceBytes;customWimBytes=$source.customBytes
        baseAllocatedBytes=Get-Allocation "$build/base.qcow2";provisionedAllocatedBytes=$parentBytes
        overlayAllocatedBytes=if ($run) { Get-Allocation "$run/run.qcow2" }
        dataAllocatedBytes=$data;selectedCabs=if ($cabs) { $cabs.Count }
        packages=$source.packages.Count;drivers=$source.driverCount;buildSeconds=$source.buildSeconds
        firstSshSeconds=if ($p.boots) { $p.boots[0].sshSeconds }
        rebootMeanSeconds=if ($p.boots.Count -ge 6) { ($p.boots[1..5].sshSeconds | Measure-Object -Average).Average }
        coldMeanSeconds=if ($p.boots.Count -eq 8) { ($p.boots[6..7].sshSeconds | Measure-Object -Average).Average }
        partitionUsedBytes=$p.counts.usedBytes;freeKiB=$p.counts.freeKiB;cpuPercent=$p.counts.cpuPercent
        services=$p.counts.services;processes=$p.counts.processes;dlls=$p.counts.dlls
        gpu=$adapters;firstPresentMeanMs=($present | Measure-Object -Average).Average
        shellBytes=if ($p.boots) { ($p.boots[-1].desktop | Select-Object -First 1).mem }
    }
}

$controls = Read-Report "$reports/v1/comparison-$v1-common.json"
$rows = @($controls.rows | Where-Object stage -in M1,V0,V1-candidate)
if ($controls -and (!$controls.commonQemu -or $rows.Count -ne 3 -or $rows[-1].build -ne $v1)) {
    throw 'Mismatched VGA controls'
}
$power = "$reports/v1/power/build-$v1"
if (Test-Path $power) {
    foreach ($file in Get-ChildItem "$power/*/power.json" | Sort-Object LastWriteTimeUtc -Descending) {
        $test = Read-Report $file.FullName
        if ($test.passed -and $test.native -and $test.boots.Count -eq 8) {
            $rows += Get-PowerRow V1-native $v1 $file.DirectoryName
            break
        }
    }
}
$id = Read-Id "$reports/v2/current"
if (!$id) { throw 'Build V2 first' }
$tests = "$reports/v2/test/build-$id"
$clone = Read-Id "$tests/active"
$run = if ($clone) { "$tests/$clone" }
$rows += Get-PowerRow V2 $id $run

# Only associate app samples with the QEMU instance which produced them.
foreach ($folder in "$reports/v2/test","$reports/v2") {
    $vm = Read-Report "$folder/vm.json"
    if (!$vm -or $vm.run -notmatch "[\\/]build-$id[\\/](?:lab[\\/])?[a-f0-9]{32}$") { continue }
    $zed = Read-Report "$folder/zed-gui.json"
    if ($zed.pid -eq $vm.pid -and $zed.first) {
        $zedBytes = ($zed.first.mem | Measure-Object -Sum).Sum
        $zedTime = $zed.firstProcessMs
        if ($zed.acp) { $acpBytes = ($zed.acp.mem | Measure-Object -Sum).Sum }
    }
    $browser = Read-Report "$folder/browser-lifecycle.json"
    if ($browser.qemu -eq $vm.pid -and $browser.processes) {
        $chromeBytes = ($browser.processes.mem | Measure-Object -Sum).Sum
        $listener = $browser.launchToListenerMs
    }
}
$rows[-1] | Add-Member -NotePropertyMembers @{
    zedBytes=$zedBytes;zedToProcessMs=$zedTime;acpBytes=$acpBytes;chromiumBytes=$chromeBytes;chromiumToListenerMs=$listener
}
$columns = 'stage','build','run','status','qemu','sourceWimBytes','customWimBytes','baseAllocatedBytes',
    'provisionedAllocatedBytes','overlayAllocatedBytes','dataAllocatedBytes','selectedCabs','packages','drivers',
    'buildSeconds','firstSshSeconds','rebootMeanSeconds','coldMeanSeconds','partitionUsedBytes','freeKiB',
    @{Name='configuredMinusFreeBytes';Expression={if ($null -ne $_.freeKiB) { 8GB - 1KB * $_.freeKiB }}},
    'cpuPercent','services','processes','dlls','gpu','firstPresentMeanMs','shellBytes','zedBytes','acpBytes',
    'zedToProcessMs','chromiumBytes','chromiumToListenerMs'
SaveJson ([ordered]@{
    scope='Q35 WHPX host, 8 vCPUs and 8 GiB. M1/V0/V1-candidate are VGA controls. V1-native and V2 use Venera. Compare SSH times only within matching QEMU hashes. Null means unavailable.'
    storage='Custom WIM precedes staged tools. Separate allocations for immutable base, provisioned driver layer, test system overlay and persistent data disk. Live disk samples may change.'
    sampling='Last guest sample includes paging, five seconds of CPU and free memory. Configured minus free includes hardware reservations. M1 driver counts are online, Validation counts are offline. DLLs count Windows files.'
    gpu='Last QEMU per-process KMT usage by adapter and mean idle 3D engine counters. Shell first present measures initialization to the first Present call.'
    apps='Nu ps memory by process, summed for multiprocess apps. Zed to process and Chromium to listener include launcher and SSH probes. App GUI success is evaluated separately.'
    rows=@($rows | Select-Object -Property $columns)
}) 'v2/comparison'
$rows | Format-Table stage,status,baseAllocatedBytes,freeKiB,coldMeanSeconds
