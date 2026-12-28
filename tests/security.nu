let services = [wuauserv TrustedInstaller WinDefend BFE mpssvc sshd] | each {|s|
    let result = (sc.exe query $s | complete)
    {service: $s, result: $result}
}
let tools = [dism.exe pnputil.exe powershell.exe route.exe cmd.exe nu.exe] | each {|tool|
    {name: $tool, present: (which $tool | is-not-empty)}
}
let login = 'HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
{
    root: (ls -a C:\ | select name size | update size {|x| $x.size | into int})
    services: $services
    activeServices: (sc.exe query | lines | where { $in | str starts-with "SERVICE_NAME:" } | each { $in | str replace "SERVICE_NAME: " "" })
    tools: $tools
    firewall: (netsh advfirewall show currentprofile)
    rule: (netsh advfirewall firewall show rule name=v0-ssh verbose)
    login: (reg.exe query $login /v AutoAdminLogon | complete)
    shell: (reg.exe query $login /v Shell | complete)
    dwmFile: ('C:\Windows\System32\dwm.exe' | path exists)
    processes: (ps -l | select name user pid session_id)
    startup: (open --raw C:\Core\startup.log)
    ssh: (sc.exe qc sshd)
    devices: (reg.exe query HKLM\SYSTEM\CurrentControlSet\Enum\PCI /s /v Service | complete)
} | to json -r
