param([Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$Baseline)
. "$PSScriptRoot/common.ps1"

function Measurements($id) {
    if ($id -notmatch '^[0-9a-f]{32}$') { throw 'Invalid build ID' }
    $dir = "$out\build-$id"
    $clone = Get-Content "$dir\active"
    if ($clone -notmatch '^[0-9a-f]{32}$') { throw 'Invalid clone' }
    $build = Get-Content "$dir\build.json" -Raw | ConvertFrom-Json
    $test = Get-Content "$dir\$clone\test.json" -Raw | ConvertFrom-Json
    $audit = Get-Content "$dir\$clone\audit.json" -Raw | ConvertFrom-Json
    if (!$test.passed -or $test.boots.Count -ne 8 -or $test.resets.Count -ne 6) {
        throw "Expected a complete regression for $id"
    }
    [ordered]@{
        buildSeconds = $build.buildSeconds
        qcowBytes = $build.bytes
        allocatedAtBuildBytes = $build.image.'actual-size'
        allocatedAfterTestBytes = (& $img info --output=json "$dir\base.qcow2" | ConvertFrom-Json).'actual-size'
        windowsBytes = $audit.diskUsedBytes
        usedKiB = $audit.usedKiB
        freeKiB = $audit.freeKiB
        idleCpuPercent = $audit.cpuMeanPercent
        firstSeconds = $test.boots[0].sshSeconds
        rebootSeconds = ($test.boots[1..5].sshSeconds | Measure-Object -Average).Average
        coldSeconds = ($test.boots[6..7].sshSeconds | Measure-Object -Average).Average
        processes = $audit.counts.processes
        services = $audit.counts.services
        features = $audit.counts.features
        capabilities = $audit.counts.capabilities
        drivers = $audit.counts.drivers
    }
}
$current = Get-Content "$out\current"
if ($Baseline -eq $current) { throw 'Use a distinct M0 build' }
$before = Measurements $Baseline
$after = Measurements $current
$rows = foreach ($key in $before.Keys) {
    [pscustomobject]@{metric=$key;M0=$before[$key];M1=$after[$key];delta=($after[$key] - $before[$key])}
}
SaveJson @{baseline=$Baseline;current=$current;metrics=$rows} "build-$current\comparison"
$rows | Format-Table
