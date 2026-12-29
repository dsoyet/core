param([Parameter(Mandatory)][ValidatePattern('^[A-Z]:\\$')][string]$Root)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$repo = Split-Path $PSScriptRoot
if ($Root -eq "$env:SystemDrive\" -or !(Test-Path "$($Root)Windows\System32\config\SYSTEM")) {
    throw 'Expected offline Windows volume'
}
$core = "$($Root)Core"
$out = "$repo\dist\ltsc"
$nu = (Get-Content "$repo\config\m1.json" -Raw | ConvertFrom-Json).nushell
$zip = "$repo\dist\nu-$($nu.version)-x86_64-pc-windows-msvc.zip"
if ((Get-FileHash -LiteralPath $zip).Hash -ne $nu.sha256) { throw 'Invalid Nushell archive' }
tar.exe -xf $zip -C $core nu.exe LICENSE
New-Item -ItemType Directory "$core\shell","$core\apps" | Out-Null
Copy-Item -LiteralPath "$out\cargo\release\shell.exe" "$core\shell"
foreach ($name in 'acp','git','ssh','zed','chromium','defaults','browser-test.html') {
    Copy-Item -Recurse -LiteralPath "$out\stage\apps\$name" "$core\apps"
}
Copy-Item "$repo\overlay\ltsc\apps.ps1","$repo\overlay\config.nu" $core
foreach ($name in 'settings.json','ssh_config') {
    $path = "$core\apps\defaults\$name"
    (Get-Content -LiteralPath $path -Raw).Replace('U:', 'D:') | Set-Content -LiteralPath $path -Encoding utf8NoBOM
}

# Keep user-controlled paths out of the SYSTEM and administrator environments.
$config = (Get-Content "$repo\config\shell.json" -Raw).Replace('U:', 'D:') | ConvertFrom-Json -AsHashtable
foreach ($app in $config.apps) {
    if ($app.path -match '\\(Zed|nu)\.exe$') {
        if (!$app.env) { $app.env = @{} }
        $app.env += @{
            CODEX_HOME = 'D:\Codex'
            XDG_CONFIG_HOME = 'D:\Config'
            GIT_CONFIG_GLOBAL = 'D:\Git\.gitconfig'
            GIT_SSH_COMMAND = 'C:/Core/apps/ssh/ssh.exe -F D:/SSH/config'
        }
    }
}
$config | ConvertTo-Json -Depth 6 | Set-Content "$core\shell\shell.json" -Encoding utf8NoBOM
