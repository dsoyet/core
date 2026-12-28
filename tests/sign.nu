if (hostname.exe | str trim | str lowercase) != 'minwinpc' { error make {msg: 'Wrong guest'} }
let result = (bcdedit.exe /set '{current}' testsigning on | complete)
if $result.exit_code != 0 { error make {msg: $result.stdout} }
$result.stdout
