param([Parameter(Mandatory)][string]$IntelZip,[Parameter(Mandatory)][string]$SignTool)
$ErrorActionPreference='Stop'
$root='dist/m2'
if((Get-FileHash $IntelZip -Algorithm SHA512).Hash -ne '3621b7dce617cb57b1e243bccf1defa5cacc8c9f1b8857c9ca1e71591eabe8bd64259cdadfdfe6041b7eca10c8324657a86592c4f758bb5d0af8c114bee24cd4'){throw 'Expected Intel 31.3'}
7z x $IntelZip "-o$root" 'PRO2500/Winx64/*/*' -aoa -bso0
if($LASTEXITCODE){throw 'Intel extraction failed'}
$lab="$root/lab"
New-Item $lab -ItemType Directory -Force|Out-Null
$sets=@(Get-Item "$root/images/*/*/*/Windows","$root/PRO2500/Winx64/*" -ErrorAction Stop)
$results=foreach($set in $sets){
    $id=[IO.Path]::GetRelativePath((Resolve-Path $root).Path,$set.FullName)
    $files=Get-ChildItem $set -Recurse -File|Where-Object {$_.Extension -in '.cat','.sys','.inf','.dll' -and $_.FullName -notmatch '\\WinSxS\\'}
    $cats=@($files|Where-Object Extension -eq '.cat')
    foreach($f in $files){
        if($f.FullName -match '\\FileRepository\\' -and $f.Extension -ne '.sys'){continue}
        $cat=$null
        $edited=$null
        $version=$f.VersionInfo.FileVersion
        if($f.Extension -eq '.cat'){
            $cat=(Get-AuthenticodeSignature $f.FullName).Status.ToString()
        }else{
            foreach($c in $cats){
                & $SignTool verify /pa /q /c $c.FullName $f.FullName 2>$null|Out-Null
                if(!$LASTEXITCODE){$cat=$c.Name;break}
            }
        }
        if($f.Extension -eq '.inf'){
            $encoding=if($set.Name -eq 'Windows'){[Text.Encoding]::Unicode}else{[Text.Encoding]::Latin1}
            $s=[IO.File]::ReadAllText($f.FullName,$encoding)
            $version=[regex]::Match($s,'(?im)^DriverVer\s*=.*?,([\d.]+)').Groups[1].Value
            $key=($id -replace '\\','-')+'-'+$f.Name
            $copy="$lab/$key"
            if($set.Name -eq 'Windows'){
                $new=$s.Replace('NTamd64...1','NTamd64')
            }else{
                $line=[regex]::Match($s,'(?m)^%E125CNC[^\r\n]+').Value
                if(!$line){throw '125C missing'}
                if($f.Name -eq 'e2fn.inf'){$line=$line.Replace('.0.1..22000','.0...22000')}
                $new=$s -replace '(?m)^(\[Intel.NTamd64.10.0\.\.\.\d+\])',('$1'+"`r`n"+$line)
            }
            if($s -eq $new){throw 'Unexpected model section'}
            [IO.File]::WriteAllText($copy,$new,$encoding)
            $a=$s -split '\r?\n'; $b=$new -split '\r?\n'
            $diff=@("--- original/$key","+++ lab/$key")
            $offset=0
            for($i=0;$i -lt $a.Count;$i++){
                if($a[$i] -ceq $b[$i+$offset]){continue}
                if($b.Count -gt $a.Count){
                    $diff+="@@ -$i,0 +$($i+1),1 @@";$diff+='+'+$b[$i];$offset++
                }else{
                    $diff+="@@ -$($i+1),1 +$($i+1),1 @@";$diff+='-'+$a[$i];$diff+='+'+$b[$i]
                }
            }
            $diff|Set-Content "$copy.diff"
            if($cat){
                & $SignTool verify /pa /q /c $c.FullName $copy 2>$null|Out-Null
                $edited=$LASTEXITCODE
                if(!$edited){throw 'Unexpected modified INF validation'}
            }
        }
        [pscustomobject]@{Source=$id;File=$f.Name;Location=[IO.Path]::GetRelativePath($set.FullName,$f.FullName);Version=$version;SHA256=(Get-FileHash $f.FullName).Hash;CatalogOrStatus=$cat;ModifiedVerifyExit=$edited}
    }
}
if(!$results -or ($results|Where-Object {!$_.CatalogOrStatus -or ($_.File -like '*.cat' -and $_.CatalogOrStatus -ne 'Valid')})){throw 'One or more original files failed catalog verification'}
$results|Export-Csv "$root/files.csv"
@($IntelZip;foreach($p in Get-Item "$root/images/*/source.txt"){Get-Content $p})|Get-FileHash|Select-Object @{n='Name';e={Split-Path $_.Path -Leaf}},Hash|Export-Csv "$root/sources.csv"
