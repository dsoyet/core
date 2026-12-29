# Reuse the M2.0 toolchain and V1 manifest without modifying either release.
[CmdletBinding(DefaultParameterSetName='Build')]
param(
    [Parameter(ParameterSetName='Package')][switch]$PackageOnly,
    [Parameter(ParameterSetName='Audit')][switch]$AuditOnly
)
. "$PSScriptRoot/common.ps1"
$pin = Get-Content config/v27.json -Raw | ConvertFrom-Json
$base = "$out\m20"
$u = "$base\ucrt64"
$src = "$base\native"
$vr = "$out\v1\native-renderer"
$vrBuild = "$vr-build"
$release = "$out\v27"
$variants = 'native-min','native-compat'
$exe = 'qemu-system-x86_64.exe'
$dll = 'libvirglrenderer-1.dll'
$legacy = 'SDL2.dll','SDL3.dll','libncursesw6.dll'
$renderer = $dll,'libepoxy-0.dll','libgcc_s_seh-1.dll','libwinpthread-1.dll'
$runtime = @(Get-Content "$base\winq\runtime.json" -Raw | ConvertFrom-Json)
$names = @($runtime.name | Sort-Object -Unique)
if ($names.Count -ne 22 -or $runtime.Count -ne 22 -or ($names -notmatch '^[A-Za-z0-9_.-]+\.(exe|dll)$') -or
    (($renderer + $legacy + $exe) | Where-Object { $_ -notin $names })) { throw 'Expected the M2.0 runtime' }
if ((Get-FileHash "$base\toolchain.ready").Hash -ne $pin.toolchainSHA256 -or
    !(Test-Path "$u\include\vulkan\vulkan.h")) { throw 'Expected the pinned M2.0 toolchain' }

