#Requires -Version 5.1
# Lists the VMS v9 builds on the build share (setting "VMS builds") that have
# an installer, newest first, or with -Version the installers of one build,
# the default choice first. Read-only; needs no administrator.
[CmdletBinding()]
param([string]$Version,[int]$First = 15)
$ErrorActionPreference='Stop'
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Common.ps1')
    . (Join-Path $PSScriptRoot 'VMS-Build.ps1')
    $root=Get-VMSetting 'VMS builds'
    Write-Host "VMS builds: $root"
    if ($Version) {
        foreach ($file in @(Get-VMSInstallers -BuildRoot $root -Version $Version)) { Write-Host ("  {0} ({1:N1} GB, {2:yyyy-MM-dd HH:mm})" -f $file.Name,($file.Length/1GB),$file.LastWriteTime) }
        exit 0
    }
    $versions=@(Get-VMSBuildVersions $root | Sort-Object Updated -Descending)
    $default=$versions | Where-Object Version -Match '^release-v9\.' | Select-Object -First 1
    foreach ($entry in ($versions | Select-Object -First $First)) { Write-Host ("  {0,-34} {1:yyyy-MM-dd HH:mm}{2}" -f $entry.Version,$entry.Updated,$(if ($default -and $entry.Version -eq $default.Version) { '  <- default of Install-VMS9.ps1' })) }
    if ($versions.Count -gt $First) { Write-Host "  ... and $($versions.Count-$First) older; pass -First for more." }
    exit 0
} catch { Write-Host "BUILDS NOT LISTED: $($_.Exception.Message)"; exit 1 }
