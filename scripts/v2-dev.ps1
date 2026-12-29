# Stage pinned development tools without running the Zed installer or installing services.
param([switch]$Ltsc)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$repo = Split-Path $PSScriptRoot
$cache = if ($Ltsc) { "$repo\dist\ltsc" } else { "$repo\dist\v2" }
$apps = "$cache\stage\apps"
$inputs = Get-Content "$repo\config\v2-dev.json" -Raw | ConvertFrom-Json -AsHashtable
$files = @{}
New-Item -ItemType Directory -Force $apps | Out-Null

foreach ($key in $inputs.Keys) {
    $pin = $inputs[$key]
    $file = Join-Path $cache (Split-Path -Leaf $pin.url)
    if ($Ltsc) {
        $existing = Join-Path "$repo\dist\v2" (Split-Path -Leaf $pin.url)
        if ((Test-Path -LiteralPath $existing) -and (Get-FileHash $existing).Hash -eq $pin.sha256) {
            $files[$key] = $existing
            continue
        }
    }
    if (!(Test-Path -LiteralPath $file) -or (Get-FileHash $file).Hash -ne $pin.sha256) {
        curl.exe --fail --location --proto '=https' --silent --show-error --retry 3 --output "$file.part" $pin.url
        if ((Get-FileHash "$file.part").Hash -ne $pin.sha256) { throw "SHA256 mismatch for $key" }
        Move-Item -Force -LiteralPath "$file.part" -Destination $file
    }
    $files[$key] = $file
}

$work = "$cache\dev-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory "$work\acp","$work\ssh","$work\git" | Out-Null
tar.exe -xf $files.innounp -C $work innounp.exe isunzstd.dll
& "$work\innounp.exe" -x -y "-d$work" $files.zed '{code_GetInstallDir}\Zed.exe' '{code_GetInstallDir}\x64\OpenConsole.exe' '{code_GetInstallDir}\conpty.dll' '{code_GetInstallDir}\bin\zed.exe'
Rename-Item -LiteralPath "$work\{code_GetInstallDir}" -NewName zed
tar.exe -xf $files.git -C "$work\git"
tar.exe -xf $files.'codex-acp' -C "$work\acp" codex-acp.exe
$crt = 'Contents/VC/Redist/MSVC/14.44.35112/x64/Microsoft.VC143.CRT'
tar.exe -xf $files.vcrt --strip-components 7 -C "$work\acp" "$crt/vcruntime140.dll" "$crt/vcruntime140_1.dll"
tar.exe -xf $files.openssh --strip-components 1 -C "$work\ssh" OpenSSH-Win64/libcrypto.dll OpenSSH-Win64/ssh.exe OpenSSH-Win64/LICENSE.txt OpenSSH-Win64/NOTICE.txt
Copy-Item -Recurse "$repo\overlay\v2-dev" "$work\defaults"

# Record real imports separately from observed runtime loads. API sets are loader contracts.
$images = foreach ($name in 'zed\Zed.exe','zed\conpty.dll','zed\x64\OpenConsole.exe','acp\codex-acp.exe',
        'ssh\ssh.exe','ssh\libcrypto.dll','git\cmd\git.exe','git\ucrt64\bin\git.exe') {
    $pe = "$work\$name"
    $imports = @{static=@();delay=@()}
    $kind = 'static'
    foreach ($line in dumpbin.exe /nologo /imports $pe) {
        if ($line -match 'Section contains the following delay load imports') { $kind = 'delay' }
        if ($line -match '^    ([\w.-]+)$') { $imports[$kind] += $Matches[1] }
    }
    if (!$imports.static.Count) { throw "No PE imports parsed for $name" }
    [ordered]@{name=$name;sha256=(Get-FileHash $pe).Hash;imports=$imports}
}
$images | ConvertTo-Json -Depth 5 | Set-Content "$cache\dev-imports.json"
Get-ChildItem "$work\acp","$work\git","$work\ssh","$work\zed" -File -Recurse | ForEach-Object {
    [ordered]@{file=$_.FullName.Substring($work.Length+1);sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}
} | ConvertTo-Json | Set-Content "$cache\dev-files.json"

foreach ($dir in $cache,"$cache\stage",$apps) {
    if ((Get-Item -LiteralPath $dir).Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { throw "Unexpected link $dir" }
}
foreach ($part in 'acp','ssh','git','zed','defaults') {
    $target = [IO.Path]::GetFullPath("$apps\$part")
    if ((Split-Path $target) -ne $apps) { throw "Invalid output $target" }
    if (Test-Path -LiteralPath $target) {
        if ((Get-Item -LiteralPath $target).LinkType) { throw "Unexpected link $target" }
        Remove-Item -LiteralPath $target -Recurse -Force
    }
    Move-Item -LiteralPath "$work\$part" -Destination $target
}
Remove-Item -LiteralPath "$work\innounp.exe","$work\isunzstd.dll"
[IO.Directory]::Delete($work)
