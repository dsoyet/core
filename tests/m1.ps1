$profileConfig = (Get-Content "$build\build.json" -Raw | ConvertFrom-Json).profile
$inventory = Get-Content "$run\inventory.json" -Raw | ConvertFrom-Json
$audit = Get-Content "$run\audit.json" -Raw | ConvertFrom-Json
foreach ($item in $profileConfig.removeFeatures + $profileConfig.removeCapabilities) {
    if ($item -in $audit.features -or $item -in $audit.capabilities) { throw "Still installed: $item" }
}
foreach ($service in $profileConfig.disabledServices) {
    $entry = $inventory.services | Where-Object name -eq $service
    if ($entry.mode -ne 'Disabled' -or $entry.status -ne 'Stopped') { throw "Unexpected service state: $service" }
}
foreach ($task in $profileConfig.disabledTasks) {
    if (($inventory.tasks | Where-Object path -eq $task).state -ne 'Disabled') { throw "Task still active: $task" }
}
$report.maintenance = Remote maintenance
if (!$report.maintenance.initRemoved -or !$report.maintenance.network -or
    $report.maintenance.shell -ne 'C:\Core\nu.exe' -or $report.maintenance.drives.FileSystem -ne 'NTFS') {
    throw 'Guest management check failed'
}
$base64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes("$root\tests\nu.nu"))
$command = 'let p = (mktemp --suffix .nu); ''{0}'' | decode base64 | save -f $p; ^nu -n $p; rm $p' -f $base64
$report.nu = ssh.exe @sshArgs $command | ConvertFrom-Json
if ($report.nu.version -ne $profileConfig.nushell.version -or $report.nu.total -ne 5 -or
    $report.nu.selected -ne 'beta' -or $report.nu.utf8 -ne [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes('Server Core · 中文 → ✓'))) {
    throw 'Nushell script failed'
}


$report.terminal = & "$root\tests\interactive.ps1"
if ($report.terminal.version -ne $profileConfig.nushell.version) { throw 'Wrong interactive shell version' }
