function SampleGuest {
    $env:PATH = "$root\dist\m20\ucrt64\bin;$env:PATH"
    gcc.exe -Os -Wall -s "$root\tests\sample.c" -o "$run\sample.exe"
    scp.exe -F none -P $sshPort -o BatchMode=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$run\known_hosts" "$run\sample.exe" 'Administrator@127.0.0.1:C:/Core/sample.exe'
    Start-Sleep 30
    $sample = ssh.exe @sshArgs 'C:\Core\sample.exe' | ConvertFrom-Json
    if (!$sample.files -or !$sample.services) { throw 'Empty sample' }
    SaveJson $sample "build-$id\$clone\sample"
    $sample
}
function SendProbe($file) {
    scp.exe -F none -P $sshPort -o BatchMode=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$run\known_hosts" "$root\tests\$file" "Administrator@127.0.0.1:C:/Core/$file"
}
function ConfirmValidation {
    if (!$i) {
        SendProbe v0.nu
        SendProbe nu.nu
    }
    $init = [int]($i -eq 0)
    $probe = ssh.exe @sshArgs ('with-env {V0_TOKEN: "' + $clone + '", V0_INIT: "' + $init + '"} { nu C:\Core\v0.nu }') | ConvertFrom-Json
    $report.boots += @{sshSeconds=$elapsed;probe=$probe;shutdown=$false}
    SaveJson $report $path
    if (!$probe.file -or !$probe.registry -or !$probe.config -or !$probe.key -or !$probe.boot -or
        $probe.user -ne 'Administrator' -or $probe.ip -notmatch 'DHCP Enabled[^\r\n]+Yes' -or
        $probe.ip -notmatch 'Default Gateway[^\r\n]+(?:\r?\n\s+)?10\.0\.2\.2' -or $probe.ip -notmatch '10\.0\.2\.15' -or
        $probe.ip -notmatch 'VirtIO Ethernet' -or $probe.ip -notmatch '10\.0\.2\.3' -or
        ($i -and ($probe.key -ne $report.boots[0].probe.key -or $probe.boot -eq $report.boots[$i-1].probe.boot))) {
        throw 'V0 persistence, network or boot identity failed'
    }
    if (!$V2 -and $i -and !($probe.processes | Where-Object { $_.name -eq "nu.exe" -and $_.session_id -eq 1 })) {
        # sshd can become ready before the interactive startup command.
        foreach ($attempt in 1..10) {
            Start-Sleep 1
            $probe.processes = ssh.exe @sshArgs 'ps -l | select pid name start_time session_id | to json -r' | ConvertFrom-Json
            if ($probe.processes | Where-Object { $_.name -eq "nu.exe" -and $_.session_id -eq 1 }) { break }
        }
        if (!($probe.processes | Where-Object { $_.name -eq "nu.exe" -and $_.session_id -eq 1 })) {
            throw 'Missing local Nu session'
        }
    }
    if (!$i) {
        if ($smoke) { ValidationAudit }
        $report.nu = ssh.exe @sshArgs 'nu C:\Core\nu.nu' | ConvertFrom-Json
        $report.pty = & "$root\tests\interactive.ps1"
        if ($report.nu.version -ne '0.118.0' -or $report.pty.version -ne $report.nu.version) { throw 'Nu mismatch' }
        $check = 'http get --max-time 20sec https://example.com | str contains "Example Domain"'
        if ($V2 -and $Action -eq 'test') {
            $request = @{startedUtc=[DateTime]::UtcNow;exitCode=$null;stderr="https-$i.err"}
            $report.boots[-1].httpsProbe = $request
            $timer = [Diagnostics.Stopwatch]::StartNew()
            try {
                $report.https = ssh.exe @sshArgs $check 2> "$run\$($request.stderr)"
                $request.exitCode = $LASTEXITCODE
            } catch [System.Management.Automation.NativeCommandExitException] {
                $request.exitCode = $_.Exception.ExitCode
            } finally {
                $request.elapsedMs = $timer.ElapsedMilliseconds
            }
            if ($request.exitCode -ne 0) {
                throw "HTTPS validation failed (ssh.exe exit $($request.exitCode), see $($request.stderr))"
            }
        } else {
            $report.https = ssh.exe @sshArgs $check
        }
        if ($report.https -ne 'true') { throw 'HTTPS validation failed' }
        if (!$V2) { ssh.exe @sshArgs '"nu" | save -f C:\Core\local-nu' }
    }
}
function ValidationAudit {
    SendProbe security.nu
    $state = ssh.exe @sshArgs 'nu C:\Core\security.nu' | ConvertFrom-Json
    if (!$state.processes -or $state.firewall -notmatch "State\s+ON" -or $state.rule -notmatch "10\.0\.2\.2/32" -or
        $state.devices.stdout -notmatch "(?s)VEN_1AF4&DEV_1000[^\r\n]*\s+Service\s+REG_SZ\s+netkvm" -or
        $state.devices.stdout -notmatch "(?s)VEN_1AF4&DEV_1001[^\r\n]*\s+Service\s+REG_SZ\s+viostor") { throw 'Check firewall and VirtIO bindings' }
    SaveJson $state "build-$id\$clone\audit"
    $state.tools
}
