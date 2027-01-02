. "$PSScriptRoot/common.ps1"
$env:RUSTFLAGS = '-C target-feature=+crt-static'
cargo build --locked --release --jobs 4 --manifest-path shell/Cargo.toml --target-dir dist/v2/cargo
$stage = "$out\v2\stage\shell"
CheckDirectory $stage
Copy-Item dist/v2/cargo/release/shell.exe,config/shell.json $stage
