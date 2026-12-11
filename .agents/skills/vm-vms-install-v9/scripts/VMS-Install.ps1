#Requires -Version 5.1
# Steps the VMS v9 and v10 installation scripts share. Needs
# vm-use\scripts\VM-Use.ps1, VMS-Storage.ps1 and VMS-Media.ps1 loaded.

function Get-VMSTestVM {
    # The test VM to install into. Templates are refused: software is installed
    # in copies only.
    param([Parameter(Mandatory=$true)][string]$Name)
    $vm=Get-VMUseVM $Name
    if ($vm.Name -like '*Template*') { throw "'$Name' has ""Template"" in its name; VMS is installed in test VMs only." }
    if (@(Get-VMUpdateInstallations -BaseDirectory $VMTemplateBase | Where-Object VMId -EQ $vm.Id).Count) { throw "'$Name' is a registered template; VMS is installed in test VMs only." }
    $vm
}

function Wait-VMSGuestInstall {
    # Waits for a long-running PowerShell Direct job and returns its last output.
    param($Job,[datetime]$Started,[int]$TimeoutMinutes,[string]$Activity)
    try {
        $reported=$Started
        while (-not (Wait-Job -Job $Job -Timeout 30)) {
            if ((Get-Date) -ge $Started.AddMinutes($TimeoutMinutes)) { throw "$Activity did not finish within $TimeoutMinutes minutes. The VM was left running for inspection." }
            if ((Get-Date) -ge $reported.AddMinutes(5)) { $reported=Get-Date; Write-Host ("  still installing ({0:N0} min)..." -f ((Get-Date)-$Started).TotalMinutes) }
        }
        if ($Job.State -ne 'Completed') {
            $reason=$Job.ChildJobs[0].JobStateInfo.Reason
            throw "$Activity session ended in state $($Job.State): $reason"
        }
        Receive-Job -Job $Job -ErrorAction Stop | Select-Object -Last 1
    } finally { Remove-Job -Job $Job -Force -ErrorAction SilentlyContinue }
}

function Copy-VMSGuestLogs {
    param([Parameter(Mandatory=$true)]$VM,[Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential,[string]$GuestFolder,[string]$HostFolder)
    New-Item -ItemType Directory -Path $HostFolder -Force | Out-Null
    $session=New-PSSession -VMId $VM.Id -Credential $Credential
    try { Copy-Item -FromSession $session -Path (Join-Path $GuestFolder '*.log') -Destination $HostFolder -Force }
    catch { Write-Warning "Logs in $GuestFolder could not be copied: $($_.Exception.Message)" }
    finally { Remove-PSSession $session }
}

function Test-VMSGuestRestartPending {
    # The registry values every v10 setup checks before it starts (Bundle.wxs
    # RebootRequired and ComponentRebootPending): with either, it refuses with
    # 0x81F40001. Installations can leave one behind without returning 3010.
    param([Parameter(Mandatory=$true)]$VM,[Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential)
    [bool](Invoke-VMGuestCommand -VMId $VM.Id -Credential $Credential -Script {
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
    })
}

function Restart-VMSGuest {
    # Restarts Windows and returns the guest (Name, Boot) of the new boot.
    param([Parameter(Mandatory=$true)]$VM,[Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential)
    $before=Wait-VMGuest -VMId $VM.Id -Credential $Credential -Deadline (Get-Date).AddMinutes(5)
    try {
        Invoke-VMGuestCommand -VMId $VM.Id -Credential $Credential -Script { & "$env:SystemRoot\System32\shutdown.exe" /r /t 0 } | Out-Null
    } catch { Write-Verbose 'Restart command disconnected; waiting for a new boot.' }
    Wait-VMGuest -VMId $VM.Id -Credential $Credential -PreviousBoot $before.Boot -Deadline (Get-Date).AddMinutes(30)
}

function Reset-VMSMediaDisk {
    # Removes an install media disk a failed run left behind, so the next run
    # can build a new one.
    param([Parameter(Mandatory=$true)]$VM,[Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential,[Parameter(Mandatory=$true)][string]$Path,[Parameter(Mandatory=$true)][string]$GuestPath)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    Write-Host "Removing the install media disk left by an earlier run: $Path"
    try { Dismount-VMSMediaDisk -VM $VM -Credential $Credential -Path $Path -GuestPath $GuestPath }
    catch {
        Get-VMHardDiskDrive -VM $VM | Where-Object Path -EQ $Path | Remove-VMHardDiskDrive
        if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    }
}
