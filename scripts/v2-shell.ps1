. "$PSScriptRoot/common.ps1"
$env:RUSTFLAGS = '-C target-feature=+crt-static'
cargo build --locked --release --jobs 4 --manifest-path shell/Cargo.toml --target-dir dist/v2/cargo
$stage = "$out\v2\stage\shell"
CheckDirectory $stage
Copy-Item dist/v2/cargo/release/shell.exe,config/shell.json $stage
$env:PATH = "$root\dist\m20\ucrt64\bin;$env:PATH"
gcc.exe -Wall -Wextra -Werror -Os -s shell/user.c -o dist/v2/stage/user.exe -ladvapi32
