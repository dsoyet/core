let token = $env.V0_TOKEN
let file = ($env.USERPROFILE | path join v0.txt)
let key = 'HKCU\CoreV0'
let mark = $'# ($token)'
if $env.V0_INIT == '1' {
    $'中文 ✓ ($token)' | save -f $file
    reg.exe add $key /v Token /d $token /f | ignore
    $"(char newline)($mark)(char newline)" | save --append $nu.config-path
}
let ip = (ipconfig.exe /all | str join)
let services = [sshd viostor netkvm mpssvc] | each {|s|
    let status = (sc.exe query $s)
    if not ($status | str contains 'RUNNING') { error make {msg: $s} }
    $s
}
let processes = (ps -l | select pid name start_time session_id)
let login = ($processes | where name =~ '(?i)^winlogon.exe$' | first)
{
    user: $env.USERNAME
    boot: ($login.start_time | format date '%+')
    services: $services
    ip: $ip
    file: ((open --raw $file) == $'中文 ✓ ($token)')
    registry: (reg.exe query $key /v Token | str contains $token)
    config: (open --raw $nu.config-path | str contains $mark)
    key: (open --raw C:\ProgramData\ssh\ssh_host_ed25519_key.pub | hash sha256)
    processes: $processes
} | to json -r
