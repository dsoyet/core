param([Parameter(Mandatory)][string]$Action, [switch]$Winq, [switch]$Native, [switch]$Gui, [ValidateSet('base','winq','display','native-min','native-compat')][string]$Backend,[switch]$V0,[switch]$V1,[switch]$V2,[switch]$BrowserNetwork,[switch]$Lab,[ValidateSet('deferred','immediate')][string]$Diagnostics,[ValidatePattern("^[a-f0-9]{32}$")][string]$Image,[ValidatePattern("^[a-f0-9]{32}$")][string]$BuildId,[ValidateSet("M0","M1")][string]$Control)
. "$PSScriptRoot/common.ps1"
if ($Diagnostics -and (!$V2 -or $Backend -ne 'native-min' -or
    !($Action -eq 'lab' -or ($Action -eq 'stop' -and $Lab)))) {
    throw 'Renderer diagnostics require a disposable native-min lab'
}
if ($Image -and (!$V2 -or $Action -notin 'test','scanout','lab')) {
    throw 'V2.6 images are read-only parents for isolated tests'
}
if ($BrowserNetwork -and (!$V2 -or $Action -ne 'provision')) { throw 'BrowserNetwork requires V2 provisioning' }
if ($Lab -and (!$V2 -or $Action -notin 'ssh','stop','audit')) { throw 'Invalid lab action' }
$unified = $Backend -in 'native-min','native-compat'
if ($unified -and (!$V2 -or ($Action -in 'ssh','stop' -and !$Lab) -or $Action -notin 'lab','stop','ssh','test','scanout')) {
    throw 'Native builds require an isolated V2 test'
}
if ($V2) {
    $V1 = $Native = $true
    if (!$unified) { $Backend = 'display' }
    . "$PSScriptRoot/v2-runtime.ps1"
}
$variant = if ($V2) { 'v2' } elseif ($V1) { 'v1' } else { 'v0' }
if ($V1) { $V0 = $true }
if ($Backend -eq "display" -and !$V1) { throw "Experimental backend requires V1" }
if ($Gui -and (!$V1 -or $Action -ne 'present')) { throw "GUI probe requires V1 presentation" }
if (!$V2 -and $Native -and ($Backend -ne 'display' -or $Action -notin 'gpu','present','power')) {
    throw "Native scanout requires a display GPU run"
}
$env:WINQ_BLOB_GL = $null
$env:WINQ_BLOB_VK = $null
if ($V0) {
    if ($Winq -or $Action -eq "clean") { throw "Unsupported V0 option" }
    $out += "\$variant"
    CheckDirectory $out
    if ($Control) { $out += "\controls"; CheckDirectory $out }
    if ($V1) {
        if ($Control) { throw "Invalid control" }
        if (!$Backend) { $Backend = 'winq' }
        if ($Backend -eq 'base' -and $Action -notin 'test','stop') { throw 'V1 base is a headless comparison only' }
    }
    if (!$Backend) { $Backend = "base" }
    $qemu = "$root\dist\m20\$Backend\qemu-system-x86_64.exe"
    $expected = if ($unified) {
        $qemu = "$root\dist\v27\$Backend\qemu-system-x86_64.exe"
        $folder = Split-Path $qemu
        $pin = Get-Content "$root/config/v27.json" -Raw | ConvertFrom-Json
        $release = Get-Content "$folder/build.json" -Raw | ConvertFrom-Json
        if ($release.qemuCommit -ne $pin.qemu -or $release.rendererCommit -ne $pin.renderer -or
            $release.runtimeSHA256 -ne (Get-FileHash "$folder/runtime.json").Hash) {
            throw 'Native release lock mismatch'
        }
        $manifest = Get-Content "$folder/runtime.json" -Raw | ConvertFrom-Json
        foreach ($file in $manifest) {
            if ($file.name -notmatch '^[\w.-]+\.(exe|dll)$' -or
                (Get-FileHash "$folder/$($file.name)").Hash -ne $file.Hash) {
                throw "Native runtime mismatch"
            }
        }
        if ($Diagnostics) {
            $env:WINQ_VKR_MEMORY_STATS = '1'
            $env:WINQ_VKR_NVIDIA_IMMEDIATE = if ($Diagnostics -eq 'immediate') { '1' } else { '0' }
            $diag = "$root\dist\v27\diagnostics"
            $metadata = Get-Content "$diag\profile.json" -Raw | ConvertFrom-Json
            if ($metadata.commit -ne $pin.diagnosticRenderer) { throw 'Diagnostic renderer mismatch' }
            foreach ($file in $manifest) {
                $hash = if ($file.name -eq 'libvirglrenderer-1.dll') { $metadata.sha256 } else { $file.Hash }
                if ((Get-FileHash "$diag/$($file.name)").Hash -ne $hash) { throw 'Diagnostic runtime mismatch' }
            }
            $qemu = "$diag\qemu-system-x86_64.exe"
        }
        ($manifest | Where-Object name -eq "qemu-system-x86_64.exe").Hash
    } elseif ($Backend -eq "display") {
        $manifest = Get-Content "$root/dist/m20/display/runtime.json" -Raw | ConvertFrom-Json
        foreach ($file in "libvirglrenderer-1.dll","qemu-system-x86_64.exe") {
            if ((Get-FileHash "$root/dist/m20/display/$file").Hash -ne ($manifest | Where-Object name -eq $file).Hash) {
                throw "Experimental runtime mismatch"
            }
        }
        if ($Native) { $env:WINQ_BLOB_VK = "1" } else { $env:WINQ_BLOB_GL = "1" }
        ($manifest | Where-Object name -eq "qemu-system-x86_64.exe").Hash
    } elseif ($Backend -eq "base") {
        'CD9D629D0F7820190FB3F94F9EA3CC58C3EDCA15E8FA6995F1F151F9470C139F'
    } else {
        $renderer = Get-FileHash "$root\dist\m20\winq\libvirglrenderer-1.dll"
        if ($renderer.Hash -ne 'D5C4C48FB4EAED34BE421C9E1237DE8F27C426284FA52F08E898E122286E8F88') { throw 'Renderer mismatch' }
        'D0A1309376890E130261B7B8FE989D9C9B5BA4332A1280E90465634685FA9F98'
    }
    if ((Get-FileHash $qemu).Hash -ne $expected) { throw 'Expected accepted M2.0 binary' }
}
if ($Action -eq 'clean') {
    foreach ($dir in Get-ChildItem $out -Directory | Where-Object Name -match '^build-[a-f0-9]{32}$') {
        CheckDirectory $dir.FullName
        $file = Join-Path $dir.FullName 'disk.vhdx'
        if ((Test-Path $file) -and (Test-Path "$dir/create.txt") -and
            (Get-Content "$dir/create.txt" -Raw).Trim() -eq "create vdisk file=""$file"" maximum=65536 type=expandable") {
            if ((Get-Item $file).LinkType -or (Get-DiskImage -ImagePath $file).Attached) { throw 'Unsafe or attached disk' }
            Remove-Item -LiteralPath $file
        }
    }
    return
}
if ($Control) {
    if (!$V0 -or $Action -notin "test","stop" -or $Backend -ne "base") { throw "Invalid control run" }
    $id = if ($Control -eq "M0") { "cfea26dd4ce34c559620dfc6117135ce" } else { "311062a72a0c41b4bc2f96d84a6cc89a" }
} elseif ($V2 -and $Action -eq 'provision') {
    $id = Get-Content "$out\candidate"
    if ((Test-Path "$out\current") -and (Get-Content "$out\current") -eq $id) {
        throw 'Build a new candidate before provisioning'
    }
} else { $id = Get-Content "$out\current" }
if ($BuildId) {
    if (!$V1 -or $Action -notin "gpu","present","power","window","test","stop") { throw "Invalid graphics run" }
    $id = $BuildId
}
if ($id -notmatch '^[a-f0-9]{32}$') { throw 'Invalid build' }
$build = "$out\build-$id"
CheckDirectory $build
if ($V1 -and $Action -eq 'vga-control') {
    $id = '16874128edb34065a04162028dfd3dab'
    $build = "$root\dist\v0\build-$id"
    CheckDirectory $build
}
$base = if ($Control) { "$root\dist\build-$id\base.qcow2" } else { "$build\base.qcow2" }
if (!(Get-Item $base).IsReadOnly) { throw 'Expected read-only base' }
if ($V1 -and $Backend -eq 'base') {
    $out += '\controls'
    $build = "$out\build-$id"
    CheckDirectory $out
    CheckDirectory $build
}
if ($V0 -and !$V1 -and $Backend -eq 'winq') {
    $accepted = Get-Content "$build\active"
    if ($accepted -notmatch '^[0-9a-f]{32}$') { throw 'Invalid official run' }
    $prior = Get-Content "$build\$accepted\test.json" -Raw | ConvertFrom-Json
    if (!$prior.passed -or $prior.stage -ne 'V0-base' -or $prior.build -ne $id) { throw 'Official acceptance required' }
    $out += '\winq'
    $build = "$out\build-$id"
    CheckDirectory $out
    CheckDirectory $build
}
if ($Backend -and !$V0) {
    if ($Action -notin 'test','stop' -or $Winq) { throw 'Invalid QEMU test action' }
    $out = "$out\m20\$Backend"
    $qemu = "$out\qemu-system-x86_64.exe"
    $build = "$out\build-$id"
    CheckDirectory $build
    Copy-Item "$root\dist\build-$id\build.json" $build
}
$graphics = $V1 -and $Action -in 'window','gpu','vga-control','present','power'
if ($graphics) {
    $out += "\$Action"
    CheckDirectory $out
    $build = "$out\build-$id"
    CheckDirectory $build
}
if ($V1 -and $Action -in 'present','power') {
    $gpu = "$root\dist\v1\gpu\build-$id"
    $accepted = Get-Content "$gpu\active"
    if ($accepted -notmatch '^[a-f0-9]{32}$') { throw 'Invalid GPU run' }
    $parent = "$gpu\$accepted"
    CheckDirectory $parent
    foreach ($probe in 'd3d11','d3d12','vk0','vk1') {
        $lines = Get-Content "$parent\$probe.txt"
        $expected = if ($probe -like 'vk*') { 6 } else { 1 }
        if (@($lines -match 'center=ff0000ff corner=ffff0000').Count -ne $expected) { throw "Missing $probe" }
        if ($expected -eq 6 -and @($lines -match 'VENUS-DRAW-PASS').Count -ne 6) { throw "Incomplete $probe" }
    }
    if ((Get-Content "$parent\pnp.json" -Raw | ConvertFrom-Json).stdout -notmatch 'problem=0 started=1') {
        throw 'Missing active Venera device'
    }
    $base = "$parent\run.qcow2"
}
function CloneDisk {
    $clone = [guid]::NewGuid().ToString('N')
    New-Item -ItemType Directory "$build\$clone" | Out-Null
    & $img create -q -f qcow2 -F qcow2 -b $base "$build\$clone\run.qcow2"
    Set-Content "$build\active" $clone
}

