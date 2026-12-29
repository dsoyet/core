function BuildDraw([switch]$Wsi) {
    $source = "$root\..\buildroot\external\probe\draw.c"
    if ((Get-FileHash $source).Hash -ne '880316A3779BB33DB1889119E2EBC7802335608BCAF9C1B3A6341FF349C4B51C') {
        throw 'Unexpected Buildroot Vulkan probe'
    }
    Copy-Item $source $run
    $relative = [IO.Path]::GetRelativePath($root,$run).Replace('\','/')
    git apply "--directory=$relative" tests/wsi.patch
    $flags = @(if ($Wsi) { '-DWSI' })
    gcc.exe -O2 @flags -I $m23 -I tests "$run\draw.c" -lvulkan-1 -o "$run\draw.exe"
}
function Monitor($command) {
    $writer.WriteLine((ConvertTo-Json $command -Compress -Depth 8))
    do {
        $response = $reader.ReadLine() | ConvertFrom-Json
        if (!$response -or $response.error) { throw "QMP failure $($response.error.desc)" }
    } while ($response.event)
    $response.return
}
