# Build an instrumented renderer separately. No package files are changed.
. "$PSScriptRoot/common.ps1"
$pin = Get-Content config/v27.json -Raw | ConvertFrom-Json
$src = "$out\v1\renderer-diagnostics"
$build = "$src-build"
$release = "$out\v27\native-min"
$diag = "$out\v27\diagnostics"
$revision = $pin.diagnosticRenderer
if ($revision -notmatch '^[0-9a-f]{40}$' -or
    (Get-FileHash "$out\m20\toolchain.ready").Hash -ne $pin.toolchainSHA256) {
    throw 'Expected a pinned diagnostic toolchain'
}
if (!(Test-Path -LiteralPath $src)) {
    git -c core.autocrlf=false clone --depth=1 --revision=$revision https://github.com/dsoyet/winq-emu-virglrenderer.git $src
}
if ((git -C $src rev-parse HEAD) -ne $revision -or (git -C $src status --porcelain)) {
    throw 'Diagnostic source mismatch'
}
$metadata = Get-Content "$release\build.json" -Raw | ConvertFrom-Json
if ($metadata.variant -ne 'native-min' -or $metadata.qemuCommit -ne $pin.qemu -or
    $metadata.rendererCommit -ne $pin.renderer -or $metadata.runtimeSHA256 -ne (Get-FileHash "$release\runtime.json").Hash) {
    throw 'Build the pinned native-min runtime first'
}
if (Get-Process qemu-system-x86_64 -ErrorAction Ignore | Where-Object Path -eq "$diag\qemu-system-x86_64.exe") {
    throw 'Diagnostic runtime in use'
}
$u = "$out\m20\ucrt64"
$env:PATH = "$u\bin;$env:PATH"
$env:CC = 'gcc'
$env:PKG_CONFIG_PATH = "$u/lib/pkgconfig"
$env:PYTHONDONTWRITEBYTECODE = '1'
if (!(Test-Path "$build\build.ninja")) {
    meson.exe setup $build $src -Dvenus=true -Dvideo=true -Dtests=false -Dcheck-gl-errors=true
}
ninja.exe -C $build -j2 src/libvirglrenderer-1.dll
CheckDirectory $diag
foreach ($file in (Get-Content "$release\runtime.json" -Raw | ConvertFrom-Json)) {
    if ($file.name -notmatch '^[\w.-]+\.(exe|dll)$' -or $file.name -match '^SDL' -or
        (Get-FileHash "$release/$($file.name)").Hash -ne $file.Hash) { throw 'Release binary mismatch' }
    $srcfile = if ($file.name -eq 'libvirglrenderer-1.dll') { "$build/src/$($file.name)" } else { "$release/$($file.name)" }
    Copy-Item -LiteralPath $srcfile -Destination $diag
}
@{commit=$revision;sha256=(Get-FileHash "$diag\libvirglrenderer-1.dll").Hash} |
    ConvertTo-Json | Set-Content "$diag\profile.json"
