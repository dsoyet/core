. "$PSScriptRoot/common.ps1"
$dir = "$out\m20"
$dest = "$dir\display"
$u = "$dir\ucrt64"
$src = "$dir\scan"
$vr = "$out\v1\blob"
$vrBuild = "$vr-build"
$exe = "$dest\qemu-system-x86_64.exe"
$qemuRev = 'f44472bae896c92452167aed3f2cc3462c8af78d'
$vrRev = 'ff016af3ac3392011b2b31079ca09b9a508fe25b'
$keyRev = 'f5772a62ec52591ff6870b7e8ef32482371f22c6'
$tools = (Get-FileHash "$dir\toolchain.ready").Hash
if ($tools -ne '5650E2FF625C6FEF0FD84A04DAD5BCA18F70558ACCBE761E673EECA764DED93A' -or
    !(Test-Path "$u\include\vulkan\vulkan.h")) { throw 'Expected the M2.0 WINQ toolchain with Vulkan headers' }
$runtime = @(Get-Content "$dir\winq\runtime.json" -Raw | ConvertFrom-Json)
$files = @($runtime.name | Sort-Object -Unique)
if ($files.Count -ne 22 -or $files -notcontains 'qemu-system-x86_64.exe' -or
    $files -notcontains 'libvirglrenderer-1.dll' -or ($files -notmatch '^[A-Za-z0-9_.-]+\.(exe|dll)$')) {
    throw 'Unexpected M2.0 runtime manifest'
}
if (Get-Process -Name qemu-system-x86_64 -ErrorAction Ignore | Where-Object Path -eq $exe) {
    throw 'Display backend in use'
}
function PinnedSource($path,$origin,$revision) {
    if (!(Test-Path $path)) {
        git -c core.autocrlf=false clone --depth=1 --revision=$revision $origin $path
    }
    CheckDirectory $path
    if ((git -C $path rev-parse HEAD) -ne $revision -or (git -C $path status --porcelain)) {
        throw "Expected clean $revision at $path"
    }
}
CheckDirectory $dest
CheckDirectory "$out\v1"
PinnedSource $src https://github.com/dsoyet/winq-emu-qemu.git $qemuRev
PinnedSource "$src\subprojects\keycodemapdb" "$dir\upstream\subprojects\keycodemapdb" $keyRev
PinnedSource $vr https://github.com/dsoyet/winq-emu-virglrenderer.git $vrRev

# QEMU links the M2.0 import library. The optional Win32 export is resolved at runtime.
bash scripts/qemu.sh display
$env:PATH = "$u/bin;$env:PATH"
$env:CC = 'gcc'
$env:PKG_CONFIG_PATH = "$u/lib/pkgconfig"
$env:PYTHONDONTWRITEBYTECODE = '1'
if (!(Test-Path "$vrBuild\build.ninja")) {
    meson setup $vrBuild $vr -Dvenus=true -Dvideo=true -Dtests=false -Dcheck-gl-errors=true
}
ninja -C $vrBuild -j6
Copy-Item "$vrBuild\src\libvirglrenderer-1.dll" $dest -Force
foreach ($file in $runtime) {
    if ($file.name -in 'qemu-system-x86_64.exe','libvirglrenderer-1.dll') { continue }
    $dll = "$u\bin\$($file.name)"
    if ((Get-FileHash $dll).Hash -ne $file.Hash) { throw "M2.0 dependency mismatch $dll" }
    Copy-Item $dll $dest -Force
}
$version = (& $exe --version)[0]
if ($version -notmatch 'version 11\.2\.0 \(winq-11\.2\)') { throw $version }
$files | ForEach-Object { Get-FileHash "$dest\$_" } |
    Select-Object @{n='name';e={Split-Path $_.Path -Leaf}},Hash |
    ConvertTo-Json | Set-Content "$dest\runtime.json"
CheckDirectory "$dest\share"
$firmware = Get-ChildItem "$src\pc-bios\*.bin","$src\pc-bios\*.rom" | Sort-Object Name
$firmware | Copy-Item -Destination "$dest\share" -Force
$bios = @($firmware | ForEach-Object { "share/$($_.Name)" })
CheckDirectory "$dest\licenses"
Copy-Item "$src\COPYING","$src\COPYING.LIB","$src\pc-bios\README" "$dest\licenses" -Force
Copy-Item "$vr\COPYING" "$dest\licenses\virglrenderer.txt" -Force
foreach ($pkg in 'bzip2','dtc','libffi','libgcc','glib2','libiconv','gettext-runtime','libepoxy','libslirp',
    'libwinpthread','ncurses','pcre2','pixman','sdl2-compat','SDL3','zlib','zstd') {
    Copy-Item "$u\share\licenses\$pkg" "$dest\licenses" -Recurse -Force
}
$project = Get-Content "$vrBuild\meson-info\intro-projectinfo.json" -Raw | ConvertFrom-Json
@{
    qemu=$version; qemuCommit=$qemuRev; renderer=$project.version; rendererCommit=$vrRev
    keycodemapdb=$keyRev; toolchainSHA256=$tools; runtimeSHA256=(Get-FileHash "$dest\runtime.json").Hash
    firmware=@($bios | ForEach-Object { @{name=$_;Hash=(Get-FileHash "$dest\$_").Hash} })
} | ConvertTo-Json -Depth 4 | Set-Content "$dest\build.json"
tar.exe -a -cf "$dir\display.zip" -C $dest @files @bios licenses runtime.json build.json
"$((Get-FileHash "$dir\display.zip").Hash)  display.zip" | Tee-Object "$dir\display.zip.sha256"
