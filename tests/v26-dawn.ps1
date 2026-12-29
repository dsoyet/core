# Build a native diagnostic only. The nightly is pinned separately from Chromium's Dawn revision.
param([switch]$Test, [string]$Root = "$PSScriptRoot\..")
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$dir = "$PSScriptRoot\..\dist\dawn"
New-Item -Force -ItemType Directory $dir | Out-Null
function Get-Archive([string]$url, [string]$sha) {
    $file = Join-Path $dir ($url.Split('/')[-1])
    if (!(Test-Path -LiteralPath $file)) {
        curl.exe --fail --show-error --silent --location $url -o "$file.partial"
        if ((Get-FileHash "$file.partial").Hash -ne $sha) { throw "Hash mismatch for $url" }
        Move-Item -LiteralPath "$file.partial" $file
    } elseif ((Get-FileHash $file).Hash -ne $sha) { throw "Hash mismatch for $file" }
    return $file
}
$name = 'Dawn-2dbf4a96a139011949c7c57d096c4302482131f5-windows-latest-Release'
$archive = Get-Archive "https://github.com/google/dawn/releases/download/v20261225.195847/$name.tar.gz" 'a986598d238df113ccbce2101ba32a7106398a98bcecb7457f4e4f05bf127359'
tar.exe -xf $archive -C $dir "$name/include/dawn" "$name/include/webgpu" "$name/lib/webgpu_dawn.lib"
# The nightly needs newer STL vector operations than the project's MSVC 14.44.
# Extract only an import library and app-local runtime files. No host install.
$source = 'https://download.visualstudio.microsoft.com/download/pr/445e601d-e571-4267-8470-4d36c88c1105'
$sha = 'f03e9cdbf6dac5c3ee403c52d5cb0963b0a4fa1d893863e455215ce6ccdc4a4f'
$import = Get-Archive "$source/$sha/Microsoft.VC.14.53.CRT.x64.Store.base.vsix" $sha
tar.exe -xf $import -C $dir --strip-components 7 Contents/VC/Tools/MSVC/14.53/lib/x64/msvcprt.lib
$sha = 'c8e576595e76c04bbba7ebe3e37a8312ae16ec1280c368a8c0df650ed110366a'
$redist = Get-Archive "$source/$sha/Microsoft.VC.14.53.CRT.Redist.X64.base.vsix" $sha
$dlls = 'msvcp140.dll','msvcp140_atomic_wait.dll','vcruntime140.dll','vcruntime140_1.dll'
$crt = $dlls | ForEach-Object { "Contents/VC/Redist/MSVC/14.53/x64/Microsoft.VC145.CRT/$_" }
tar.exe -xf $redist -C $dir --strip-components 7 @crt
cl.exe /nologo /EHsc /std:c++20 /O1 /MD /DNDEBUG "/I$dir\$name\include" "$PSScriptRoot\v26-dawn.cpp" `
    "/Fo$dir\dawn.obj" "/Fe$dir\dawn.exe" /link /Brepro "$dir\$name\lib\webgpu_dawn.lib" "$dir\msvcprt.lib" `
    dxgi.lib dxguid.lib d3d12.lib user32.lib advapi32.lib ole32.lib bcrypt.lib onecore.lib
Get-FileHash "$dir\dawn.exe"
if (!$Test) { return }

# SSH session 0 does not see the same GPU as desktop applications. Run under
# the restricted local launcher at logon, only in the disposable lab overlay.
$dist = (Resolve-Path "$Root\dist").Path
$vm = Get-Content "$dist\v2\test\vm.json" -Raw | ConvertFrom-Json
$run = $vm.run
if ([IO.Path]::GetRelativePath("$dist\v2\test", $run) -notmatch '^build-[0-9a-f]{32}\\lab\\[0-9a-f]{32}$' -or
    (Get-Process -Id $vm.pid).StartTime.Ticks -ne $vm.ticks) { throw 'Expected a running V2 lab' }
$opts = @('-F','none','-o','Port=2213','-o','BatchMode=yes','-o','ConnectTimeout=3',
    '-o','StrictHostKeyChecking=yes','-o',"UserKnownHostsFile=$run\known_hosts")
$target = 'Administrator@127.0.0.1'
$work = 'C:/Core/dawn-' + (Split-Path -Leaf $run)
$dest = $target + ':C:/Core/session.cmd'
$driver = ssh.exe @opts $target 'glob C:/Windows/System32/DriverStore/FileRepository/*/venera_d3d12.dll | first'
if ($driver -notmatch '^C:\\Windows\\System32\\DriverStore\\FileRepository\\venera\.inf_amd64_[0-9a-f]+\\venera_d3d12\.dll$') {
    throw 'Unexpected Venera path'
}
$pin = Get-Content "$PSScriptRoot\..\config\v2\driver.json" -Raw | ConvertFrom-Json
if ((ssh.exe @opts $target "open --raw '$driver' | hash sha256") -ne ($pin | Where-Object name -eq venera_d3d12.dll).sha256) {
    throw 'Unexpected Venera driver'
}
if ((ssh.exe @opts $target "if ('$work' | path exists) { 'used' } else { 'clean' }") -ne 'clean') { throw 'Use a fresh V2 lab' }
$original = "$run\session-original.cmd"
scp.exe @opts $dest $original
ssh.exe @opts $target "mkdir $work; cd $work; cp C:/Core/apps/chromium/D3DCompiler_47.dll C:/Core/apps/chromium/dxcompiler.dll C:/Core/apps/chromium/vulkan-1.dll ."
$inputs = ($dlls + 'dawn.exe') | ForEach-Object { "$dir\$_" }
scp.exe @opts @inputs ($target + ':' + $work + '/')
$exe = $work.Replace('/','\') + '\dawn.exe'
@(
    '@echo off'
    'cd /d U:\'
    'echo Starting > U:\dawn.log'
    foreach ($mode in 'normal','signed') {
        foreach ($api in 'dxgi','d3d12','vulkan','module') {
            $file = if ($api -eq 'module') { " $driver" } else { '' }
            "$exe $api $mode$file >> U:\dawn.log 2>> U:\dawn.err"
            'echo status=%errorlevel% >> U:\dawn.log'
        }
    }
    'echo done >> U:\dawn.log'
    Get-Content $original
) | Set-Content "$run\session-dawn.cmd" -Encoding ascii
try {
    scp.exe @opts "$run\session-dawn.cmd" $dest
    ssh.exe @opts $target 'shutdown.exe /r /t 2'
    Start-Sleep 5
    $PSNativeCommandUseErrorActionPreference = $false
    foreach ($i in 1..45) {
        $log = ssh.exe @opts $target 'open --raw U:/dawn.log' 2>> "$run\dawn-ssh.err"
        if (!$LASTEXITCODE -and $log -match '^done') { break }
        Start-Sleep 2
    }
} finally {
    $PSNativeCommandUseErrorActionPreference = $true
    scp.exe @opts $original $dest
}
$log | Tee-Object "$run\dawn.log"
scp.exe @opts ($target + ':U:/dawn.err') "$run\dawn.err"
if (@($log -match '^status=0\s*$').Count -ne 8 -or
    @($log -match '^Backend=\w+ SignatureFlags=0 Session=1').Count -ne 4 -or
    @($log -match '^Backend=\w+ SignatureFlags=5 Session=1').Count -ne 4) {
    throw 'Incomplete Dawn diagnostic'
}
