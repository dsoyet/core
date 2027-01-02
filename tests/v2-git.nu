# Run only in an isolated temporary test directory.
def main [test_dir: path] {
    cd $test_dir
    $env.GIT_CONFIG_NOSYSTEM = "1"
    $env.GIT_CONFIG_GLOBAL = ($env.PWD | path join gitconfig)
    $env.GIT_TERMINAL_PROMPT = "0"
    ^git.exe init --quiet -b main seed
    "seed" | save seed/test.txt
    ^git.exe -C seed add test.txt
    ^git.exe -C seed -c user.name=Test -c user.email=test@example.invalid commit -qm seed
    ^git.exe clone --quiet --no-local seed work
    cd work
    "中文开发" | save -f test.txt
    let changed = (^git.exe status --porcelain=v1 | str trim)
    let diff = (^git.exe --no-pager diff -- test.txt)
    if $changed != "M test.txt" or not ($diff | str contains "+中文开发") {
        error make {msg: "Git status or UTF-8 diff mismatch"}
    }
    ^git.exe add test.txt
    ^git.exe -c user.name=Test -c user.email=test@example.invalid commit -qm edited
    let count = (^git.exe rev-list --count HEAD | str trim)
    let clean = (^git.exe status --porcelain=v1 | str trim)
    if $count != "2" or $clean != "" or (^git.exe show "HEAD:test.txt") != "中文开发" {
        error make {msg: "Git history or UTF-8 data mismatch"}
    }
    {nu: (version).version, git: (^git.exe --version | str trim), commits: ($count | into int), status: $changed, clean: true, utf8: true} | to json -r
}
