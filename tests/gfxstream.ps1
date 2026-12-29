. "$PSScriptRoot/../scripts/common.ps1"
$dir = "$out\gfx-host"
CheckDirectory $dir
Set-Location -LiteralPath $dir
$run = "test-$([guid]::NewGuid().ToString('N'))"
CheckDirectory "$dir\$run"

function Get-StudySource($name, $repo, $revision) {
    if (!(Test-Path $name)) {
        git clone --depth=1 --revision $revision "https://github.com/$repo.git" $name
    }
    CheckDirectory "$dir\$name"
    if ((git -C $name rev-parse HEAD) -ne $revision -or (git -C $name status --porcelain)) {
        throw "Unexpected $name source"
    }
}
Get-StudySource gfxstream google/gfxstream f2a035a1d2cbc05f77c235b4ea6654f0c2610ae5
Get-StudySource rutabaga magma-gpu/rutabaga_gfx 481477db08f02c1067011393c43551ee469a5eee

$cl = "$env:ANDROID_NDK_HOME/toolchains/llvm/prebuilt/windows-x86_64/bin/clang-cl.exe"
$cmake = @('run','--no-project','--with','cmake==3.31.6','--with','ninja==1.11.1.4','cmake')
uv @cmake -G Ninja -S gfxstream -B clang -DCMAKE_BUILD_TYPE=Release -DBUILD_STANDALONE=ON -DBUILD_GRAPHICS_DETECTOR=OFF "-DCMAKE_C_COMPILER=$cl" "-DCMAKE_CXX_COMPILER=$cl"
uv @cmake --build clang --target gfxstream_backend --parallel 4 *> "$run\build.log"
$env:GFXSTREAM_PATH = "$dir\clang\host"
$lock = "$root/tests/rutabaga.lock"
if (!(Test-Path rutabaga/Cargo.lock)) { Copy-Item $lock rutabaga/Cargo.lock }
if ((Get-Content $lock -Raw).ReplaceLineEndings() -cne (Get-Content rutabaga/Cargo.lock -Raw).ReplaceLineEndings()) {
    throw 'Unexpected Rutabaga dependency lock'
}
cargo +stable build --locked --manifest-path rutabaga/ffi/Cargo.toml --features gfxstream --target-dir rutabaga-build -j2
cl /nologo /std:c17 /W4 /Fogfx.obj /Feclang/gfx.exe /Igfxstream/host/include /Irutabaga/ffi/src/include "$root/tests/gfxstream.c" clang/host/gfxstream_backend.lib rutabaga-build/debug/rutabaga_gfx_ffi.dll.lib
$env:PATH = "$dir\rutabaga-build\debug;$env:PATH"
Get-FileHash clang/gfxstream_backend.dll,rutabaga-build/debug/rutabaga_gfx_ffi.dll,rutabaga/Cargo.lock |
    Select-Object Path,Hash | ConvertTo-Json | Set-Content "$run\hashes.json"
foreach ($gpu in 'NVIDIA','Intel') {
    $env:ANDROID_EMU_VK_SELECT_GPU = $gpu
    $log = "$run\$gpu.log"
    & .\clang\gfx.exe *> $log
    $devices = @(Select-String -Path $log -Pattern 'Selecting Vulkan device:')
    if ($devices.Count -ne 3 -or ($devices.Line -notmatch "Selecting Vulkan device: $gpu")) {
        throw "Unexpected Vulkan adapter in $log"
    }
    Select-String -Path $log -Pattern 'Selecting Vulkan device:|gfxstream bytes=|Rutabaga cap='
}
