. "$PSScriptRoot/../scripts/common.ps1"
$state = Get-Content dist/v2/test/vm.json -Raw | ConvertFrom-Json
if ((Get-Process -Id $state.pid).StartTime.Ticks -ne $state.ticks) { throw 'Expected running V2 lab' }
uv run tests/v2-dev.py -Port 2213 -KnownHosts "$($state.run)\known_hosts" | Tee-Object "$($state.run)\dev.json"