function Running($folder=$out) {
    if (Test-Path "$folder\vm.json") {
        $state = Get-Content "$folder\vm.json" -Raw | ConvertFrom-Json
        $proc = Get-Process -Id $state.pid -ErrorAction SilentlyContinue
        if ($proc -and $proc.StartTime.Ticks -eq $state.ticks) {
            if ($proc.Path -in $qemu,$winqExe) { return $proc }
            throw 'Running VM uses a different backend'
        }
    }
}
if ($V2) {
    $data = "$out\data.qcow2"
    $seed = "$out\seed.qcow2"
    if ($Action -notin 'boot','ssh','audit','stop','provision','test','lab','scanout') { throw 'Unsupported V2 action' }
    if ((Get-Item $data).LinkType) { throw 'Unexpected disk link' }
    if ($Action -in 'provision','boot','test','lab','scanout' -and
        ((Running "$out\test") -or (Running "$out\test\scanout"))) { throw 'Stop the V2 test guest first' }
    if ($Action -in 'provision','boot','test','lab','scanout') {
        if (Running) { throw 'Stop V2 first' }
        $disk = if ($Action -eq 'boot') { $data } else { $seed }
        $item = Get-Item -LiteralPath $disk
        if ($item.LinkType -or ($disk -eq $seed -and !$item.IsReadOnly)) { throw 'Unsafe V2 data input' }
        $info = & $img info -f qcow2 --output=json $disk | ConvertFrom-Json
        if ($info.'backing-filename' -or $info.'virtual-size' -ne 64GB) { throw 'Expected standalone V2 data disk' }
        # Read the primary GPT created by v2-data.ps1 before attaching a restored volume.
        $table = "$build\gpt-$([guid]::NewGuid().ToString('N')).bin"
        try {
            & $img dd -f qcow2 -O raw bs=17408 count=1 "if=$disk" "of=$table"
            $bytes = [IO.File]::ReadAllBytes($table)
            $partitions = foreach ($i in 0..127) {
                $offset = 1040 + 128 * $i
                [guid]::new([byte[]]$bytes[$offset..($offset+15)])
            }
            $expected = [guid](Get-Content "$out\data.guid")
            if ([Text.Encoding]::ASCII.GetString($bytes,512,8) -ne 'EFI PART' -or
                !$expected.Guid -or $expected -eq [guid]::Empty -or $expected -notin $partitions) {
                throw 'V2 data partition mismatch'
            }
        } finally {
            if (Test-Path -LiteralPath $table) { Remove-Item -LiteralPath $table }
        }
    }
    if ($Lab) {
        $temporary = $true
        $out += '\test'
        $build = "$out\build-$id\lab"
    } elseif ($Action -eq 'provision') {
        CloneDisk
        $clone = Get-Content "$build\active"
        $data = "$build\$clone\data.qcow2"
        & $img create -q -f qcow2 -F qcow2 -b $seed $data
    } elseif ($Action -in 'test','boot','lab','scanout') {
        $parentId = Get-Content "$build\provisioned"
        if ($parentId -notmatch '^[0-9a-f]{32}$') { throw 'Invalid V2 parent' }
        $accepted = $parentId
        $parent = "$build\$parentId"
        $base = "$parent\run.qcow2"
        if (!(Get-Item $base).IsReadOnly) { throw 'Parent is writable' }
        if ($Image) {
            $folder = "$root\dist\v26\images\$Image"
            $meta = Get-Content "$folder\image.json" -Raw | ConvertFrom-Json
            $system = "$folder\system.qcow2"
            $info = & $img info --output=json -f qcow2 $system | ConvertFrom-Json
            if ($meta.build -ne $id -or $meta.provisioned -ne $parentId -or
                $meta.image -ne $Image -or $info.'full-backing-filename' -ne $base -or
                !(Get-Item $system).IsReadOnly -or (Get-Item $system).LinkType -or
                (Get-FileHash $system).Hash -ne $meta.sha256 -or
                (Get-FileHash $base).Hash -ne $meta.provisionedSha256 -or
                (Get-FileHash $seed).Hash -ne $meta.seedSha256 -or
                (Get-FileHash "$build\base.qcow2").Hash -ne $meta.baseSha256) {
                throw 'V2.6 image chain mismatch'
            }
            $base = $system
        }
        $temporary = $Action -in 'lab','test','scanout'
        if ($temporary) {
            $out += '\test'
            CheckDirectory $out
            if ($Action -eq 'scanout') { $out += '\scanout'; CheckDirectory $out }
            $build = "$out\build-$id"
            if ($Action -eq 'lab') { $build += '\lab' }
            CheckDirectory $build
        }
        if ($temporary -or (Get-Content "$build\active") -eq $parentId) {
            CloneDisk
            $clone = Get-Content "$build\active"
            if ($temporary) {
                (Get-Content "$parent\known_hosts").Replace(']:2212 ',']:2213 ') | Set-Content "$build\$clone\known_hosts"
                & $img create -q -f qcow2 -F qcow2 -b $seed "$build\$clone\data.qcow2"
                $data = "$build\$clone\data.qcow2"
            } else {
                Copy-Item "$parent\known_hosts" "$build\$clone"
            }
        }
    }
} elseif ($graphics -or $Action -in 'clone','test','boot') {
    if (Running) { throw 'Project VM already running' }
    if ($Action -ne 'boot' -or !(Test-Path "$build\active")) { CloneDisk }
    if ($Action -eq 'clone') { return }
}
$clone = Get-Content "$build\active"
if ($clone -notmatch '^[a-f0-9]{32}$') { throw 'Invalid clone' }
$run = "$build\$clone"
CheckDirectory $run
if ($V1 -and $Action -in "present","power") { Copy-Item "$parent\known_hosts" $run }
$sshPort = if ($Control) { 22203 } elseif ($V1) { 2203 } elseif ($V0) { 2202 } elseif ($Backend -eq 'base') { 22202 } else { 2201 }
$qmpPort = if ($Control) { 44204 } elseif ($V1) { 44205 } elseif ($V0) { 44203 } elseif ($Backend -eq 'base') { 44202 } else { 44201 }
if ($V2) {
    $sshPort = if ($temporary) { 2213 } else { 2212 }
    $qmpPort = $sshPort + 42002
} elseif ($graphics) {
    $sshPort = if ($Action -in 'gpu','present','power') { 2205 } else { 2204 }
    $qmpPort = $sshPort + 42002
}
$sshArgs = @('-F','none','-p',"$sshPort",'-o','BatchMode=yes','-o','ConnectTimeout=3',
    '-o','StrictHostKeyChecking=accept-new','-o',"UserKnownHostsFile=$run\known_hosts",
    '-o','PreferredAuthentications=publickey','Administrator@127.0.0.1')
