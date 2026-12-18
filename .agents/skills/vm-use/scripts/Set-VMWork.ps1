#Requires -Version 5.1
# Run through Invoke-Elevated.ps1 -Work <key>. Release also needs the current key.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Name,[switch]$Release)
$ErrorActionPreference='Stop'
try {
    . (Join-Path $PSScriptRoot 'VM-Use.ps1')
    $vm=Get-VMUseVM $Name
    Set-VMUseWork $vm -Release:$Release
    if ($Release) { Write-Host "WORK RELEASED: $Name" }
    else { Write-Host "WORK ASSIGNED: $Name ($global:VMUseWork)" }
    exit 0
} catch { Write-Host "WORK FAILED: $($_.Exception.Message)"; exit 1 }
