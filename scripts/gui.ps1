. "$PSScriptRoot/common.ps1"
$env:RUSTFLAGS = '-C target-feature=+crt-static'
cargo build --locked --manifest-path tests/gui/Cargo.toml --target-dir dist/gui
