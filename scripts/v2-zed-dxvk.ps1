# Run after v2-dev.ps1. Keep DXVK and the Win32 interop bridge local to Zed.
param([switch]$Ltsc)
. "$PSScriptRoot/common.ps1"
$pin = Get-Content config/v2-dxvk.json -Raw | ConvertFrom-Json -AsHashtable
$tools = "$out\m20\ucrt64\bin"
$variant = if ($Ltsc) { 'ltsc' } else { 'v2' }
$cache = "$out\$variant"
$stage = "$cache\stage\apps\zed"
$work = "$cache\zed-dxvk"
foreach ($dir in $cache,"$cache\stage","$cache\stage\apps",$stage,$work) { CheckDirectory $dir }
if (!(Test-Path -LiteralPath "$stage\Zed.exe" -PathType Leaf)) { throw 'Stage Zed before DXVK' }

function Get-DxvkInput($source,$path) {
    if ($Ltsc -and !(Test-Path -LiteralPath $path)) {
        $existing = "$out\v2\$(Split-Path -Leaf $path)"
        if (Test-Path -LiteralPath $existing) { Copy-Item -LiteralPath $existing -Destination $path }
    }
    if (!(Test-Path -LiteralPath $path) -or (Get-FileHash -LiteralPath $path).Hash -ne $source.sha256) {
        curl.exe -fsSL --proto '=https' --retry 3 -o "$path.part" $source.url
        if ((Get-FileHash -LiteralPath "$path.part").Hash -ne $source.sha256) { throw 'DXVK input hash mismatch' }
        Move-Item -LiteralPath "$path.part" -Destination $path -Force
    }
}
$name = "dxvk-$($pin.version.TrimStart('v'))"
Get-DxvkInput $pin "$cache\$name.tar.gz"
Get-DxvkInput $pin.license "$cache\$name-LICENSE"
tar.exe -xzf "$cache\$name.tar.gz" --strip-components 2 -C $work "$name/x64/d3d11.dll" "$name/x64/dxgi.dll"
Move-Item -LiteralPath "$work\d3d11.dll" -Destination "$work\dxvk_d3d11.dll" -Force
Copy-Item -LiteralPath "$tools\vulkan-1.dll" -Destination $work
Copy-Item -LiteralPath "$cache\$name-LICENSE" -Destination "$work\LICENSE-DXVK.txt"
$pin.files['LICENSE-DXVK.txt'] = $pin.license.sha256
$env:PATH = "$tools;$env:PATH"
# MinGW derives the preferred image base from the output path. Keep the V2 value.
# GNU ld derives the DLL image base from the output path. Match the pinned V2 bridge.
$link = '-Wl,--no-insert-timestamp'
$output = 'dist/v2/d3d11.dll'
if ($Ltsc) { $link += ',--image-base,0x264760000'; $output = "$cache\d3d11.dll" }
& "$tools\gcc.exe" -Os -Wall -s -shared $link shell/zed-dxvk.c shell/zed-dxvk.def -o $output
Move-Item -LiteralPath "$cache\d3d11.dll" -Destination $work -Force

foreach ($file in $pin.files.Keys) {
    if ((Get-FileHash -LiteralPath "$work\$file").Hash -ne $pin.files[$file]) { throw "Unexpected DXVK output $file" }
}
foreach ($file in $pin.files.Keys) {
    Copy-Item -LiteralPath "$work\$file" -Destination $stage -Force
    if ((Get-FileHash -LiteralPath "$stage\$file").Hash -ne $pin.files[$file]) { throw "Failed to stage $file" }
}
SaveJson $pin.files "$variant/zed-dxvk"
