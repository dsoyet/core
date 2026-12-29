# Windows PowerShell, SYSTEM, specialize pass. Never log passwords or answer XML.
$ErrorActionPreference = 'Stop'
if (![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -or $PSScriptRoot -ne 'C:\Core') {
    throw 'Run only during LTSC guest setup'
}
Start-Transcript -Path C:\Core\session.log -Append
try {
    $bytes = New-Object byte[] 32
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $secret = ConvertTo-SecureString ('Aa9!' + [Convert]::ToBase64String($bytes)) -AsPlainText -Force
    $admin = New-LocalUser -Name coreadmin -Password $secret -PasswordNeverExpires
    Add-LocalGroupMember -SID S-1-5-32-544 -Member $admin

    $ssh = 'C:\ProgramData\ssh'
    icacls.exe $ssh /setowner '*S-1-5-18' /T
    if ($LASTEXITCODE) { throw 'SSH owner failed' }
    icacls.exe "$ssh\administrators_authorized_keys" /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F'
    if ($LASTEXITCODE) { throw 'SSH key ACL failed' }
    New-Service -Name sshd -DisplayName 'OpenSSH Server' -BinaryPathName 'C:\Core\sshd\sshd.exe' -StartupType Automatic
    sc.exe privs sshd SeAssignPrimaryTokenPrivilege/SeTcbPrivilege/SeBackupPrivilege/SeRestorePrivilege/SeImpersonatePrivilege
    if ($LASTEXITCODE) { throw 'SSH service privileges failed' }
    New-NetFirewallRule -Name CoreSSH -DisplayName 'Core SSH' -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow -RemoteAddress 10.0.2.2 | Out-Null
    $maintenanceReady = $true

    # The oobeSystem pass has not run yet. Reuse its per-build logon password.
    $answer = [xml](Get-Content C:\Windows\Panther\unattend.xml -Raw)
    $password = $answer.SelectSingleNode("//*[local-name()='AutoLogon']/*[local-name()='Password']/*[local-name()='Value']").InnerText
    if ($password -notlike 'Aa9!*') { throw 'Missing logon password' }
    $user = New-LocalUser -Name core -Password (ConvertTo-SecureString $password -AsPlainText -Force) -PasswordNeverExpires
    if ($user.SID -notin (Get-LocalGroupMember -SID S-1-5-32-545).SID) {
        Add-LocalGroupMember -SID S-1-5-32-545 -Member $user
    }
    Remove-Variable answer,password,secret,bytes

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Core\setup.ps1
    if ($LASTEXITCODE) { throw "Guest setup returned $LASTEXITCODE" }
    $launcher = [wmiclass]'\\.\root\standardcimv2\embedded:WESL_UserSetting'
    $path = 'C:\Core\shell\shell.exe'
    # WESL may return a null ReturnValue even on success. Check actual state.
    # The transient OOBE account still needs the Windows setup desktop.
    $null = $launcher.SetDefaultShell('explorer.exe',0)
    if ($launcher.GetDefaultShell().Shell -ne 'explorer.exe') { throw 'SetDefaultShell failed' }
    $null = $launcher.SetCustomShell($user.SID.Value,$path,$null,$null,0)
    if ($launcher.GetCustomShell($user.SID.Value).Shell -ne $path) { throw 'SetCustomShell failed' }
    $null = $launcher.SetEnabled($true)
    if (!$launcher.IsEnabled().Enabled) { throw 'SetEnabled failed' }
    Write-Host "Shell Launcher enabled for $($user.SID.Value)"
} catch {
    if (!$maintenanceReady) { throw }
    # Keep Windows Setup bootable for SSH repair even if desktop provisioning fails.
    "$($_.Exception.Message) $($_.ScriptStackTrace)" | Set-Content C:\Core\session-error.txt
} finally { Stop-Transcript }
