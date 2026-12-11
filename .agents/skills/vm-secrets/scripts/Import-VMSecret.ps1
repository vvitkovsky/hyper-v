#Requires -Version 5.1
# Saves an account from a file under a name in the secrets file. The file is
# left in place. Two kinds are read:
#   *.xml   made with Get-Credential | Export-Clixml by this Windows user on
#           this computer (for example an older vm-<VM ID>.cred.xml)
#   *.json  UserName and a machine-encrypted Password, as these scripts and
#           their predecessors save a template's account or the VMS account
#           (guest-credential.json, vms-app-credential.json). Those folders
#           are for administrators only: run through
#           vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Name,[Parameter(Mandatory=$true)][string]$Path)
$ErrorActionPreference='Stop'
try {
    . (Join-Path $PSScriptRoot 'VM-Secrets.ps1')
    if ([IO.Path]::GetExtension($Path) -eq '.json') {
        . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Common.ps1')
        $credential=Read-VMMachineCredential -Path $Path
    } else { $credential=Import-Clixml -LiteralPath $Path }
    if ($credential -isnot [Management.Automation.PSCredential]) { throw "$Path does not hold a credential." }
    Save-VMSecret -Name $Name -Credential $credential
    Write-Host "Saved '$Name' (user $($credential.UserName)) from $Path. The file was left in place."
    exit 0
} catch { Write-Host "SECRET NOT IMPORTED: $($_.Exception.Message)"; exit 1 }
