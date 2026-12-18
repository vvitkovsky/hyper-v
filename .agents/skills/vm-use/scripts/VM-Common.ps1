#Requires -Version 5.1
# Base for the scripts of every vm-* skill: where the skills really are, the
# user's settings file, the per-VM lock, guest commands with a timeout and
# credentials encrypted for this machine. Loading it calls nothing in Hyper-V
# and reads nothing from the user's folder, so a SYSTEM task can load it too.

function Resolve-VMRealPath {
    # The path with every directory junction or link in it followed. The skills
    # are usually reached through a junction in the user's folder; scheduled
    # tasks and saved state must name the checkout itself.
    param([Parameter(Mandatory=$true)][string]$Path)
    $full=[IO.Path]::GetFullPath($Path).TrimEnd('\')
    for ($round=0; $round -lt 16; $round++) {
        $probe=$full; $followed=$false
        while ($probe -and $probe.Length -gt 3) {
            $item=Get-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $item.Target) {
                $target=[string]@($item.Target)[0]
                if (-not [IO.Path]::IsPathRooted($target)) { $target=Join-Path (Split-Path -Parent $probe) $target }
                $full=[IO.Path]::GetFullPath($target.TrimEnd('\')+$full.Substring($probe.Length)).TrimEnd('\')
                $followed=$true
                break
            }
            $probe=Split-Path -Parent $probe
        }
        if (-not $followed) { break }
    }
    $full
}

# <checkout>\.agents\skills\vm-use\scripts, and the folder holding all skills.
$VMUseScripts=Resolve-VMRealPath $PSScriptRoot
$VMSkills=Split-Path -Parent (Split-Path -Parent $VMUseScripts)

function Get-VMSkillScript {
    # Full path of a script of one of the vm-* skills, for example
    # Get-VMSkillScript vm-create-new Update-VM.ps1.
    param([Parameter(Mandatory=$true)][string]$Skill,[Parameter(Mandatory=$true)][string]$Script)
    $path=Join-Path (Join-Path (Join-Path $VMSkills $Skill) 'scripts') $Script
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "The vm-* skills are installed as a set, but $Skill\scripts\$Script is missing under $VMSkills." }
    $path
}

function Test-VMAdministrator {
    [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-VMAdministrator {
    if (-not (Test-VMAdministrator)) { throw 'This script needs an administrator. Run it through vm-use\scripts\Invoke-Elevated.ps1.' }
}

# ---- Settings ----------------------------------------------------------------
# One file per user, <user folder>\.vm\settings.md: a Markdown table of
# Setting | Value | Used for. It is created from settings.template.md on first
# use. Scripts read it themselves, so nobody has to pass its values along.

function Get-VMHome { Join-Path ([Environment]::GetFolderPath('UserProfile')) '.vm' }

function Get-VMSettingsPath { Join-Path (Get-VMHome) 'settings.md' }

function Read-VMSettingsTable([string]$Path) {
    $table=@{}
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        if ($line -notmatch '^\s*\|([^|]*)\|([^|]*)\|') { continue }
        $name=$Matches[1].Trim().Trim('`'); $value=$Matches[2].Trim().Trim('`').Trim()
        if (-not $name -or $name -eq 'Setting' -or $name -match '^[-: ]+$') { continue }
        $table[$name.ToLowerInvariant()]=$value
    }
    $table
}

function Get-VMSettings {
    # Every setting as name (lower case) -> value; the template's value where
    # the user's file leaves one empty or does not have it yet.
    if ($global:VMSettingsCache) { return $global:VMSettingsCache }
    $template=Join-Path (Split-Path -Parent $VMUseScripts) 'settings.template.md'
    $path=Get-VMSettingsPath
    if (-not (Test-Path -LiteralPath $path)) {
        New-Item -ItemType Directory -Path (Get-VMHome) -Force | Out-Null
        Copy-Item -LiteralPath $template -Destination $path
        Write-Host "Created the settings file with the default values: $path"
    }
    $settings=Read-VMSettingsTable $template
    $own=Read-VMSettingsTable $path
    foreach ($name in $own.Keys) { if ($own[$name]) { $settings[$name]=$own[$name] } }
    $global:VMSettingsCache=$settings
    $settings
}

function Get-VMSetting {
    # One value. A leading ~ is the user's folder and %NAME% an environment
    # variable. An empty value is an error unless -AllowEmpty.
    param([Parameter(Mandatory=$true)][string]$Name,[switch]$AllowEmpty)
    $settings=Get-VMSettings
    $key=$Name.ToLowerInvariant()
    if (-not $settings.ContainsKey($key)) { throw "There is no setting named '$Name' in $(Get-VMSettingsPath)." }
    $value=[string]$settings[$key]
    if (-not $value) {
        if ($AllowEmpty) { return '' }
        throw "The setting '$Name' is empty. Fill it in in $(Get-VMSettingsPath)."
    }
    if ($value -match '^~(?=$|[\\/])') { $value=[Environment]::GetFolderPath('UserProfile')+$value.Substring(1) }
    [Environment]::ExpandEnvironmentVariables($value)
}

function Get-VMCacheFolder {
    # Host-local copies of ISO files and installers.
    $folder=Get-VMSetting 'Cache folder' -AllowEmpty
    if (-not $folder) { $folder=Join-Path (Get-VMSetting 'VM folder') '.cache' }
    $folder
}

# ---- Per-VM lock -------------------------------------------------------------

function Enter-VMUpdateMutex {
    param([Parameter(Mandatory=$true)][guid]$VMId,[switch]$Network)
    # A VM keeps the same lock across source-folder moves and Windows sessions.
    $security = New-Object Security.AccessControl.MutexSecurity
    foreach ($sid in @(
        [Security.Principal.SecurityIdentifier]::new('S-1-5-18'),
        [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'),
        [Security.Principal.WindowsIdentity]::GetCurrent().User
    )) {
        $security.AddAccessRule([Security.AccessControl.MutexAccessRule]::new($sid,'FullControl','Allow'))
    }
    $created = $false
    $name = "Global\HyperVNightlyUpdate-" + $VMId.ToString('D')
    if ($Network) { $name+='-Network' }
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $mutex = [Threading.MutexAcl]::Create($false,$name,[ref]$created,$security)
    } else {
        $mutex = [Threading.Mutex]::new($false,$name,[ref]$created,$security)
    }
    try {
        try { $acquired = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw 'Another maintenance, registration or copy operation owns this VM. Wait for it to finish.' }
        return $mutex
    } catch {
        $mutex.Dispose()
        throw
    }
}

function Exit-VMUpdateMutex {
    param([Threading.Mutex]$Mutex)
    if ($Mutex) {
        try { $Mutex.ReleaseMutex() }
        finally { $Mutex.Dispose() }
    }
}

# ---- Guest commands ----------------------------------------------------------

function Invoke-VMGuestCommand {
    param(
        [Parameter(Mandatory=$true)][guid]$VMId,
        [Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential,
        [Parameter(Mandatory=$true)][scriptblock]$Script,
        [object[]]$Arguments=@(),
        [int]$TimeoutSeconds=60
    )
    # PowerShell Direct can stall during boot; bound every call.
    $job=Invoke-Command -VMId $VMId -Credential $Credential -ScriptBlock $Script -ArgumentList $Arguments -AsJob
    try {
        if (-not (Wait-Job -Job $job -Timeout $TimeoutSeconds)) { throw "Guest command timed out after $TimeoutSeconds seconds." }
        Receive-Job -Job $job -ErrorAction Stop
        if ($job.State -ne 'Completed') { throw "Guest command ended in state $($job.State)." }
    } finally { Remove-Job -Job $job -Force -ErrorAction SilentlyContinue }
}

function Wait-VMGuest {
    # Returns the guest's computer name and boot time once it differs from PreviousBoot.
    param(
        [Parameter(Mandatory=$true)][guid]$VMId,
        [Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential,
        [string]$PreviousBoot='',
        [Parameter(Mandatory=$true)][datetime]$Deadline
    )
    $lastFailure=''
    do {
        try {
            $guest=Invoke-VMGuestCommand -VMId $VMId -Credential $Credential -Script {
                [pscustomobject]@{Name=$env:COMPUTERNAME;Boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('o')}
            }
            if ($guest -and $guest.Boot -ne $PreviousBoot) { return $guest }
        } catch {
            if ($_.Exception.Message -ne $lastFailure) { $lastFailure=$_.Exception.Message; Write-Verbose "Guest not ready: $lastFailure" }
        }
        # Short, so a booted guest is noticed quickly; each probe is cheap.
        Start-Sleep -Seconds 3
    } while ((Get-Date) -lt $Deadline)
    throw "Windows did not become reachable through PowerShell Direct by $($Deadline.ToString('HH:mm:ss')). Last error: $lastFailure"
}

# ---- Credentials encrypted for this machine ----------------------------------
# A template's nightly task runs as SYSTEM, which cannot read the user's
# secrets file. Its guest account is therefore also kept encrypted for the
# machine, in a folder only SYSTEM and administrators can open.

function Set-VMAdminOnlyAcl {
    param([Parameter(Mandatory=$true)][string]$Path)
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($sidText in @('S-1-5-18','S-1-5-32-544')) {
        $sid = [Security.Principal.SecurityIdentifier]::new($sidText)
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit, ObjectInherit','None','Allow'))
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}

function Save-VMMachineCredential {
    param([Parameter(Mandatory=$true)][string]$Path,[Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential)
    Add-Type -AssemblyName System.Security
    $bytes = [Text.Encoding]::Unicode.GetBytes($Credential.GetNetworkCredential().Password)
    try {
        $encrypted = [Security.Cryptography.ProtectedData]::Protect($bytes,$null,[Security.Cryptography.DataProtectionScope]::LocalMachine)
        [ordered]@{ UserName=$Credential.UserName; Password=[Convert]::ToBase64String($encrypted) } |
            ConvertTo-Json | Set-Content -LiteralPath $Path -Encoding UTF8
    } finally { [Array]::Clear($bytes,0,$bytes.Length) }
}

function Read-VMMachineCredential {
    param([Parameter(Mandatory=$true)][string]$Path)
    Add-Type -AssemblyName System.Security
    $saved = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $bytes = [Security.Cryptography.ProtectedData]::Unprotect(
        [Convert]::FromBase64String($saved.Password), $null,
        [Security.Cryptography.DataProtectionScope]::LocalMachine)
    try {
        $secure = New-Object Security.SecureString
        foreach ($character in [Text.Encoding]::Unicode.GetString($bytes).ToCharArray()) { $secure.AppendChar($character) }
        $secure.MakeReadOnly()
        return [Management.Automation.PSCredential]::new([string]$saved.UserName, $secure)
    } finally { [Array]::Clear($bytes, 0, $bytes.Length) }
}
