param([string]$Toolchain = "$PSScriptRoot\..\dist\m20\ucrt64\bin")

. "$PSScriptRoot/../scripts/common.ps1"
$env:PATH = "$(Resolve-Path -LiteralPath $Toolchain);$env:PATH"
$run = "$out\interop-$([guid]::NewGuid().ToString('N'))"
CheckDirectory $run
Write-Host "Interop evidence in $run"
# Existing Buildroot probe shaders. Avoid installing shader tools on CS64.
if ((Get-FileHash "$m23\vert.h").Hash -ne 'D843CE98BE466F9098B03738A6517AA6645E6550B8990001113817F86F72479F' -or
    (Get-FileHash "$m23\frag.h").Hash -ne '8E2E42062C4254C29A4B84E814046CF616BC8869AAFC0512C5BEFE8EAFA2F693') {
    throw 'Unexpected Buildroot triangle shaders'
}
gcc.exe -O2 -Wall -Werror -Wno-cast-function-type -I $m23 tests/interop.c -o "$run\interop.exe" -lgdi32 -lopengl32 -lvulkan-1

$PSNativeCommandUseErrorActionPreference = $false
$results = foreach ($vendor in '10de','8086') {
    foreach ($mode in 0,1,2) {
        foreach ($linear in 0,1) {
            if ($mode -eq 2 -and !$linear) { continue }
            $consumer = @('vulkan','gl','pbo')[$mode]
            $tiling = @('optimal','linear')[$linear]
            $name = "$vendor-$consumer-$tiling"
            Write-Host $name
            & "$run\interop.exe" $vendor $linear $mode | Tee-Object "$run\$name.log" | Out-Host
            $code = $LASTEXITCODE
            $status = switch ($code) { 0 {'pass'} 2 {'unsupported'} default {'fail'} }
            [pscustomobject]@{ vendor=$vendor; consumer=$consumer; tiling=$tiling; status=$status; exitCode=$code }
        }
    }
}
$results | ConvertTo-Json | Set-Content "$run\results.json"
$results | Format-Table
if ($results.status -contains 'fail' -or
    ($results | Where-Object { $_.consumer -eq 'vulkan' -and $_.status -ne 'pass' })) {
    throw 'Interop failure. See results.json and the individual logs.'
}
