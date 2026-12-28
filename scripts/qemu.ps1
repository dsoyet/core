param([ValidateSet('base','winq')][string]$Backend='base')
. "$PSScriptRoot/common.ps1"
$dir = "$out\m20"
$u = "$dir\ucrt64"
CheckDirectory $dir
$manifest = "$root\..\buildroot\m23.sha256"
if ((Get-FileHash $manifest).Hash -ne '5650E2FF625C6FEF0FD84A04DAD5BCA18F70558ACCBE761E673EECA764DED93A') { throw 'Unexpected MSYS2 manifest' }
if (!(Test-Path "$dir\toolchain.ready") -or (Get-FileHash "$dir\toolchain.ready").Hash -ne (Get-FileHash $manifest).Hash) {
    foreach ($line in Get-Content $manifest) {
        $hash,$name = $line -split '\s+'
        if ((Get-FileHash "$m23\$name").Hash -ne $hash) { throw "Bad package $name" }
        tar.exe -xf "$m23\$name" -C $dir --exclude '.BUILDINFO' --exclude '.MTREE' --exclude '.PKGINFO' --exclude '.INSTALL'
    }
    Copy-Item $manifest "$dir\toolchain.ready" -Force
}
$src = "$dir\upstream"
if (!(Test-Path $src)) {
    git -c core.autocrlf=false clone --depth=1 --branch v11.2.0 https://github.com/qemu/qemu.git $src
}
if ((git -C $src status --porcelain --untracked-files=no) -or (git -C $src rev-parse HEAD) -ne '88504569ca0b866453260fbc01f7990bbbf40b47') { throw 'Unexpected upstream' }
$key = "$src\subprojects\keycodemapdb"
if (!(Test-Path $key)) { git clone --no-hardlinks "$m23\qemu\subprojects\keycodemapdb" $key }
function CheckKeymap($path) {
    if ((git -C $path status --porcelain --untracked-files=no) -or
        (git -C $path rev-parse HEAD) -ne 'f5772a62ec52591ff6870b7e8ef32482371f22c6') { throw 'Unexpected keymap' }
}
CheckKeymap $key
$dest = "$dir\$Backend"
CheckDirectory $dest
if ($Backend -eq 'winq') {
    $port = "$dir\port"
    if (!(Test-Path $port)) {
        git -c core.autocrlf=false clone --depth=1 --branch winq-11.2 https://github.com/dsoyet/winq-emu-qemu.git $port
    }
    if ((git -C $port status --porcelain --untracked-files=no) -or (git -C $port rev-parse HEAD) -ne '6da210f0bc4863e38c8e52d7c1bb2a373e7eace9') {
        throw 'Unexpected WINQ-EMU source'
    }
    if (!(Test-Path "$port\subprojects\keycodemapdb")) {
        git clone --no-hardlinks $key "$port\subprojects\keycodemapdb"
    }
    CheckKeymap "$port\subprojects\keycodemapdb"
    $dll = "$bin\libvirglrenderer-1.dll"
    if ((git -C "$m23\vr" rev-parse HEAD) -ne 'f6b2373b275eb7554d5ede1b898df338920066b3' -or
        (Get-FileHash $dll).Hash -ne 'D5C4C48FB4EAED34BE421C9E1237DE8F27C426284FA52F08E898E122286E8F88') { throw 'Renderer mismatch' }
    Copy-Item $dll $dest
    Copy-Item "$m23\ucrt64\include\virgl" "$u\include" -Recurse -Force
    Copy-Item "$m23\ucrt64\lib\libvirglrenderer.dll.a" "$u\lib"
    (Get-Content "$m23\ucrt64\lib\pkgconfig\virglrenderer.pc") -replace '^prefix=.*',("prefix="+$u.Replace('\','/')) |
        Set-Content "$u\lib\pkgconfig\virglrenderer.pc"
}
bash scripts/qemu.sh $Backend
CheckDirectory "$dest\share"
Copy-Item "$src\pc-bios\*.bin","$src\pc-bios\*.rom" "$dest\share" -Force
$seen = @{}
function Deploy($name) {
    if ($seen[$name]) { return }
    $seen[$name] = $true
    if (Test-Path "$u\bin\$name") { Copy-Item "$u\bin\$name" $dest -Force }
    foreach ($line in (& "$u\bin\objdump.exe" -p "$dest\$name")) {
        if ($line -match 'DLL Name: (\S+)' -and (Test-Path "$u\bin\$($Matches[1])")) { Deploy $Matches[1] }
    }
}
Deploy 'qemu-system-x86_64.exe'
if ($Backend -eq 'winq') {
    Deploy 'libvirglrenderer-1.dll'
    Deploy 'SDL3.dll'
}
$files = @($seen.Keys | Sort-Object)
$files | ForEach-Object { Get-FileHash "$dest\$_" } |
    Select-Object @{n='name';e={Split-Path $_.Path -Leaf}},Hash |
    ConvertTo-Json | Set-Content "$dest\runtime.json"
tar.exe -a -cf "$dir\$Backend.zip" -C $dest @files share runtime.json
& "$dest\qemu-system-x86_64.exe" --version
