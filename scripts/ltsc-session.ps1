param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$repo = Split-Path $PSScriptRoot
if ($Root -notmatch '^[a-z]:\\?$' -or $Root[0] -eq $env:SystemDrive[0] -or
    !(Test-Path "$Root\Windows\System32\config\SYSTEM")) { throw 'Expected offline Windows volume' }

$ssh = "$Root\ProgramData\ssh"
$server = "$Root\Core\sshd"
$panther = "$Root\Windows\Panther"
$pin = (Get-Content "$repo\config\v2-dev.json" -Raw | ConvertFrom-Json).openssh
$zip = foreach ($cache in 'v2','ltsc') {
    $path = "$repo\dist\$cache\$(Split-Path -Leaf $pin.url)"
    if ((Test-Path -LiteralPath $path) -and (Get-FileHash -LiteralPath $path).Hash -eq $pin.sha256) {
        $path
        break
    }
}
if (!$zip) { throw 'Missing pinned OpenSSH package' }
New-Item -ItemType Directory -Force $server,$panther,$ssh | Out-Null
$bins = 'sshd.exe','sshd-auth.exe','sshd-session.exe','ssh-shellhost.exe','ssh-keygen.exe',
    'sftp-server.exe','libcrypto.dll','moduli','sshd_config_default','LICENSE.txt','NOTICE.txt' |
    ForEach-Object { "OpenSSH-Win64/$_" }
tar.exe -xf $zip --strip-components 1 -C $server @bins
icacls.exe $ssh /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-11:(OI)(CI)RX'
(Get-Content "$repo\overlay\sshd_config" -Raw).Replace('AllowUsers administrator','AllowUsers coreadmin').Replace(
    'Subsystem sftp sftp-server.exe','Subsystem sftp C:/Core/sshd/sftp-server.exe') |
    Set-Content "$ssh\sshd_config" -Encoding ascii
PublicKey | Set-Content "$ssh\administrators_authorized_keys" -Encoding ascii
Copy-Item "$repo\overlay\ltsc\session.ps1" "$Root\Core"

# The admin password is generated inside each guest, never in the base image.
$password = 'Aa9!' + [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
(Get-Content "$repo\overlay\ltsc\answer.xml" -Raw).Replace('__PASSWORD__',$password) |
    Set-Content "$panther\unattend.xml" -Encoding utf8
