#Requires -Version 5.1
# Lists the saved accounts: name, user name and when each was saved. Never a
# password. -Name checks one entry: exit code 0 when it exists and this
# Windows user can decrypt it, 3 when it is missing, 1 when it cannot be read.
[CmdletBinding()]
param([string]$Name)
$ErrorActionPreference='Stop'
try {
    . (Join-Path $PSScriptRoot 'VM-Secrets.ps1')
    $all=@(Get-VMSecretList)
    Write-Host "Secrets file: $(Get-VMSecretPath)"
    if ($Name) {
        $entry=$all | Where-Object Name -EQ $Name
        if (-not $entry) { Write-Host "MISSING: no account is saved under '$Name'."; exit 3 }
        $null=Get-VMSecret -Name $Name
        Write-Host "OK: '$Name' is saved for user $($entry.UserName) ($($entry.Updated))."
        exit 0
    }
    if (-not $all.Count) { Write-Host '  none saved yet' }
    foreach ($entry in $all) { Write-Host ("  {0,-34} user {1,-24} saved {2}" -f $entry.Name,$entry.UserName,$entry.Updated) }
    exit 0
} catch { Write-Host "SECRETS NOT READ: $($_.Exception.Message)"; exit 1 }
