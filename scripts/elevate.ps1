param([Parameter(Mandatory)][ValidateSet('doctor','build')][string]$Task,[switch]$V0)
. "$PSScriptRoot/common.ps1"
$script = "$PSScriptRoot\$Task.ps1"
if ($admin) {
    if ($V0) { & $script -V0 } else { & $script }
    return
}
if ($V0) { $out += "\v0"; CheckDirectory $out }
$log = "$out\$Task-$([guid]::NewGuid().ToString('N')).log"
$command = 'try { & ''{0}'' *> ''{1}'' } catch { Add-Content -LiteralPath ''{1}'' -Value ($_.Exception.Message + $_.ScriptStackTrace); exit 1 }'
$command = $command.Replace('{0}',$script.Replace("'","''")).Replace('{1}',$log.Replace("'","''"))
if ($V0) { $command = $command.Replace(" *>", " -V0 *>") }
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
$p = Start-Process "$PSHOME\pwsh.exe" -Verb RunAs -WindowStyle Hidden -PassThru -Wait -ArgumentList "-NoProfile -EncodedCommand $encoded"
Get-Content -LiteralPath $log
exit $p.ExitCode
