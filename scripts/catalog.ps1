$catalog = @{
    images = $images
    media = $report.media
    baseBytes = $report.sourceBytes
    customBytes = $report.customBytes
    selection = $selected
    resolved = @(Get-ChildItem "$dest\pkgs" -Recurse -Filter *.cab | ForEach-Object { $_.FullName.Substring($dest.Length+1) })
    tools = @(Get-Item $gen,"$iso\ValidationOSImageBuilder\x64\ValidationOSImageBuilderCLI.exe","$iso\SDK\APIs\*.xml" |
        Select-Object FullName,Length)
    features = @(foreach ($file in Get-ChildItem "$iso\GenImage\Configs" -Recurse -Filter *.pkg) {
        $items = (Get-Content $file.FullName).Trim()
        @{path=$file.FullName.Substring(3); includes=@($items -match '^\+include' -replace '^\+include\s+','')
          packages=@($items -match '^Microsoft-'); notes=@($items -match '^# .')}
    })
    cabs = @(foreach ($cab in Get-ChildItem "$iso\cabs" -Recurse -Filter *.cab) {
        $group = switch -Regex ($cab.Name) {
            'Driver|PnP|GPIO|Devices' { 'driver' }
            'Network|Connectivity|WLAN|WWAN|RemoteFS|RAS-|TerminalServices' { 'network' }
            'Graphics|OpenGL|GDI|Fonts' { 'graphics' }
            'Apps|COM-|NetFx|PowerShell|Runtime|Tools|WPF|Test' { 'runtime' }
            'Secure|Privacy|SmartCard|LockMemory' { 'security' }
        }
        @{path=$cab.FullName.Substring(3);bytes=$cab.Length;tags=@($group)}
    })
}
if ($V1) {
    $catalog.payloads = foreach ($cab in Get-ChildItem "$dest\pkgs\neutral" -Filter *.cab) {
        $contents = tar.exe -tf $cab.FullName
        @{cab=$cab.Name; files=@($contents -match '\.(dll|exe|inf|sys)$' | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object -Unique)}
    }
}
SaveJson $catalog "build-$id\catalog"

# Union of the ISO SDK's base and selected CAB declarations, not the all-features list.
[xml]$xml = Get-Content "$iso\SDK\APIs\WinVOS_DDIs.xml" -Raw
$apis = $xml.API_WHITELIST.APIs
$seen = @{}
foreach ($api in $apis.API) { $seen["$($api.ModuleName)!$($api.Name)"] = 1 }
$missing = @()
foreach ($package in $catalog.selection) {
    $module = $package -replace '-Package$','_DDIs.xml'
    if ($V1 -and !(Test-Path "$iso\SDK\APIs\$module")) {
        $missing += $package
        continue
    }
    [xml]$extra = Get-Content "$iso\SDK\APIs\$module" -Raw
    foreach ($api in $extra.API_WHITELIST.APIs.API) {
        $symbol = "$($api.ModuleName)!$($api.Name)"
        if (!$seen[$symbol]) {
            $null = $apis.AppendChild($xml.ImportNode($api,$true))
            $seen[$symbol] = 1
        }
    }
}
$xml.Save("$work\apisurface.xml")
$imports = foreach ($line in & "$root\dist\m20\ucrt64\bin\objdump.exe" -p "$win\Core\nu.exe") {
    if ($line -match 'DLL Name: (\S+)') { $dll = $Matches[1] }
    if ($line -match '^\s*[a-f0-9]+\s+<none>\s+\S+\s+(\S+)') {
        $symbol = "$dll!$($Matches[1])"
        @{symbol=$symbol;listed=$seen.ContainsKey($symbol)}
    }
}
if (!$imports) { throw 'Empty import list' }
SaveJson @{apis=$seen.Count; imports=$imports; missingDeclarations=$missing} "build-$id\api"
