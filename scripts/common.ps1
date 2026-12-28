$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$ProgressPreference = 'SilentlyContinue'
$root = Split-Path $PSScriptRoot
Set-Location -LiteralPath $root
$out = "$root\dist"
$windows = 'E:\HD\ISO\en-us_windows_server_2025_updated_dec_2026_x64_dvd_fb0e1986.iso'
$virtio = 'E:\HD\ISO\virtio-win.iso'
$scoop = 'C:\ProgramData\Scoop\global\apps\qemu\11.2.0'
$img = "$scoop\qemu-img.exe"
$code = "$scoop\share\edk2-x86_64-code.fd"
$m23 = [IO.Path]::GetFullPath("$root\..\buildroot\dist\m23")
$bin = "$m23\host\bin\bin"
$qemu = "$scoop\qemu-system-x86_64.exe"
$winqExe = "$bin\qemu-system-x86_64.exe"
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(544)
function CheckDirectory($path) {
    if (!(Test-Path -LiteralPath $path)) { New-Item -ItemType Directory -Path $path | Out-Null }
    $item = Get-Item -Force -LiteralPath $path
    if (!$item.PSIsContainer -or $item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { throw "Unsafe directory $path" }
}
CheckDirectory $out
function PublicKey {
    $keys = @(ssh-add -L)
    if ($keys.Count -ne 1 -or $keys[0] -notmatch '^(ssh-rsa|ssh-ed25519|ecdsa-\S+) [A-Za-z0-9+/=]+') { throw 'Expected one agent key' }
    $Matches[0]
}
function Toolchain {
    $accels = & $qemu -accel help
    if ($accels -notcontains 'whpx') { throw 'WHPX unavailable' }
    @{
        qemu = (& $qemu --version)[0]
        convert = (& $img --version)[0]
        binaries = Get-FileHash $qemu,$img,$code | Select-Object Path,Hash
    }
}
function SaveJson($data,$name) {
    $data | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath "$out\$name.json"
}
