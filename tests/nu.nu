let $file = (mktemp)
let message = 'Server Core · 中文 → ✓'
$message | save -f $file
let bytes = (open --raw $file | into binary)
let records = [{name: alpha, count: 2}, {name: beta, count: 3}]
mut total = 0
for row in $records {
    $total += $row.count
}
let selected = ($records | where count > 2 | get name | first)
rm $file

if ($bytes != ($message | into binary)) or $total != 5 or $selected != 'beta' {
    error make {msg: 'UTF-8 or structured data test failed'}
}
{version: (version | get version), utf8: ($bytes | encode hex), total: $total, selected: $selected} | to json -r
