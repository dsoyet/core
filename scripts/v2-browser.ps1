# Pinned Chromium snapshots have no updater. Review before bumping this revision.
param([switch]$Ltsc)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$out = if ($Ltsc) { "$root\dist\ltsc" } else { "$root\dist\v2" }
$apps = "$out\stage\apps"
$path = "$apps\chromium"
$pin = Get-Content -Raw "$root\config\v2-chromium.json" | ConvertFrom-Json
$zip = "$out\cache\chrome-win-$($pin.revision).zip"
if ($Ltsc) {
    $existing = "$root\dist\v2\cache\chrome-win-$($pin.revision).zip"
    if (Test-Path -LiteralPath $existing) { $zip = $existing }
}
foreach ($dir in $out,"$out\cache","$out\stage",$apps,$path) {
    New-Item -Force -ItemType Directory $dir | Out-Null
    if ((Get-Item -LiteralPath $dir).Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { throw "Unexpected link $dir" }
}
if (!(Test-Path -LiteralPath $zip)) {
    curl.exe --fail --show-error --silent --location --retry 3 "$($pin.source)/chrome-win.zip" -o "$zip.partial"
    if ($LASTEXITCODE -ne 0) { throw 'Chromium download failed' }
    Move-Item -LiteralPath "$zip.partial" $zip
}
if ((Get-FileHash $zip).Hash -ne $pin.sha256) { throw 'Chromium archive hash mismatch' }
Remove-Item -LiteralPath $path -Recurse -Force
New-Item -ItemType Directory "$path\locales" | Out-Null

# Exclude installer, updater helpers, interactive UI test suite and SwiftShader.
$files = @(
    "$($pin.version).manifest", 'First Run', 'chrome.exe', 'chrome.dll', 'chrome_renderer.dll',
    'chrome_elf.dll', 'chrome_wer.dll', 'libEGL.dll', 'libGLESv2.dll', 'D3DCompiler_47.dll',
    'dxcompiler.dll', 'vulkan-1.dll', 'icudtl.dat', 'v8_context_snapshot.bin', 'resources.pak',
    'chrome_100_percent.pak', 'chrome_200_percent.pak', 'locales/en-US.pak'
)
$archive = [IO.Compression.ZipFile]::OpenRead($zip)
try {
    foreach ($name in $files) {
        $entry = $archive.GetEntry("chrome-win/$name")
        if (!$entry) { throw "Chromium input missing $name" }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, "$path\$name", $true)
    }
} finally {
    $archive.Dispose()
}
if ((Get-Item "$path\chrome.exe").VersionInfo.FileVersion -ne $pin.version) { throw 'Wrong Chromium version' }
Copy-Item "$root\tests\browser-test.html" $apps -Force
