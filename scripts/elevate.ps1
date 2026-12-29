param([Parameter(Mandatory)][ValidateSet('doctor','build')][string]$Task,[switch]$V0,[switch]$V1,[switch]$V2,[ValidateSet("v1","dx","theme","monitor","support","lsm","gui","no-monitor","diagnostic")][string]$Preset="v1")
. "$PSScriptRoot/common.ps1"
if ($V2) { $V1 = $true; $Preset = 'no-monitor' }
$variant = if ($V2) { 'v2' } elseif ($V1) { 'v1' } else { 'v0' }
if ($V1) { $V0 = $true }
$script = "$PSScriptRoot\$Task.ps1"
if ($admin) {
    if ($V0) { & $script -V0 -V1:$V1 -V2:$V2 -Preset $Preset } else { & $script }
    return
}
if ($V0) { $out += "\$variant"; CheckDirectory $out }
$log = "$out\$Task-$([guid]::NewGuid().ToString('N')).log"
$command = 'try { & ''{0}'' *> ''{1}'' } catch { Add-Content -LiteralPath ''{1}'' -Value ($_.Exception.Message + $_.ScriptStackTrace); exit 1 }'
$command = $command.Replace('{0}',$script.Replace("'","''")).Replace('{1}',$log.Replace("'","''"))
if ($V0) { $command = $command.Replace(" *>", " -$variant -Preset $Preset *>") }
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
$p = Start-Process "$PSHOME\pwsh.exe" -Verb RunAs -WindowStyle Hidden -PassThru -Wait -ArgumentList "-NoProfile -EncodedCommand $encoded"
Get-Content -LiteralPath $log
exit $p.ExitCode
