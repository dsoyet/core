$ErrorActionPreference = 'Stop'
Start-Transcript -Path C:\Core\init.log -Append
try {
    $key = 'C:\ProgramData\ssh\administrators_authorized_keys'
    icacls.exe $key /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F'
    if ($LASTEXITCODE) { throw 'Key ACL failed' }
    $rule = 'OpenSSH-Server-In-TCP'
    if (Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue) {
        Set-NetFirewallRule -Name $rule -Enabled True -Profile Any -RemoteAddress 10.0.2.2
    } else {
        New-NetFirewallRule -Name $rule -DisplayName 'OpenSSH Server' -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow -RemoteAddress 10.0.2.2
    }
    Set-Service sshd -StartupType Automatic
    $profileConfig = Get-Content C:\Core\m1.json -Raw | ConvertFrom-Json
    foreach ($task in $profileConfig.disabledTasks) {
        $split = $task.LastIndexOf('\') + 1
        Disable-ScheduledTask -TaskPath $task.Substring(0,$split) -TaskName $task.Substring($split) | Out-Null
    }
    Remove-Item -LiteralPath $PSCommandPath
} finally { Stop-Transcript }
