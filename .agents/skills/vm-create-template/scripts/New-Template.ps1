#Requires -Version 5.1
#Requires -PSEdition Desktop
# Creates a template VM: a fresh Windows from an ISO with every offered update
# and a checkpoint (vm-create-new\scripts\New-VM.ps1), then registered for
# nightly updates (Register-Template.ps1). Test VMs are copied from it with
# vm-create-test.
#
#   -Name 'Windows Server 2022 Template'   must contain the word Template
#   -OS 'Windows Server 2022'              or -Image <iso>; see New-VM.ps1
#   -Edition <words>                       default as in New-VM.ps1
#   -Folder <path>                         default: the "Template folder" setting
#   -ScheduledTime 01:00                   default: the "Nightly update time" setting
#   -SecretName vm-default                 the administrator account to create
#   -Plan                                  show what would be created; changes nothing
#
# Takes one to three hours, mostly Windows Update. Run through
# vm-use\scripts\Invoke-Elevated.ps1 in the background. Exit codes as New-VM.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [string]$OS,
    [string]$Image,
    [string]$Edition,
    [string]$Folder,
    [string]$ComputerName,
    [string]$ScheduledTime,
    [string]$CheckpointName = 'clean',
    [string]$SecretName = 'vm-default',
    [int]$Processors = 0,
    [int]$MemoryGB = 0,
    [int]$DiskGB = 0,
    [string]$SwitchName,
    [string]$Language,
    [string]$TimeZone,
    [switch]$Plan
)
$ErrorActionPreference='Stop'
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    Assert-VMAdministrator
    # The name is what protects a template: the scripts that use, park and
    # delete test VMs refuse a VM with Template in its name.
    if ($Name -notlike '*Template*') { throw "A template's name must contain the word Template, for example '$Name Template'." }
    if (-not $Folder) { $Folder=Get-VMSetting 'Template folder' }
    if (-not $ScheduledTime) { $ScheduledTime=Get-VMSetting 'Nightly update time' }
    if ($ScheduledTime -notmatch '^(?:[01][0-9]|2[0-3]):[0-5][0-9]$') { throw "'$ScheduledTime' is not a 24-hour HH:mm time, for example 00:00 or 02:30." }
    $sameTime=@(Get-VMUpdateInstallations -BaseDirectory $VMTemplateBase | Where-Object Time -EQ $ScheduledTime | ForEach-Object VMName)
    $create=@{Name=$Name;Folder=$Folder;CheckpointName=$CheckpointName;SecretName=$SecretName;Plan=$Plan}
    foreach ($key in @('OS','Image','Edition','ComputerName','Processors','MemoryGB','DiskGB','SwitchName','Language','TimeZone')) {
        if ($PSBoundParameters.ContainsKey($key)) { $create[$key]=$PSBoundParameters[$key] }
    }
} catch { Write-Host "TEMPLATE NOT CREATED: $($_.Exception.Message)"; exit 1 }

$global:LASTEXITCODE=0
& (Get-VMSkillScript vm-create-new New-VM.ps1) @create
$code=$LASTEXITCODE
if ($Plan) {
    Write-Host "  Nightly update: daily at $ScheduledTime host time$(if ($sameTime.Count) { " (also the time of $($sameTime -join ', '); the VMs then need host memory together)" })"
    exit $code
}
if ($code -ne 0) { Write-Host 'TEMPLATE NOT CREATED: see the message above.'; exit $code }
$global:LASTEXITCODE=0
& (Join-Path $PSScriptRoot 'Register-Template.ps1') -VMName $Name -ScheduledTime $ScheduledTime -CheckpointName $CheckpointName -SecretName $SecretName
if ($LASTEXITCODE -ne 0) { Write-Host "TEMPLATE CREATED BUT NOT REGISTERED: '$Name' exists with its checkpoint; run Register-Template.ps1 -VMName '$Name' again."; exit 1 }
Write-Host ''
Write-Host "TEMPLATE READY: $Name (copy it with vm-create-test, New-TestVM.ps1 -TemplateName '$Name')"
exit 0
