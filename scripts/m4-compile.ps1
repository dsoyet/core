param([string]$Compiler="$env:TEMP/Share/compiler",[string]$Headers="$env:TEMP/Share/buildroot/dist/m23/ucrt64/include")
$ErrorActionPreference='Stop'
$vc="$Compiler/Contents/VC/Tools/MSVC/14.44.35207"
$bin="$vc/bin/Hostx64/x64"
$kit="$Compiler/c"
$inc="$kit/Include/10.0.22621.0"
$out='dist/m4'
New-Item $out -ItemType Directory -Force|Out-Null
$env:PATH="$bin;$env:PATH"
$src='scripts/m4-gpu.cpp'
$vk=[regex]::Matches((Get-Content $src -Raw),'\bvk[A-Z]\w+(?=\()').Value|Where-Object {$_ -ne 'vkTest'}|Sort-Object -Unique
@('LIBRARY vulkan-1.dll';'EXPORTS';$vk)|Set-Content "$out/vk.def" -Encoding ascii
& "$bin/lib.exe" /nologo /machine:x64 "/def:$out/vk.def" "/out:$out/vulkan.lib"
if($LASTEXITCODE){throw 'Vulkan import library failed'}
& "$bin/cl.exe" /nologo /EHsc /std:c++17 /MT /O2 "/I$vc/include" "/I$inc/um" "/I$inc/shared" "/I$inc/ucrt" "/I$inc/winrt" "/I$Headers" "/Fo$out/" "/Fe$out/gpu.exe" $src /link /nodefaultlib:oldnames.lib "/libpath:$vc/lib/x64" "/libpath:$kit/um/x64" "/libpath:$kit/ucrt/x64" "$out/vulkan.lib" d3d11.lib d3dcompiler.lib d3d12.lib dxgi.lib
if($LASTEXITCODE){throw 'Probe build failed'}
