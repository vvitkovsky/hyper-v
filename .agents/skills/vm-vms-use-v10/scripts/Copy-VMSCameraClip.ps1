#Requires -Version 5.1
# Puts a .wmv clip into the v10 recorder's folder of a test VM
# (C:\Program Files\Mirasys VMS\VmsRecorderService), where the ASFSyncCapture
# driver plays it as a virtual camera. Same parameters as the v9 script it
# calls: -Name <vm> [-Clip <name|path>], or -List (no administrator).
# Run through vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding()]
param([string]$Name,[string]$Clip,[switch]$List)
$shared=Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-vms-use-v9\scripts\Copy-VMSCameraClip.ps1'
if (-not (Test-Path -LiteralPath $shared)) { Write-Host "CAMERA CLIP FAILED: the vm-* skills are installed as a set, but $shared is missing."; exit 1 }
$arguments=@{Product='v10'}
if ($Name) { $arguments.Name=$Name }
if ($List) { $arguments.List=$true }
if ($Clip) { $arguments.Clip=$Clip }
& $shared @arguments
exit $LASTEXITCODE
