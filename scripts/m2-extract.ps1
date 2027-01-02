param([Parameter(Mandatory)][string]$Iso,[Parameter(Mandatory)][string]$OutDir)
$ErrorActionPreference='Stop'
if(Test-Path $OutDir){throw 'Use a fresh output directory'}
New-Item -ItemType Directory $OutDir|Out-Null
$Iso=(Resolve-Path $Iso).Path
$Iso|Set-Content "$OutDir/source.txt"
foreach($kind in 'boot','install'){
    7z e $Iso "sources/$kind.wim" "-o$OutDir" -bso0
    if($LASTEXITCODE){throw 'ISO extraction failed'}
    $wim="$OutDir/$kind.wim"
    $patterns=foreach($name in 'hidi2c','bthpan'){
        foreach($path in "System32/DriverStore/FileRepository/$name.inf_*/*","WinSxS/*$name*/*","INF/$name.inf","System32/drivers/$name.sys"){
            "*/Windows/$path"
            "Windows/$path"
        }
    }
    7z x $wim "-o$OutDir/$kind" @patterns -bso0
    if($LASTEXITCODE -or !(Get-ChildItem "$OutDir/$kind" -Recurse -Filter *.inf)){throw "Check $kind image layout"}
    $mums="$OutDir/$kind/mums"
    7z x $wim "-o$mums" '*/Windows/servicing/Packages/*.mum' -bso0
    if($LASTEXITCODE){throw 'CBS metadata extraction failed'}
    $cats=@(rg -il 'bthpan\.inf|hidi2c\.inf' $mums -g '*amd64~~*.mum' | ForEach-Object {
        [IO.Path]::ChangeExtension([IO.Path]::GetRelativePath((Resolve-Path $mums).Path,(Resolve-Path $_).Path),'cat')
    })
    if($cats.Count){
        7z x $wim "-o$OutDir/$kind" @cats -bso0
        if($LASTEXITCODE){throw 'CBS catalog extraction failed'}
    }
    Get-ChildItem $mums -Recurse -File -Filter *.mum | Remove-Item
    Remove-Item -LiteralPath $wim
}
