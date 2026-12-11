#Requires -Version 5.1
# Checks that the v10 recorder in a test VM is writing video to its recording
# disk. Same parameters as the v9 script it calls: -Name <vm> [-Seconds 120].
# Run through vm-use\scripts\Invoke-Elevated.ps1. Exit 0 recording, 1 not.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Name,[int]$Seconds = 120)
$shared=Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-vms-use-v9\scripts\Test-VMSRecording.ps1'
if (-not (Test-Path -LiteralPath $shared)) { Write-Host "NOT RECORDING: the vm-* skills are installed as a set, but $shared is missing."; exit 1 }
& $shared -Name $Name -Seconds $Seconds
exit $LASTEXITCODE