function Confirm-Source($path, $url, $rev) {
    if ($rev -notmatch '^[0-9a-f]{40}$') { throw 'Expected a full Git commit' }
    if (!(Test-Path $path) -and !$PackageOnly) {
        git -c core.autocrlf=false clone --depth=1 --revision=$rev $url $path
    }
    if (!(Test-Path "$path\.git") -or (git -C $path rev-parse HEAD) -ne $rev -or
        (git -C $path status --porcelain)) { throw "Expected clean $rev at $path" }
}
function Confirm-Configuration($variant) {
    $hostConfig = Get-Content "$base\$variant\config-host.h"
    $target = Get-Content "$base\$variant\x86_64-softmmu-config-target.h"
    $enabled = 'WIN32_VULKAN','OPENGL'
    $disabled = @('GTK')
    if ($variant -eq 'native-min') {
        $disabled += 'SDL','SDL_IMAGE','AUDIO_SDL','VNC','CURSES','DBUS_DISPLAY'
    } else {
        $enabled += 'SDL'
    }
    foreach ($key in $enabled) {
        if (!($hostConfig -match "^#define CONFIG_$key(?:\s|$)")) { throw "Missing $key in $variant" }
    }
    foreach ($key in $disabled) {
        if ($hostConfig -notcontains "#undef CONFIG_$key") { throw "Unexpected $key in $variant" }
    }
    if ($target -notcontains '#define CONFIG_WHPX 1' -or !($hostConfig -match '^#define VIRGL_VERSION_MAJOR ')) {
        throw "Expected WHPX and VirGL in $variant"
    }
    [ordered]@{enabled=$enabled + 'WHPX' + 'VIRGL'; disabled=$disabled}
}
function Get-Imports($folder, $files, $compat) {
    foreach ($file in $files) {
        $imports = [ordered]@{static=@(); delay=@()}
        $kind = 'static'
        foreach ($line in dumpbin.exe /nologo /imports "$folder\$file") {
            if ($line -match 'Section contains the following delay load imports') { $kind = 'delay' }
            if ($line -notmatch '^    ([\w.-]+\.dll)\s*$') { continue }
            $dep = $Matches[1]
            if (!$compat -and $dep -match '^(lib)?(sdl|gtk|ncurses)') { throw "$file imports $dep ($kind)" }
            if ($dep -notin $files -and $dep -notmatch '^(api|ext)-ms-' -and
                !(Test-Path -LiteralPath "$env:SystemRoot\System32\$dep")) { throw "$file requires missing $dep" }
            $imports[$kind] += $dep
        }
        if (!$imports.static.Count) { throw "Cannot parse PE imports for $file" }
        [ordered]@{name=$file; imports=$imports}
    }
}
function Get-Inventory($folder, $files) {
    foreach ($name in $files) {
        [ordered]@{name=$name; Hash=(Get-FileHash -LiteralPath "$folder\$name").Hash}
    }
}
function Confirm-Archive($folder) {
    $zip = "$folder.zip"
    $hash = (Get-FileHash $zip).Hash
    if ((Get-Content "$zip.sha256") -ne "$hash  $(Split-Path $zip -Leaf)") { throw "Checksum mismatch $zip" }
    $inventory = Get-Content "$folder\files.json" -Raw | ConvertFrom-Json
    $archive = [IO.Compression.ZipFile]::OpenRead($zip)
    try {
        $entries = @($archive.Entries | Where-Object Name)
        $list = @($inventory.name) + 'files.json'
        $disk = Get-ChildItem $folder -Recurse -File -Force | ForEach-Object {
            [IO.Path]::GetRelativePath($folder, $_.FullName).Replace('\','/')
        }
        if ((Compare-Object $list $entries.FullName) -or (Compare-Object $list $disk)) {
            throw "Unexpected package entries in $folder"
        }
        foreach ($entry in $entries) {
            $path = $entry.FullName
            if ($path -match '(^/|:|\\|(^|/)\.\.(/|$))') { throw "Invalid archive path $path" }
            $stream = $entry.Open()
            try { $actual = (Get-FileHash -InputStream $stream).Hash } finally { $stream.Dispose() }
            if ($actual -ne (Get-FileHash -LiteralPath "$folder\$path").Hash -or
                ($path -ne 'files.json' -and $actual -ne ($inventory | Where-Object name -eq $path).Hash)) {
                throw "File mismatch $path"
            }
        }
    } finally { $archive.Dispose() }
    Write-Host "$hash  $(Split-Path $zip -Leaf)"
}

CheckDirectory $release
if (!$AuditOnly) {
    CheckDirectory "$out\v1"
    Confirm-Source $src https://github.com/dsoyet/winq-emu-qemu.git $pin.qemu
    Confirm-Source "$src\subprojects\keycodemapdb" "$base\upstream\subprojects\keycodemapdb" $pin.keycodemapdb
    Confirm-Source $vr https://github.com/dsoyet/winq-emu-virglrenderer.git $pin.renderer
    $env:PATH = "$u\bin;$env:PATH"
    $env:CC = 'gcc'
    $env:PKG_CONFIG_PATH = "$u/lib/pkgconfig"
    $env:PYTHONDONTWRITEBYTECODE = '1'
    if ($PackageOnly) {
        foreach ($build in @($vrBuild, "$base\native-min", "$base\native-compat")) {
            $target = if ($build -eq $vrBuild) { 'src/libvirglrenderer-1.dll' } else { $exe }
            if (!((ninja.exe -C $build -n $target) -match '^ninja: no work to do\.')) {
                throw "Rebuild required at $build"
            }
        }
    } else {
        if (!(Test-Path "$vrBuild\build.ninja")) {
            meson.exe setup $vrBuild $vr -Dvenus=true -Dvideo=true -Dtests=false -Dcheck-gl-errors=true
        }
        ninja.exe -C $vrBuild -j6
        foreach ($variant in $variants) {
            CheckDirectory "$base\$variant"
            bash scripts/qemu.sh $variant
        }
    }
    $project = Get-Content "$vrBuild\meson-info\intro-projectinfo.json" -Raw | ConvertFrom-Json
    $settings = Get-Content "$vrBuild\meson-private\cmd_line.txt"
    foreach ($option in 'venus = true','video = true','tests = false','check-gl-errors = true') {
        if ($settings -notcontains $option) { throw "Unexpected renderer option, expected $option" }
    }
}

foreach ($variant in @('renderer') + $variants) {
    $folder = "$release\$variant"
    $compat = $variant -eq 'native-compat'
    $isQemu = $variant -ne 'renderer'
    $files = @($names | Where-Object { if ($isQemu) { $compat -or $_ -notin $legacy } else { $_ -in $renderer } })
    if (!$AuditOnly) {
        CheckDirectory $folder
        if (Get-Process -Name qemu-system-x86_64 -ErrorAction Ignore | Where-Object Path -eq "$folder\$exe") {
            throw "Package in use at $folder"
        }
        foreach ($name in $files) {
            $source = switch ($name) {
                $exe { "$base\$variant\$exe" }
                $dll { "$vrBuild\src\$dll" }
                default {
                    $dep = "$u\bin\$name"
                    if ((Get-FileHash $dep).Hash -ne ($runtime | Where-Object name -eq $name).Hash) {
                        throw "M2.0 dependency mismatch $name"
                    }
                    $dep
                }
            }
            Copy-Item -LiteralPath $source -Destination $folder -Force
            if ((Get-FileHash $source).Hash -ne (Get-FileHash "$folder\$name").Hash) {
                throw "Copy mismatch for $name"
            }
        }
        CheckDirectory "$folder\licenses"
        Copy-Item "$vr\COPYING" "$folder\licenses\virglrenderer.txt" -Force
        $packages = 'libgcc','libepoxy','libwinpthread','vulkan-headers'
        $build = [ordered]@{variant=$variant; renderer=$project.version; rendererCommit=$pin.renderer;
            toolchainSHA256=$pin.toolchainSHA256}
        if ($isQemu) {
            $build.configuration = Confirm-Configuration $variant
            $build.qemuCommit = $pin.qemu
            $build.keycodemapdb = $pin.keycodemapdb
            $build.qemu = (& "$folder\$exe" --version)[0]
            if ($build.qemu -notmatch 'version 11\.2\.0 \(winq-11\.2\)') { throw $build.qemu }
            $build.displays = @(& "$folder\$exe" -display help)
            if (!($build.displays -match '^win32-vulkan\b') -or [bool]($build.displays -match '^sdl\b') -ne $compat) {
                throw "Unexpected display options in $variant"
            }
            CheckDirectory "$folder\share"
            Copy-Item "$src\pc-bios\*.bin","$src\pc-bios\*.rom" "$folder\share" -Force
            Copy-Item "$src\COPYING","$src\COPYING.LIB","$src\pc-bios\README" "$folder\licenses" -Force
            $packages += 'bzip2','dtc','libffi','glib2','libiconv','gettext-runtime','libslirp','pcre2','pixman','zlib','zstd'
            if ($compat) { $packages += 'sdl2-compat','SDL3','ncurses' }
        }
        foreach ($pkg in $packages) { Copy-Item "$u\share\licenses\$pkg" "$folder\licenses" -Recurse -Force }
    }
    $pe = @(Get-ChildItem $folder -Recurse -File | Where-Object Extension -in '.dll','.exe')
    if (Compare-Object $files $pe.Name) { throw "Unexpected PE files in $folder" }
    $manifest = @(Get-Inventory $folder $files) | ConvertTo-Json
    $imports = @(Get-Imports $folder $files $compat) | ConvertTo-Json -Depth 5
    if ($AuditOnly) {
        $build = Get-Content "$folder\build.json" -Raw | ConvertFrom-Json
        if ($isQemu) {
            $config = Confirm-Configuration $variant
            if ($build.qemuCommit -ne $pin.qemu -or $build.keycodemapdb -ne $pin.keycodemapdb -or
                (Compare-Object $config.enabled $build.configuration.enabled) -or
                (Compare-Object $config.disabled $build.configuration.disabled)) { throw "Configuration mismatch for $variant" }
        }
        if ($build.rendererCommit -ne $pin.renderer -or $build.toolchainSHA256 -ne $pin.toolchainSHA256 -or
            $build.runtimeSHA256 -ne (Get-FileHash "$folder\runtime.json").Hash -or
            (Get-Content "$folder\runtime.json" -Raw).Trim() -cne $manifest -or
            (Get-Content "$folder\imports.json" -Raw).Trim() -cne $imports) { throw "Audit failed for $variant" }
    } else {
        $manifest | Set-Content "$folder\runtime.json"
        $imports | Set-Content "$folder\imports.json"
        $build.runtimeSHA256 = (Get-FileHash "$folder\runtime.json").Hash
        $build | ConvertTo-Json -Depth 4 | Set-Content "$folder\build.json"
        $paths = @($files) + 'runtime.json','imports.json','build.json'
        $data = @("$folder\licenses")
        if ($isQemu) { $data += "$folder\share" }
        $paths += Get-ChildItem $data -File -Recurse | ForEach-Object {
            [IO.Path]::GetRelativePath($folder, $_.FullName).Replace('\','/')
        }
        Get-Inventory $folder ($paths | Sort-Object) | ConvertTo-Json | Set-Content "$folder\files.json"
        tar.exe -a -cf "$folder.zip" -C $folder @paths files.json
        "$((Get-FileHash "$folder.zip").Hash)  $variant.zip" | Set-Content "$folder.zip.sha256"
    }
    Confirm-Archive $folder
}
