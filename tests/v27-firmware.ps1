# Diskless WHPX lab. Review the desktop PNGs for EDK II and Boot Manager content.
# QMP drives the firmware menu. All exit paths use programmatic control.
param(
    [ValidateRange(1,3)][int]$Down = 2,
    [ValidateSet('qmp','close','quit-message')][string]$ExitVia = 'qmp'
)
. "$PSScriptRoot/../scripts/common.ps1"
$folder = "$out\v27\native-min"
$exe = "$folder\qemu-system-x86_64.exe"
$pin = Get-Content config/v27.json -Raw | ConvertFrom-Json
$build = Get-Content "$folder\build.json" -Raw | ConvertFrom-Json
if ($build.qemuCommit -ne $pin.qemu -or $build.rendererCommit -ne $pin.renderer -or
    (Get-FileHash "$folder\runtime.json").Hash -ne $build.runtimeSHA256) { throw 'Native release lock mismatch' }
$runtime = Get-Content "$folder\runtime.json" -Raw | ConvertFrom-Json
foreach ($file in $runtime) {
    if ($file.name -notmatch '^[\w.-]+\.(exe|dll)$' -or $file.name -match '^SDL' -or
        (Get-FileHash "$folder\$($file.name)").Hash -ne $file.Hash) { throw 'Native runtime mismatch' }
}
$run = "$out\v27\firmware-$([guid]::NewGuid().ToString('N'))"
CheckDirectory $run
Write-Host $run
Copy-Item -LiteralPath $code -Destination "$run\code.fd"
$hash = (Get-FileHash "$run\code.fd").Hash
if ($hash -ne '3C50FF1F61152D1D859C091714B2EB491FCABA53AEFDB6449714DE12CC31DFAE') {
    throw 'Expected the QEMU 11.2 x86_64 EDK II code image'
}

. "$PSScriptRoot/v27-screen.ps1"
Add-Type -Namespace Core -Name FirmwareControl -MemberDefinition @'
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", ExactSpelling=true)]
    public static extern bool PostThreadMessageW(uint thread, uint msg, UIntPtr wp, IntPtr lp);
'@

# Match the normal V2 stateless firmware path. No variable store or OS disk.
$launch = @('-nodefaults','-S','-machine','q35,usb=off','-accel','whpx','-cpu','host',
    '-smp','2','-m','1G','-vga','std','-display','win32-vulkan','-boot','menu=on,splash-time=12000',
    '-drive','if=pflash,unit=0,format=raw,readonly=on,file=code.fd','-L',"$folder\share",
    '-qmp','stdio','-d','guest_errors','-trace','enable=win32_vk_*,file=scanout.trace')
$report = [ordered]@{captureComplete=$false; visualVerdict='review-required'; physicalInputTested=$false
    qemuCommit=$pin.qemu; firmwareSHA256=$hash; runtimeSHA256=$build.runtimeSHA256
    args=$launch; hwnd=0L; host=@(); qmpKeys=@()
    exitVia=$ExitVia; exitRequested=$false; exitVerified=$false}
$start = [Diagnostics.ProcessStartInfo]::new($exe)
$start.WorkingDirectory = $run
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardInput = $start.RedirectStandardOutput = $start.RedirectStandardError = $true
foreach ($arg in $launch) { $start.ArgumentList.Add($arg) }
$start.Environment.Remove('WINQ_BLOB_VK') | Out-Null
$start.Environment.Remove('WINQ_BLOB_GL') | Out-Null

