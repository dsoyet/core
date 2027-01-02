# Run locally on the intended target. No current package is approved.
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InstanceId,
    [Parameter(Mandatory)][string]$Inf,
    [switch]$Apply,
    [switch]$RecoveryReady,
    [switch]$NetworkChangeApproved
)
$ErrorActionPreference='Stop'
$os=Get-CimInstance Win32_OperatingSystem
if($os.BuildNumber -ne '26100' -or $os.ProductType -ne 3 -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64'){throw 'Unsupported target'}
if($InstanceId -notmatch '^(PCI\\VEN_8086&DEV_125C&|ACPI\\ELAN06FA\\|BTH\\MS_BTHPAN\\)'){throw 'Outside M2 scope'}
$device=Get-PnpDevice -PresentOnly -InstanceId $InstanceId
if(@($device).Count -ne 1 -or $device.InstanceId -ne $InstanceId -or [int]$device.ConfigManagerErrorCode -ne 28){throw 'Expected one unbound device'}
$file=Get-Item -LiteralPath $Inf
if($file.Extension -ne '.inf'){throw 'Expected an INF'}
# Only add records after lab review of all supported IDs, CAT membership,
# services, Server models and rollback. Key by the reviewed INF SHA-256.
$approved=@{}
$package=$approved[(Get-FileHash -LiteralPath $file.FullName).Hash]
if(!$package -or $package.InstanceId -ne $InstanceId){throw 'No reviewed signed package for this instance'}
foreach($entry in $package.Files.GetEnumerator()){
    $path=Join-Path $file.DirectoryName $entry.Key
    if((Get-FileHash -LiteralPath $path).Hash -ne $entry.Value){throw "Unexpected file $path"}
}
$cat=Join-Path $file.DirectoryName $package.Catalog
if((Get-AuthenticodeSignature -LiteralPath $cat).Status -ne 'Valid'){throw 'Invalid catalog'}
if(!$Apply){return}
if(!$RecoveryReady -or ($InstanceId -notlike 'ACPI*' -and !$NetworkChangeApproved)){throw 'Recovery or network approval missing'}
if($PSCmdlet.ShouldProcess($InstanceId,'Install approved driver package')){
    pnputil.exe /add-driver $file.FullName /install
    $code=$LASTEXITCODE
    if($code -eq 3010){throw 'Restart required. Stop for approval.'}
    if($code){throw "PnPUtil exit $code"}
    & "$PSScriptRoot/m2-audit.ps1"
}
