#Requires -Version 7.0
# SPDX-License-Identifier: Apache-2.0
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$DataRoot,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')][string]$VMName,
    [Parameter(Mandatory)][string]$Exporter,
    [Parameter(Mandatory)][string]$SignedDriverDirectory,
    [string]$DotNetRoot,
    [string]$PowerShellPath = (Get-Process -Id $PID).Path
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $DataRoot).Path
if (!(Test-Path -LiteralPath (Join-Path $root "data/reims-ctl/vms/$VMName/vm.toml"))) {
    throw 'Select an existing macOS VM in this data folder.'
}
$tool = Get-Item -LiteralPath $Exporter
$pwsh = Get-Item -LiteralPath $PowerShellPath
$driver = Get-Item -LiteralPath $SignedDriverDirectory
if ($tool.PSIsContainer -or $tool.Extension -ne '.exe' -or $pwsh.Name -ne 'pwsh.exe' -or
    !$driver.PSIsContainer -or !(Test-Path -LiteralPath (Join-Path $driver.FullName 'libusb0.cat'))) {
    throw 'Provide PowerShell 7, the compiled exporter, and the signed libusb-win32 bin directory.'
}
$privateData = Join-Path $root 'plugins/data/reimscommunity.usb-passthrough'
$null = New-Item -ItemType Directory -Path $privateData -Force
$controller = Join-Path $PSScriptRoot 'Start-ReimsIPhoneUsb.ps1'
$local = Join-Path $PSScriptRoot 'Start-ReimsLocalUsb.ps1'
$qmp = Join-Path $PSScriptRoot 'IPhoneQmp.ps1'
$hashes = (Get-FileHash -LiteralPath $controller,$local,$qmp).Hash
$controllerDir = Join-Path $privateData ("controller-$($hashes[0].Substring(0,12))-$($hashes[1].Substring(0,12))-$($hashes[2].Substring(0,12))")
$null = New-Item -ItemType Directory -Path $controllerDir -Force
Copy-Item -LiteralPath $controller,$local,$qmp -Destination $controllerDir
$profile = [ordered]@{
    Controller = Join-Path $controllerDir 'Start-ReimsIPhoneUsb.ps1'
    LocalController = Join-Path $controllerDir 'Start-ReimsLocalUsb.ps1'
    PowerShell = $pwsh.FullName
    Exporter = $tool.FullName
    SignedDriver = $driver.FullName
    DotNetRoot = if ($DotNetRoot) { (Resolve-Path -LiteralPath $DotNetRoot).Path } else { '' }
}
$final = Join-Path $privateData "iphone-$($VMName.ToLowerInvariant()).json"
$stage = Join-Path $privateData ('profile-' + [Guid]::NewGuid().ToString('N') + '.tmp')
try {
    [IO.File]::WriteAllText($stage, ($profile | ConvertTo-Json))
    [IO.File]::Move($stage, $final, $true)
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Force }
}
Write-Output $final
