param(
    [string]$Root = "$PSScriptRoot/..",
    [ValidatePattern('^[0-9a-f]{32}$')][string]$Candidate,
    [switch]$CommonQemu
)
$reports = (Resolve-Path -LiteralPath "$Root/dist" -ErrorAction Stop).Path
. "$PSScriptRoot/common.ps1"
CheckDirectory "$out/v1"
if (!$Candidate) {
    $Candidate = (Get-Content -LiteralPath "$reports/v1/no-monitor" -Raw).Trim()
    if ($Candidate -notmatch '^[0-9a-f]{32}$') { throw 'Invalid no-monitor build ID' }
}

function ReadReport($file) {
    Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
}

function MeasureStage($stage, $id, $run) {
    $server = $stage -eq 'M1'
    $parent = if ($server) { $reports } elseif ($stage -eq 'V0') { "$reports/v0" } else { "$reports/v1" }
    $dir = "$parent/build-$id"
    $build = ReadReport "$dir/build.json"
    if ($build.id -ne $id) { throw "Build mismatch for $stage" }
    $runs = if ($server) { "$reports/v0/controls/build-$id" } else { $dir }
    if ($CommonQemu -and $stage -like 'V1-*') {
        $runs = "$reports/v1/controls/build-$id"
        $run = $null
    }
    if (!$run -and (Test-Path "$runs/active")) { $run = Get-Content -LiteralPath "$runs/active" -Raw }
    $status = 'build only'
    $test = $null
    $paging = $null
    if ($run) {
        $run = $run.Trim()
        if ($run -notmatch '^[0-9a-f]{32}$') { throw "Invalid run ID for $stage" }
        if (Test-Path "$runs/$run/test.json") {
            $record = ReadReport "$runs/$run/test.json"
            if ($record.build -ne $id -or $record.clone -ne $run) { throw "Run mismatch for $stage" }
            $status = 'failed or incomplete'
            if ($record.passed -and $record.boots.Count -eq 8 -and $record.counts.files) {
                $config = $record.vm.args -join ' '
                if ($config -notlike '*-machine q35,usb=off -accel whpx -cpu host -smp 8,sockets=1,cores=8,threads=1 -m 8G -vga std -display none *') {
                    throw "Unexpected VGA configuration for $stage"
                }
                $test = $record
                $status = 'VGA regression passed'
            }
        }
    }
    if ($server) {
        $control = ReadReport "$reports/v0/comparison.json" | Where-Object { $_.build -eq $id -and $_.run -eq $run }
        if (!$control -or $control.qemu -ne $test.binary.Hash) { throw 'Missing matching M1 control' }
        # The original online M1 report omitted paging. These NTFS metadata
        # offsets are specific to the stopped control, record 10199, sequence 3.
        if ($run -eq 'c486c6c826234073b37519128f9b3e4f' -and (Test-Path "$runs/$run/run.qcow2")) {
            $meta = & "$scoop/qemu-io.exe" -r -f qcow2 -c 'read -v 3522125042 24' -c 'read -v 3522125112 16' "$runs/$run/run.qcow2"
            $hex = foreach ($line in $meta) {
                if ($line -match '^[0-9a-f]+:\s+((?:[0-9a-f]{2} ){8,16})') { $Matches[1].Replace(' ','') }
            }
            $data = [Convert]::FromHexString($hex -join '')
            if ($data.Length -eq 40 -and [Text.Encoding]::Unicode.GetString($data,0,24) -eq 'pagefile.sys') {
                $allocated = [BitConverter]::ToUInt64($data,24)
                $size = [BitConverter]::ToUInt64($data,32)
                if ($size -eq $allocated -and $size -le $test.counts.usedBytes) {
                    $paging = @([pscustomobject]@{name='C:\pagefile.sys';size=$size})
                }
            }
        }
    } else {
        $cabs = @(Select-String -LiteralPath "$dir/gen.log" -Pattern '\[FilterPackages\]\s+\+ \[.+\.cab\]')
        if (!$cabs.Count) { throw "Missing GenImage CAB list for $stage" }
        if ($test) {
            $audit = ReadReport "$runs/$run/audit.json"
            $paging = @($audit.root | Where-Object name -Match '\\(pagefile|swapfile)\.sys$')
        }
    }
    $image = & $img info --output=json "$dir/base.qcow2" | ConvertFrom-Json
    [pscustomobject]@{
        stage=$stage; build=$id; preset=$build.profile.packages; run=$run; status=$status
        host=$test.host; qemu=$test.binary.Hash
        sourceWimBytes=if ($server) { $control.wimBytes } else { $build.sourceBytes }
        customWimBytes=$build.customBytes; baseAllocatedBytes=$image.'actual-size'
        overlayAllocatedBytes=$test.overlay.'actual-size'
        selectedCabs=if (!$server) { $cabs.Count }
        packages=if ($server) { $control.packages } else { $build.packages.Count }
        drivers=if ($server) { $control.drivers } else { $build.driverCount }
        apis=if (!$server) { (ReadReport "$dir/api.json").apis }
        buildSeconds=$build.buildSeconds
        firstSshSeconds=if ($test) { $test.boots[0].sshSeconds }
        rebootMeanSeconds=if ($test) { ($test.boots[1..5].sshSeconds | Measure-Object -Average).Average }
        coldMeanSeconds=if ($test) { ($test.boots[6..7].sshSeconds | Measure-Object -Average).Average }
        partitionUsedBytes=$test.counts.usedBytes; pagingFiles=$paging
        pagingEvidence=if ($paging) { if ($server) { 'Offline NTFS file length after shutdown' } else { 'Online root inventory' } }
        nonPagingBytes=if ($paging) { $test.counts.usedBytes - [long]($paging | Measure-Object size -Sum).Sum }
        freeKiB=$test.counts.freeKiB; cpuPercent=$test.counts.cpuPercent
        services=$test.counts.services; processes=$test.counts.processes; dlls=$test.counts.dlls
    }
}

$rows = @(
    MeasureStage M1 311062a72a0c41b4bc2f96d84a6cc89a c486c6c826234073b37519128f9b3e4f
    MeasureStage V0 16874128edb34065a04162028dfd3dab f56f77fdc658469fa1597d2b510ad9fa
    MeasureStage V1-original a5b7c838e69749cc882b6fcd102ef87e cf9e5f39ab0540d39f23849d8da57455
    MeasureStage V1-candidate $Candidate
)
if ($CommonQemu) {
    if (@($rows | Where-Object status -ne 'VGA regression passed').Count -or
        @($rows.qemu | Sort-Object -Unique).Count -ne 1) { throw 'Expected four complete, matching VGA runs' }
}
$suffix = if ($CommonQemu) { '-common' }
SaveJson ([ordered]@{
    scope='Headless VGA controls. GPU results are recorded separately. Null means unavailable or inapplicable.'
    sampling='Q35 WHPX host, 8 vCPUs, 8 GiB. SSH after first boot, five reboots and two cold starts. CPU sampled for five seconds on the last boot. Partition includes paging.'
    commonQemu=[bool]$CommonQemu
    limits='Compare startup times only for matching QEMU hashes. Build loads differ. M1 package and driver counts are online inventory. Validation uses offline DISM and counts explicit GenImage CAB selections separately.'
    unmeasured=@('GPU utilization','VRAM','first frame','FPS','frame latency','CPU pixel transfer','GPU copy','sustained rendering')
    rows=$rows
}) "v1/comparison-$Candidate$suffix"
$rows | Format-Table stage,preset,status,baseAllocatedBytes,freeKiB,coldMeanSeconds
