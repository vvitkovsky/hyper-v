#Requires -Version 5.1
# Saves an account under a name in the user's secrets file, or removes it.
# The user types the user name and password into the Windows credential
# dialog, which opens on the host's screen in a window of its own; the
# password never passes through the caller, a command line or a log.
#
#   -Name vm-default                 ask for the account and save it
#   -Name vm-default -UserName lab   the same, with the user name filled in
#   -Name vm-default -Remove         delete the entry
#
# Needs no administrator. Exit codes: 0 saved or removed, 1 failed,
# 2 the user closed the dialog without saving.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [string]$UserName,
    # One line shown in the dialog, saying what the account is for.
    [string]$Purpose,
    [switch]$Remove,
    # Internal: set for the window that shows the dialog.
    [switch]$InWindow
)
$ErrorActionPreference='Stop'
$exitCode=1
try {
    . (Join-Path $PSScriptRoot 'VM-Secrets.ps1')
    if (-not (Test-VMSecretName $Name)) { throw "'$Name' cannot be used as a secret name: use letters, digits, spaces and : . _ -" }
    if ($Remove) {
        if (Remove-VMSecretEntry -Name $Name) { Write-Host "Removed '$Name' from $(Get-VMSecretPath)." }
        else { Write-Host "There is no entry named '$Name'." }
        exit 0
    }
    if (-not $Purpose) {
        $Purpose=switch -Regex ($Name) {
            '^vm-default$'  { 'Windows administrator account for every VM the vm-* skills create'; break }
            '^vms-default$' { 'VMS application administrator used in test VMs (Spotter, System Manager)'; break }
            '^vm:(.+)$'     { "Windows administrator account inside the VM '$($Matches[1])'"; break }
            default         { "Account saved as '$Name'" }
        }
    }
    if (-not $InWindow) {
        # A window of its own: the caller's console is usually hidden or has
        # no keyboard, and the dialog needs the user's desktop.
        $clean={ param($Text) ($Text -replace '["\r\n]',' ').Trim() }
        $arguments="-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Name `"$Name`" -Purpose `"$(& $clean $Purpose)`" -InWindow"
        if ($UserName) { $arguments+=" -UserName `"$(& $clean $UserName)`"" }
        Write-Host "Waiting for the user to fill in the Windows credential dialog for '$Name' on the host's screen..."
        $process=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $arguments -Wait -PassThru
        if ($process.ExitCode -eq 0) {
            $saved=Get-VMSecretList | Where-Object Name -EQ $Name
            Write-Host "Saved '$Name' (user $($saved.UserName)) in $(Get-VMSecretPath), encrypted for Windows user $([Environment]::UserName)."
        } elseif ($process.ExitCode -eq 2) { Write-Host "NOT SAVED: the dialog for '$Name' was closed without an account." }
        else { Write-Host "NOT SAVED: saving '$Name' failed in the dialog window (exit code $($process.ExitCode))." }
        exit $process.ExitCode
    }
    $Host.UI.RawUI.WindowTitle="VM secrets: $Name"
    Write-Host "Saving the account '$Name'."
    Write-Host $Purpose
    Write-Host 'Fill in the dialog that has opened. This window closes by itself.'
    $credential=$Host.UI.PromptForCredential("VM secrets: $Name",$Purpose,$UserName,'')
    if (-not $credential -or $credential.Password.Length -eq 0 -or [string]::IsNullOrWhiteSpace($credential.UserName)) { exit 2 }
    # The dialog prefixes a plain name with a backslash.
    $user=$credential.UserName.TrimStart('\')
    Save-VMSecret -Name $Name -Credential ([Management.Automation.PSCredential]::new($user,$credential.Password))
    $exitCode=0
} catch {
    Write-Host "SECRET NOT SAVED: $($_.Exception.Message)"
    if ($InWindow) { Start-Sleep -Seconds 8 }
}
exit $exitCode
