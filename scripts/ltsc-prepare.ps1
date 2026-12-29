$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$repo = Split-Path $PSScriptRoot
$out = "$repo\dist\ltsc"
$nu = (Get-Content "$repo\config\m1.json" -Raw | ConvertFrom-Json).nushell
$zip = "$repo\dist\nu-$($nu.version)-x86_64-pc-windows-msvc.zip"
if (!(Test-Path -LiteralPath $zip)) {
    $url = "https://github.com/nushell/nushell/releases/download/$($nu.version)/$(Split-Path -Leaf $zip)"
    curl.exe --fail --location --proto '=https' --silent --show-error --retry 2 -o "$zip.part" $url
    if ((Get-FileHash "$zip.part").Hash -ne $nu.sha256) { throw 'Nushell download verification failed' }
    Move-Item -LiteralPath "$zip.part" -Destination $zip
}
if ((Get-FileHash $zip).Hash -ne $nu.sha256) { throw 'Invalid Nushell archive' }
# Native Venera D3D11 stalls before the first visible Zed frame, even without DComp.
# Stage the original release with the pinned app-local V2 DXVK libraries.
& "$PSScriptRoot\v2-dev.ps1" -Ltsc
$path = $env:Path
try { & "$PSScriptRoot\v2-zed-dxvk.ps1" -Ltsc } finally { $env:Path = $path }
& "$PSScriptRoot\v2-browser.ps1" -Ltsc
$flags = $env:RUSTFLAGS
try {
    $env:RUSTFLAGS = '-C target-feature=+crt-static'
    cargo build --locked --release --jobs 4 --manifest-path "$repo\shell\Cargo.toml" --target-dir "$out\cargo"
} finally { $env:RUSTFLAGS = $flags }