if ($Winq) {
    if ($Action -ne 'boot') { throw 'WINQ-EMU is a separate boot backend' }
    $qemu = $winqExe
}
function StartGuest {
    $params = @('-nodefaults','-machine','q35,usb=off','-accel','whpx','-cpu','host','-smp','8,sockets=1,cores=8,threads=1',
        '-m','8G','-vga','std','-display','none','-drive',"if=pflash,format=raw,readonly=on,file=$code",
        '-drive','if=none,id=os,format=qcow2,file=run.qcow2','-device','virtio-blk-pci,drive=os',
        '-netdev',"user,id=net0,hostfwd=tcp:127.0.0.1:$sshPort-:22",'-device','virtio-net-pci,netdev=net0')
    if ($V2) {
        if ((Get-Item $data).LinkType -or (Get-Content "$root\dist\v2\data.guid") -ne
            (Get-Content "$root\dist\v2\build-$id\build.json" -Raw | ConvertFrom-Json).dataPartition) {
            throw 'Unexpected V2 data disk'
        }
        $params += '-drive',"if=none,id=data,format=qcow2,file=$data",'-device','virtio-blk-pci,drive=data'
    }
    if ($graphics -or $V2) {
        $params[$params.IndexOf('none')] = 'sdl'
        if ($V2 -or $Action -in 'gpu','present','power') {
            $params[$params.IndexOf('sdl')] = if ($unified) { 'win32-vulkan' } else { 'sdl,gl=on' }
            $params[$params.IndexOf('std')] = 'none'
            $params += '-device','virtio-vga-gl,blob=on,hostmem=1G,venus=on'
            if ($Action -in 'present','scanout') {
                $params += '-d','guest_errors','-trace','enable=virtio_gpu_cmd_*,file=scanout.trace'
            }
        }
    }
    if ($V2 -or $graphics -or $Action -eq 'test') { $params += '-qmp',"tcp:127.0.0.1:$qmpPort,server=on,wait=off" }
    if ($unified) {
        $trace = 'scanout.trace'
        if ($Action -eq 'test') {
            $index = @(Get-ChildItem -LiteralPath $run -Filter 'power-*.trace').Count
            $trace = "power-$index.trace"
        }
        if ($Action -in 'test','lab') {
            $events = 'cmd_ctx_create','cmd_ctx_destroy','fence_ctrl','fence_resp'
            if ($Action -eq 'lab') {
                $events += 'cmd_res_create_blob','cmd_res_create_2d','cmd_res_create_3d','cmd_res_unref'
            }
            foreach ($event in $events) {
                $params += '-trace',"enable=virtio_gpu_$event"
            }
        }
        # QEMU uses the file option of the last -trace argument.
        $params += '-trace',"enable=win32_vk_*,file=$trace"
    }
    if ($Diagnostics) { $params += '-L',"$root\dist\v27\native-min\share" }
    elseif ($Backend) { $params += '-L',"$(Split-Path $qemu)\share" }
    if ((Get-Item "$run\run.qcow2").LinkType) { throw 'Unexpected disk link' }
    $disk = & $img info --output=json "$run\run.qcow2" | ConvertFrom-Json
    if ($disk.format -ne 'qcow2' -or $disk.'full-backing-filename' -ne $base) { throw 'Unexpected backing file' }
    $style = if ($V2 -or $graphics) { "Normal" } else { "Hidden" }
    if ($V2 -and $Action -in 'test','scanout','lab' -and (Get-Process qemu-system-x86_64 -ErrorAction Ignore)) {
        throw 'Exclusive QEMU session required for V2 display tests'
    }
    $p = Start-Process $qemu -ArgumentList $params -WindowStyle $style -WorkingDirectory $run -PassThru `
        -RedirectStandardError "$run\qemu.err" -RedirectStandardOutput "$run\qemu.log"
    $state = @{pid=$p.Id;ticks=$p.StartTime.Ticks;run=$run;args=$params}
    if ($Diagnostics) { $state.diagnostics = $Diagnostics }
    SaveJson $state vm
    if ($V2 -and $Action -in 'test','scanout','lab' -and (Test-Path "$root/dist/v27/meter.exe")) {
        Start-Process -WindowStyle Hidden "$root/dist/v27/meter.exe" -WorkingDirectory $run `
            -RedirectStandardOutput "$run\meter-$($p.Id).log" -RedirectStandardError "$run\meter-$($p.Id).err" `
            -ArgumentList "$($p.Id) meter-$($p.Id).jsonl 500"
    }
    Start-Sleep 2
    if ($unified -and !$p.HasExited) {
        $modules = @((Get-Process -Id $p.Id).Modules.ModuleName)
        $modules | ConvertTo-Json | Set-Content "$run/modules-$($p.Id).json"
        if ($Backend -eq 'native-min' -and (!$modules -or $modules -match '^SDL.*\.dll$')) {
            throw 'SDL exclusion check failed'
        }
    }
    if ($p.HasExited) { throw (Get-Content "$run\qemu.err" -Raw) }
    $p
}

function Remote($file) {
    $script = Get-Content "$root\tests\$file.ps1" -Raw
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script))
    $json = ssh.exe @sshArgs "powershell.exe -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $encoded" 2> "$run\$file.err"
    $json | ConvertFrom-Json
}
function StopGuest($p) {
    # Keep a process handle across shutdown even when attaching via Get-Process.
    $null = $p.Handle
    ssh.exe @sshArgs 'shutdown.exe /s /t 3'
    if (!$p.WaitForExit(180000) -or $p.ExitCode -ne 0) { throw "Shutdown failed, QEMU exit code $($p.ExitCode)" }
    if ($Backend) {
        Copy-Item "$run\qemu.err" "$run\$($p.Id).err"
        if (Select-String -Quiet -Path "$run\qemu.err" -Pattern 'Unexpected VP exit|WHPX.*decod|decod.*instruction') {
            throw 'WHPX error'
        }
    }
}
function Audit {
    Start-Sleep 30
    $result = Remote audit
    if (!$result.counts.drivers -or !$result.counts.capabilities -or !$result.counts.features) { throw 'Empty inventory' }
    SaveJson $result "build-$id\$clone\audit"
    $inventory = Remote inventory
    if (!$inventory.packages -or !$inventory.services -or !$inventory.tasks) { throw 'Incomplete inventory' }
    SaveJson $inventory "build-$id\$clone\inventory"
    $result.counts
}
function ConfirmGuest($i,$p,$watch,$file) {
    do {
        if ($p.HasExited) { throw "QEMU exited: $(Get-Content "$run\qemu.err" -Raw)" }
        CheckProcess
        if ($watch.Elapsed.TotalMinutes -gt 15) { throw 'SSH timeout' }
        Start-Sleep 2
        $PSNativeCommandUseErrorActionPreference = $false
        $name = ssh.exe @sshArgs hostname 2> "$run\ssh.err"
        $ok = $LASTEXITCODE -eq 0
        $PSNativeCommandUseErrorActionPreference = $true
    } until ($ok)
    $elapsed = $watch.Elapsed.TotalSeconds
    Write-Host "Boot $i SSH ready after $elapsed s on $name"
    if ($V0 -and !$Control) { ConfirmValidation; return }
    if ($name -ne $(if ($Control) { "CORE-$Control" } else { "CORE-M1" }) -or $name -eq $env:COMPUTERNAME) { throw 'Wrong host' }
    do {
        $probe = Remote probe
        if ($probe.imageState -eq 'IMAGE_STATE_COMPLETE') { break }
        if ($watch.Elapsed.TotalMinutes -gt 15) { throw 'Incomplete OOBE' }
        Start-Sleep 5
    } while ($true)
    $record = @{sshSeconds=$elapsed;probe=$probe;shutdown=$false}
    $report.boots += $record
    SaveJson $report "build-$id\$clone\$file"
    if ($probe.installation -ne 'Server Core' -or $probe.edition -ne 'ServerStandard' -or
        $probe.os -notlike '*Server 2025 Standard*' -or $probe.user -ne 'Administrator' -or
        !$probe.dhcp -or !$probe.ip -or $probe.sshd -ne 'Running' -or $probe.firewall -ne 'True' -or
        ($i -gt 0 -and ($probe.previousShutdown -ne 6006 -or $probe.boot -eq $report.boots[$i-1].probe.boot))) {
        throw 'Guest validation failed'
    }
    foreach ($driver in 'viostor','netkvm') {
        if (!($probe.devices | Where-Object { $_.Service -eq $driver -and $_.ConfigManagerErrorCode -eq 0 -and $_.PNPDeviceID -like 'PCI\VEN_1AF4*' })) {
            throw "Missing healthy $driver device"
        }
    }
}
if ($V0) { . "$root\tests\validation.ps1" }
if ($graphics -or ($V2 -and $Action -in 'provision','test','scanout')) { . "$root\tests\graphics.ps1"; return }
switch ($Action) {
    lab { if ($V2) { StartGuest } }
    boot { StartGuest }
    test { . "$root\tests\regression.ps1" }
    default {
        $p = Running
        if (!$p -or (Get-Content "$out\vm.json" -Raw | ConvertFrom-Json).run -ne $run) { throw 'No matching VM' }
        switch ($Action) {
            ssh { ssh.exe @sshArgs }
            stop { StopGuest $p }
            audit { if ($V0) { ValidationAudit } else { Audit } }
            default { throw 'Unknown task' }
        }
    }
}
