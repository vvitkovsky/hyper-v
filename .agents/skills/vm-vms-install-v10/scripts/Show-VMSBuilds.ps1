#Requires -Version 5.1
# Lists the VMS v10 versions on the build share (setting "VMS builds") that
# have all four product setups, or with -Version the setups of one version.
# Read-only; needs no administrator.
[CmdletBinding()]
param([string]$Version)
$ErrorActionPreference='Stop'
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Common.ps1')
    . (Join-Path $PSScriptRoot 'VMS-Setups.ps1')
    $root=Get-VMSetting 'VMS builds'
    Write-Host "VMS builds: $root"
    if ($Version) {
        foreach ($setup in @(Get-VMSSetups -BuildRoot $root -Version $Version)) {
            Write-Host ("  {0,-15} {1} ({2:yyyy-MM-dd HH:mm}, {3} files, {4:N1} GB)" -f $setup.Name,$setup.Setup.FullName,$setup.Setup.LastWriteTime,$setup.Files.Count,($setup.Bytes/1GB))
        }
        exit 0
    }
    foreach ($entry in @(Get-VMSSetupVersions $root | Sort-Object Updated -Descending)) { Write-Host ("  {0,-44} {1:yyyy-MM-dd HH:mm}{2}" -f $entry.Version,$entry.Updated,$(if ($entry.Version -eq 'main') { '  <- default of Install-VMS10.ps1' })) }
    exit 0
} catch { Write-Host "BUILDS NOT LISTED: $($_.Exception.Message)"; exit 1 }
