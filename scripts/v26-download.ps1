# Compile the exact include used by the pinned source patch. A successful
# probe does not imply that the Chromium executable contains the patch.
param([switch]$Test)
. "$PSScriptRoot/common.ps1"
$revision = (Get-Content config/v2-chromium.json -Raw | ConvertFrom-Json).revisions.got_revision
if ($revision -ne '2d1cc99a86685ba61c84bf7922d234a7744cf625') { throw 'Review the patch against the new revision' }
$dir = "$out\v26-download"
CheckDirectory $dir
$path = 'components/download/internal/common'
$file = "$dir\base_file_win.cc"
if (!(Test-Path -LiteralPath $file)) {
    curl.exe -fsSL "https://raw.githubusercontent.com/chromium/chromium/$revision/$path/base_file_win.cc" -o "$file.partial"
    Move-Item -LiteralPath "$file.partial" -Destination $file
}
if ((Get-FileHash $file).Hash -ne '215A3347587FAC1C53C59B8E6B417B04784652D0FAF6C28210436D9D90B23116') {
    throw 'Unexpected Chromium download source'
}
$id = [guid]::NewGuid().ToString('N')
$work = "$dir\$id"
New-Item -ItemType Directory "$work\$path" | Out-Null
Copy-Item $file,patches/chromium/winvos_download.inc "$work\$path"
git apply "--directory=dist/v26-download/$id" patches/chromium/1783273.patch
$helper = "$work\move.exe"
cl.exe /nologo /std:c++20 /EHsc /W4 /WX /MT /O1 /Brepro tests/v26-download.cpp "/Fo:$work\move.obj" "/Fe:$helper" advapi32.lib
Get-FileHash "$work\$path\*", $helper, patches/chromium/1783273.patch | Select-Object Path,Hash |
    ConvertTo-Json | Set-Content "$work\build.json"
Write-Host $work
if (!$Test) { return }

$vm = Get-Content "$out\v2\test\vm.json" -Raw | ConvertFrom-Json
$process = Get-Process -Id $vm.pid
if ($process.Name -ne 'qemu-system-x86_64' -or $process.StartTime.Ticks -ne $vm.ticks -or
    $vm.args -notcontains 'user,id=net0,hostfwd=tcp:127.0.0.1:2213-:22') { throw 'No matching disposable VM' }
$hostKey = "$($vm.run)\known_hosts"
$opts = @('-F','none','-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o',"UserKnownHostsFile=$hostKey")
$target = 'Administrator@127.0.0.1'
function Invoke-Guest([string]$command) {
    ssh.exe @opts -p 2213 $target $command 2>> "$work\guest.err"
}
$src = "C:\Core\download-$id"
$dst = "U:\download-$id"
$report = [ordered]@{passed=$false; guest=$vm.pid; chromiumIntegrated=$false; tests=@()}
try {
    Invoke-Guest "mkdir '$src'; mkdir '$dst'; mkdir '$dst\denied'"
    Invoke-Guest "icacls.exe '$dst' /grant '*S-1-5-32-545:(OI)(CI)(RX)'"
    Invoke-Guest "icacls.exe '$dst\denied' /deny '*S-1-1-0:(WD)'"
    $remote = $src.Replace('\','/')
    scp.exe @opts -P 2213 $helper "${target}:$remote/"
    function Test-DownloadMove($from,$to,$expected) {
        $PSNativeCommandUseErrorActionPreference = $false
        $code = Invoke-Guest "^'$src\move.exe' '$from' '$to'"
        $exit = $LASTEXITCODE
        $report.tests += @{from=$from;to=$to;code=$code;exit=$exit}
        if ($code -notin $expected -or $exit -ne [int]($code -ne '0x00000000')) {
            throw "Unexpected move $from to $to — $code ($exit)"
        }
    }
    foreach ($size in 13,1048583) {
        $sample = "$work\file-$size.txt"
        [IO.File]::WriteAllText($sample,('x' * $size))
        scp.exe @opts -P 2213 $sample "${target}:$remote/"
        $origin = "$src\file-$size.txt"
        $final = "$dst\中文-$size.txt"
        Test-DownloadMove $origin "$final.crdownload" '0x00000000'
        Test-DownloadMove "$final.crdownload" $final '0x00000000'
        if ((Invoke-Guest "open --raw '$final' | hash sha256") -ne (Get-FileHash $sample).Hash) { throw 'Content mismatch' }
        if ((Invoke-Guest "['$origin' '$final.crdownload'] | any {|p| `$p | path exists}") -ne 'false') {
            throw 'Unexpected source file after move'
        }
        $acl = Invoke-Guest "icacls.exe '$final'"
        if (!($acl -match 'BUILTIN\\Users:\(I\)\(RX\)')) { throw 'Missing inherited destination ACL' }
        $report["file$size"] = @{sha256=(Get-FileHash $sample).Hash;acl=$acl}
    }
    $conflict = "$dst\conflict.txt"
    Invoke-Guest "echo 'retain' | save '$conflict'"
    Test-DownloadMove $conflict $final @('0x80070050','0x800700b7')
    if ((Invoke-Guest "open --raw '$final' | hash sha256") -ne (Get-FileHash $sample).Hash) { throw 'Conflict overwrite' }
    Test-DownloadMove $conflict "$dst\denied\test.txt" '0x80070005'
    if ((Invoke-Guest "open --raw '$conflict'") -ne 'retain') { throw 'Lost source on failure' }
    Invoke-Guest "cmd.exe /d /c '(echo [ZoneTransfer]&echo ZoneId=3)>$conflict`:Zone.Identifier'"
    Test-DownloadMove $conflict "$dst\marked.txt" '0x80070032'
    $marker = Invoke-Guest "cmd.exe /d /c 'findstr.exe /r . <$conflict`:Zone.Identifier'"
    if (($marker -join '|') -cne '[ZoneTransfer]|ZoneId=3') {
        throw 'Missing source security marker'
    }
    $report.passed = $true
} finally {
    $report | ConvertTo-Json -Depth 5 | Set-Content "$work\result.json"
}
