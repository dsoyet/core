param([int]$Target,[int]$Seconds=55)
foreach ($i in 1..$Seconds) {
    if (!(Get-Process -Id $Target -ErrorAction Ignore)) { break }
    Get-Counter "\GPU Engine(pid_${Target}_*)\Utilization Percentage" -SampleInterval 1 -MaxSamples 1 -ErrorAction SilentlyContinue | ForEach-Object {
        foreach ($s in $_.CounterSamples) {
            if ($s.CookedValue -gt 0) { [pscustomobject]@{time=$s.Timestamp.ToString('o');engine=$s.InstanceName;percent=$s.CookedValue} }
        }
    }
}
