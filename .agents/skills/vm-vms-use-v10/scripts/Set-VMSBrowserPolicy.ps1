#Requires -Version 5.1
# Prepares Microsoft Edge in a test VM for the VMS v10 sign-in: no first-run
# pages, no "save password" question and no "open Mirasys VAU" question (see
# VMS-Browser.ps1). Install-VMS10.ps1 does this itself; run this for a VM that
# was installed another way, or after its checkpoint was restored. It closes
# Edge in the VM. Run through vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Name)
$ErrorActionPreference='Stop'
$exitCode=1
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    . (Join-Path $PSScriptRoot 'VMS-Browser.ps1')
    Assert-VMAdministrator
    $vm=Start-VMUseVM -VM (Get-VMUseVM $Name)
    $credential=Get-VMUseCredential -VM $vm
    $set=Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Script $script:VMSBrowserPolicyGuest
    Write-Host "BROWSER READY: $Name. Edge policies set: $set"
    $exitCode=0
} catch { Write-Host "BROWSER NOT PREPARED: $($_.Exception.Message)" }
exit $exitCode
