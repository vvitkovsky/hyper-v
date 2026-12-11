#Requires -Version 5.1
# The user's saved accounts for VM work: <user folder>\.vm\secrets.json, a list
# of named entries. Each password is encrypted with Windows data protection for
# this Windows user on this computer, so no other user, and not SYSTEM, can
# read it. Names in use:
#   vm-default      the Windows administrator of every VM the skills create
#   vm:<VM name>    the Windows administrator of one VM or template
#   vms-default     the VMS application administrator in test VMs
Add-Type -AssemblyName System.Security

function Get-VMSecretPath { Join-Path (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.vm') 'secrets.json' }

function Test-VMSecretName([string]$Name) { $Name -match '^[A-Za-z0-9][A-Za-z0-9 :._-]{0,99}$' }

function Read-VMSecretStore {
    $path=Get-VMSecretPath
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $store=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    @($store.Secrets | Where-Object { $_ })
}

function Write-VMSecretStore([object[]]$Secrets) {
    $path=Get-VMSecretPath
    New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
    $temporary="$path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [ordered]@{ Version=1; Secrets=@($Secrets | Sort-Object Name) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $temporary -Encoding UTF8
        Move-Item -LiteralPath $temporary -Destination $path -Force
    } finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force } }
}

function Get-VMSecretList {
    # Name, user name and date of every entry. Never a password.
    Read-VMSecretStore | ForEach-Object { [pscustomobject]@{Name=[string]$_.Name;UserName=[string]$_.UserName;Updated=[string]$_.Updated} } | Sort-Object Name
}

function Get-VMSecret {
    # The entry as a credential, or $null when there is none; -Required throws
    # instead, with the command that saves it.
    param([Parameter(Mandatory=$true)][string]$Name,[switch]$Required)
    $entry=@(Read-VMSecretStore | Where-Object Name -EQ $Name) | Select-Object -First 1
    if (-not $entry) {
        if ($Required) { throw "No account is saved under '$Name'. Have the user save it: run vm-secrets\scripts\Set-VMSecret.ps1 -Name '$Name' (it opens the Windows credential dialog). Do not ask for the password in chat." }
        return $null
    }
    try {
        $bytes=[Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String([string]$entry.Password),[Text.Encoding]::UTF8.GetBytes($Name),[Security.Cryptography.DataProtectionScope]::CurrentUser)
    } catch { throw "The account saved under '$Name' cannot be decrypted by this Windows user ($([Environment]::UserName)): it was saved by another user or on another computer. Save it again with Set-VMSecret.ps1." }
    try {
        $secure=New-Object Security.SecureString
        foreach ($character in [Text.Encoding]::Unicode.GetString($bytes).ToCharArray()) { $secure.AppendChar($character) }
        $secure.MakeReadOnly()
        [Management.Automation.PSCredential]::new([string]$entry.UserName,$secure)
    } finally { [Array]::Clear($bytes,0,$bytes.Length) }
}

function Save-VMSecret {
    param([Parameter(Mandatory=$true)][string]$Name,[Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential)
    if (-not (Test-VMSecretName $Name)) { throw "'$Name' cannot be used as a secret name: use letters, digits, spaces and : . _ -" }
    if ([string]::IsNullOrWhiteSpace($Credential.UserName)) { throw 'The user name must not be empty.' }
    if ($Credential.Password.Length -eq 0) { throw 'The password must not be empty.' }
    $bytes=[Text.Encoding]::Unicode.GetBytes($Credential.GetNetworkCredential().Password)
    try {
        $encrypted=[Security.Cryptography.ProtectedData]::Protect($bytes,[Text.Encoding]::UTF8.GetBytes($Name),[Security.Cryptography.DataProtectionScope]::CurrentUser)
    } finally { [Array]::Clear($bytes,0,$bytes.Length) }
    $entry=[pscustomobject]@{Name=$Name;UserName=$Credential.UserName;Password=[Convert]::ToBase64String($encrypted);Updated=(Get-Date).ToString('yyyy-MM-dd HH:mm')}
    Write-VMSecretStore (@(Read-VMSecretStore | Where-Object Name -NE $Name) + $entry)
}

function Remove-VMSecretEntry {
    # Returns whether there was such an entry.
    param([Parameter(Mandatory=$true)][string]$Name)
    $all=@(Read-VMSecretStore)
    $kept=@($all | Where-Object Name -NE $Name)
    if ($kept.Count -eq $all.Count) { return $false }
    Write-VMSecretStore $kept
    $true
}
