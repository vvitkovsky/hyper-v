#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Name,
    [ValidateRange(0,1048576)][double]$MinFreeGB=5,
    [string]$Target,[ValidateRange(1,65535)][int]$Port
)
$ErrorActionPreference='Stop'
try {
    . (Join-Path $PSScriptRoot 'VM-Use.ps1')
    if ([bool]$Target -ne [bool]$Port) { throw 'Provide both Target and Port for a TCP check.' }
    $vm=Lock-VMUseTest (Get-VMUseVM $Name)
    $results=@(Test-VMUseHealth $vm $Target $Port $MinFreeGB)
    if ('FAIL' -in $results) { Write-Host 'HEALTH FAILED'; exit 1 }
    if ('WARN' -in $results) { Write-Host 'HEALTH WARNINGS'; exit 2 }
    Write-Host 'HEALTH OK'
    exit 0
} catch { Write-Host "HEALTH FAILED: $($_.Exception.Message)"; exit 1 }