function Save-FirmwareReport {
    $report | ConvertTo-Json -Depth 6 | Set-Content "$run\firmware.json"
}
function Assert-ExclusiveQemu {
    $other = @(Get-Process -Name 'qemu-system-*','qemu-simulated-loss*' |
        Where-Object { $_.Id -ne $report.pid } | Select-Object -ExpandProperty Id)
    if ($other) {
        $report.conflictingPids = $other
        throw 'An exclusive QEMU session is required'
    }
}
function Confirm-FirmwareWindow {
    Assert-ExclusiveQemu
    $proc.Refresh()
    if ($proc.HasExited) { throw 'QEMU exited before the window check' }
    $window = $proc.MainWindowHandle
    if ($window -eq [IntPtr]::Zero) { throw 'Missing QEMU main window' }
    [uint32]$owner = 0
    $thread = [Core.FirmwareControl]::GetWindowThreadProcessId($window, [ref]$owner)
    if (!$thread -or $owner -ne $proc.Id -or $proc.HasExited -or
        ($report.hwnd -and ($window.ToInt64() -ne $report.hwnd -or $thread -ne $report.windowThread))) {
        throw 'Expected the original QEMU window and thread'
    }
    $report.hwnd = $window.ToInt64()
    $report.windowThread = $thread
}
function Read-QmpReply {
    do {
        $line = $proc.StandardOutput.ReadLineAsync().WaitAsync([TimeSpan]::FromSeconds(10)).GetAwaiter().GetResult()
        if (!$line) { throw 'QMP disconnected' }
        Add-Content "$run\qmp.jsonl" $line
        $msg = $line | ConvertFrom-Json
    } while ($msg.event)
    if ($msg.error) { throw $msg.error.desc }
    $msg
}
function Invoke-QmpRequest($command, $parameters = @{}) {
    $json = @{execute=$command; arguments=$parameters} | ConvertTo-Json -Depth 5 -Compress
    $proc.StandardInput.WriteLine($json)
    $proc.StandardInput.Flush()
    $reply = Read-QmpReply
    if (!($reply.PSObject.Properties.Name -contains 'return')) { throw "Unexpected QMP reply to $command" }
}
function Send-MenuKey($key) {
    Invoke-QmpRequest 'send-key' @{keys=@(@{type='qcode';data=$key}); 'hold-time'=70}
    $report.qmpKeys += @{key=$key;ms=$clock.ElapsedMilliseconds}
}
function Save-HostFrame($name) {
    # Supplying the verified HWND on the first capture also prevents the
    # screen helper from moving or making this window topmost.
    Confirm-FirmwareWindow
    $report.hwnd = [FirmwareScreen]::Capture($proc.Id, $report.hwnd, "$run\$name.png")
    $report.host += @{hwnd=$report.hwnd;file="$name.png";ms=$clock.ElapsedMilliseconds;sha256=(Get-FileHash "$run\$name.png").Hash}
}
$proc = $errors = $null
try {
    Assert-ExclusiveQemu
    $proc = [Diagnostics.Process]::Start($start)
    $report.pid = $proc.Id
    $errors = $proc.StandardError.ReadToEndAsync()
    if (!(Read-QmpReply).QMP) { throw 'Missing QMP greeting' }
    Invoke-QmpRequest 'qmp_capabilities'
    Invoke-QmpRequest 'cont'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Milliseconds 4200
    Save-HostFrame 'boot'
    Send-MenuKey 'esc'
    Start-Sleep -Milliseconds 1800
    Save-HostFrame 'boot-options'
    # The diskless EDK II boot picker defaults to EFI Firmware Setup.
    Send-MenuKey 'ret'
    Start-Sleep -Milliseconds 1200
    Save-HostFrame 'front-page'
    foreach ($i in 1..$Down) {
        Send-MenuKey 'down'
        Start-Sleep -Milliseconds 300
    }
    Save-HostFrame 'selection'
    Send-MenuKey 'ret'
    Start-Sleep -Milliseconds 1200
    Save-HostFrame 'boot-manager'
    $report.modules = @($proc.Modules.ModuleName)
    Save-FirmwareReport
    Confirm-FirmwareWindow
    switch ($ExitVia) {
        'qmp' { Invoke-QmpRequest 'quit' }
        'close' {
            if (!$proc.CloseMainWindow()) { throw 'CloseMainWindow failed' }
        }
        'quit-message' {
            if (![Core.FirmwareControl]::PostThreadMessageW($report.windowThread, 0x0012,
                    [UIntPtr]::Zero, [IntPtr]::Zero)) { throw 'Posting WM_QUIT failed' }
        }
    }
    $report.exitRequested = $true
    if (!$proc.WaitForExit(10000)) { throw 'QEMU exit timed out' }
    $stderr = $errors.GetAwaiter().GetResult()
    $report.unexpectedQuitCount = [regex]::Matches($stderr, 'winq-vk: unexpected WM_QUIT').Count
    if ($stderr -match 'winq-vk: (GetMessageW failed|window thread did not exit promptly)') {
        throw 'Unexpected window thread failure'
    }
    if ($ExitVia -eq 'quit-message') {
        # A negative exception status is not a controlled error exit.
        if ($proc.ExitCode -le 0 -or $report.unexpectedQuitCount -ne 1) { throw 'Missing WM_QUIT failure' }
    } elseif ($proc.ExitCode -ne 0 -or $report.unexpectedQuitCount) { throw 'QEMU did not exit cleanly' }
    $report.exitVerified = $true
    if (!$report.modules -or $report.modules -match '^SDL.*\.dll$') { throw 'SDL exclusion check failed' }
    if (@($report.host.sha256 | Sort-Object -Unique).Count -ne 5) { throw 'No visible menu transition' }
    $report.captureComplete = $true
} catch {
    $report.failure = $_.Exception.Message
    Save-FirmwareReport
    throw
} finally {
    if ($proc) {
        if (!$proc.HasExited) {
            $proc.Kill()
            $proc.WaitForExit()
            $report.forcedStop = $true
        }
        $report.exitCode = $proc.ExitCode
        if ($errors) { $errors.GetAwaiter().GetResult() | Set-Content "$run\qemu.err" }
        $proc.Dispose()
    }
    Save-FirmwareReport
}
