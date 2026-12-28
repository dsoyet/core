# Force a real SSH PTY even when Task has no local terminal.
$info = [Diagnostics.ProcessStartInfo]::new('ssh.exe')
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
$info.RedirectStandardInput = $info.RedirectStandardOutput = $true
foreach ($arg in @('-tt') + $sshArgs) { $info.ArgumentList.Add($arg) }
$session = [Diagnostics.Process]::Start($info)
try {
    $buffer = [byte[]]::new(8192)
    $output = $session.StandardOutput.BaseStream
    $stdin = $session.StandardInput.BaseStream
    function SendText([string]$text) {
        $stdin.Write([Text.Encoding]::UTF8.GetBytes($text))
        $stdin.Flush()
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $response = ''
    $sent = $false
    while (!$session.HasExited -and $timer.Elapsed.TotalSeconds -lt 30) {
        $read = $output.ReadAsync($buffer,0,$buffer.Length)
        if (!$read.Wait(10000) -or !$read.Result) { break }
        $response += [Text.Encoding]::UTF8.GetString($buffer,0,$read.Result)
        if (!$sent -and $response.Contains('133;B')) {
            SendText ('print ([$nu.is-interactive (version | get version) $env.config.show_banner (chcp.com | str contains "65001") (1 + 41)] | to json -r)' + [char]13)
            $sent = $true
        }
        if ($response -match '\[true,"([0-9.]+)",false,true,42\]') {
            $version = $Matches[1]
            SendText ('exit' + [char]13)
            if (!$session.WaitForExit(10000) -or $session.ExitCode -ne 0) { throw 'SSH PTY exit failed' }
            return @{interactive=$true;version=$version;codePage=65001}
        }
    }
    throw 'Nushell SSH interaction failed'
} finally {
    if (!$session.HasExited) { $session.Kill() }
    $session.Dispose()
}
