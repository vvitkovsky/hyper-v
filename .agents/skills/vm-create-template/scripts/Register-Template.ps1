#Requires -Version 5.1
# Registers a VM as a template: saves its Windows administrator account for
# the nightly run and creates the scheduled task HyperVNightlyUpdate-<VM ID>,
# which runs as SYSTEM every day at -ScheduledTime. The task starts the VM,
# installs the offered Windows updates, shuts it down and refreshes its
# checkpoint (vm-create-new\scripts\Update-VM.ps1). Nothing is started now and
# the VM itself is not changed.
#
# Run it again to change the time, the checkpoint or the account, and to adopt
# a template whose task was registered from another folder: its time,
# checkpoint and saved account are taken over.
#
#   -VMName <vm>            the VM, by its exact name
#   -ScheduledTime 00:30    default: the current time of the task, else the
#                           "Nightly update time" setting
#   -CheckpointName clean   default: the current one, else clean
#   -SecretName <name>      entry of the secrets file with the VM's Windows
#                           administrator; default: the account already saved
#                           for the VM, else vm:<VM name>, else vm-default
#
# Run through vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$VMName,
    [string]$ScheduledTime,
    [string]$CheckpointName,
    [string]$SecretName
)
$ErrorActionPreference = 'Stop'
$vmMutex = $null
$stateLocks = New-Object 'System.Collections.Generic.List[System.IO.FileStream]'
$exitCode = 1
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    Assert-VMAdministrator
    $updateScript = Get-VMSkillScript vm-create-new Update-VM.ps1
    $registration = Get-VMUpdateRegistration -VMName $VMName -BaseDirectory $VMTemplateBase
    $taskName = $registration.TaskName
    $root = $registration.Root

    # What is registered now, here or by the task's previous folder.
    $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    $priorRoot = $null
    if ($existing) {
        $priorArguments = [string]$existing.Actions[0].Arguments
        $rootMatch = [regex]::Match($priorArguments,'(?i)(?:^|\s)-Root\s+"([^"]+)"')
        if ($rootMatch.Success) { $priorRoot=$rootMatch.Groups[1].Value }
        elseif ($existing.Actions[0].WorkingDirectory) { $priorRoot=[string]$existing.Actions[0].WorkingDirectory }
    }
    $currentConfig = $null
    foreach ($candidate in @($root,$priorRoot)) {
        if (-not $candidate) { continue }
        $path = Join-Path $candidate 'config.json'
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $saved = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        if ([guid]$saved.VMId -eq [guid]$registration.VM.Id) { $currentConfig=$saved; break }
    }
    if (-not $ScheduledTime) {
        if ($currentConfig -and [string]$currentConfig.Schedule -match '^(\d\d:\d\d)') { $ScheduledTime=$Matches[1] }
        else { $ScheduledTime=Get-VMSetting 'Nightly update time' }
    }
    if ($ScheduledTime -notmatch '^(?:[01][0-9]|2[0-3]):[0-5][0-9]$') { throw "'$ScheduledTime' is not a 24-hour HH:mm time, for example 00:00 or 02:30." }
    if (-not $CheckpointName) {
        $CheckpointName = if ($currentConfig -and $currentConfig.PSObject.Properties['Checkpoint'] -and $currentConfig.Checkpoint) { [string]$currentConfig.Checkpoint } else { 'clean' }
    }
    $sameTime = @(Get-VMUpdateInstallations -BaseDirectory $VMTemplateBase | Where-Object { $_.VMId -ne $registration.VM.Id -and $_.Time -eq $ScheduledTime } | ForEach-Object VMName)
    if ($sameTime.Count) { Write-Warning "$($sameTime -join ', ') is also updated at $ScheduledTime. The VMs will then run at the same time and need host memory together." }

    $vmMutex = Enter-VMUpdateMutex -VMId $registration.VM.Id
    # Re-read the registration while holding the per-VM lock.
    $registration = Get-VMUpdateRegistration -VMName $VMName -BaseDirectory $VMTemplateBase
    $vm = $registration.VM
    if ($vm.CheckpointType -eq 'Disabled') { throw "Checkpoints are disabled for '$VMName'; enable them first." }
    if (Test-VMUseGpu $vm) { throw "'$VMName' has a share of the host's GPU, and Hyper-V makes no checkpoint of such a VM, so the nightly update would fail. Take it away first: vm-use Set-VMGpu.ps1 with Remove." }
    if (@(Get-VMSnapshot -VM $vm | Where-Object Name -EQ $CheckpointName).Count -gt 1) { throw "More than one checkpoint is named '$CheckpointName'. Give them unique names first." }
    if ($existing -and $existing.State -eq 'Running') { throw 'Maintenance is running. Wait for it to finish before registering again.' }
    if ((Test-Path -LiteralPath $root) -and ((Get-Item -LiteralPath $root).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'The state folder is a reparse point.' }

    # File locks also stop a maintenance run of an older script version, which
    # may be starting right now. Lock before modifying any state.
    $lockedRoots = @()
    foreach ($candidate in @($priorRoot,$root)) {
        if (-not $candidate -or -not (Test-Path -LiteralPath $candidate)) { continue }
        $resolved = [IO.Path]::GetFullPath($candidate).TrimEnd('\')
        if ($resolved -in $lockedRoots) { continue }
        $stateLocks.Add([IO.File]::Open((Join-Path $resolved 'run.lock'),'OpenOrCreate','ReadWrite','None'))
        $lockedRoots += $resolved
    }

    # The account: named, else the one already saved for this VM, else from the secrets file.
    $guest = $null; $source = ''
    if ($SecretName) { $guest = Get-VMSecret -Name $SecretName -Required; $source = "secret '$SecretName'" }
    else {
        foreach ($candidate in @($root,$priorRoot)) {
            if (-not $candidate) { continue }
            $candidateConfig = Join-Path $candidate 'config.json'
            $candidateCredential = Join-Path $candidate 'guest-credential.json'
            if (-not ((Test-Path -LiteralPath $candidateConfig) -and (Test-Path -LiteralPath $candidateCredential))) { continue }
            if ([guid](Get-Content -LiteralPath $candidateConfig -Raw | ConvertFrom-Json).VMId -ne [guid]$vm.Id) { continue }
            $guest = Read-VMMachineCredential -Path $candidateCredential
            $source = "the account already saved for this VM in $candidate"
            # The user's scripts find it in the secrets file from now on.
            if (-not (Get-VMSecret -Name "vm:$VMName")) {
                Save-VMSecret -Name "vm:$VMName" -Credential $guest
                Write-Host "Saved that account in the secrets file as 'vm:$VMName'."
            }
            break
        }
        if (-not $guest) {
            foreach ($name in @("vm:$VMName",'vm-default')) {
                $guest = Get-VMSecret -Name $name
                if ($guest) { $source = "secret '$name'"; break }
            }
        }
        if (-not $guest) { throw "No Windows administrator account is saved for '$VMName'. Have the user save it with the vm-secrets skill: Set-VMSecret.ps1 -Name 'vm:$VMName' (or vm-default). Do not ask for the password in chat." }
    }

    New-Item -ItemType Directory -Path $root -Force | Out-Null
    # Machine encryption lets the SYSTEM task decrypt. The ACL limits the
    # folder to SYSTEM and administrators; no plain password is written.
    Set-VMAdminOnlyAcl -Path $root
    if ([IO.Path]::GetFullPath($root).TrimEnd('\') -notin $lockedRoots) {
        $stateLocks.Add([IO.File]::Open((Join-Path $root 'run.lock'),'OpenOrCreate','ReadWrite','None'))
    }
    $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($existing -and $existing.State -eq 'Running') { throw 'Maintenance started during registration. Wait for it to finish and run this again.' }
    Save-VMMachineCredential -Path (Join-Path $root 'guest-credential.json') -Credential $guest
    $scriptDirectory = Split-Path -Parent $updateScript
    [ordered]@{ VMName=$vm.Name; VMId=$vm.Id.ToString(); TaskName=$taskName; ScriptDirectory=$scriptDirectory; Checkpoint=$CheckpointName; Schedule="$ScheduledTime daily" } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $root 'config.json') -Encoding UTF8
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$updateScript`" -Root `"$root`"" -WorkingDirectory $scriptDirectory
    $trigger = New-ScheduledTaskTrigger -Daily -At $ScheduledTime
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    # Do not catch up in daytime after a missed night. Hardware/power policy
    # must support wake timers. StartWhenAvailable intentionally remains false.
    $settings = New-ScheduledTaskSettingsSet -WakeToRun -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 5)
    Register-ScheduledTask -TaskName $taskName -Description "Maintain '$VMName' daily at ${ScheduledTime}: install offered Windows updates including feature upgrades, drivers, and optional updates, reboot, clean superseded components with DISM ResetBase, shut down, then replace checkpoint '$CheckpointName'. Skip a VM already in use. Log failures and preserve the old checkpoint." -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    if ((Get-ScheduledTask -TaskName $taskName).State -eq 'Disabled') { throw 'The scheduled task was registered but is disabled.' }
    Write-Host ''
    Write-Host "TEMPLATE REGISTERED: $VMName"
    Write-Host "  Task:        $taskName, daily at $ScheduledTime host time"
    Write-Host "  Next run:    $((Get-ScheduledTaskInfo -TaskName $taskName).NextRunTime)"
    Write-Host "  Checkpoint:  $CheckpointName"
    Write-Host "  Account:     $($guest.UserName), from $source"
    Write-Host "  Script:      $updateScript (keep this checkout in place)"
    Write-Host "  State, logs: $root"
    if ($priorRoot -and [IO.Path]::GetFullPath($priorRoot).TrimEnd('\') -ne [IO.Path]::GetFullPath($root).TrimEnd('\')) {
        Write-Host "  Adopted from: $priorRoot (that folder is no longer used and was left in place)"
    }
    Write-Host '  No maintenance run was started and the VM was not touched. The account is checked at the first run.'
    $exitCode = 0
} catch {
    Write-Host "TEMPLATE NOT REGISTERED: $($_.Exception.Message)"
    $exitCode = 1
} finally {
    try { foreach ($stateLock in $stateLocks) { $stateLock.Dispose() } }
    finally { if ($vmMutex) { Exit-VMUpdateMutex $vmMutex } }
}
if ($exitCode -eq 0) {
    # The start-up path the nightly task takes, without starting the VM.
    Write-Host 'Checking that the update script starts with this registration:'
    $global:LASTEXITCODE = 0
    & $updateScript -Root $root -CheckOnly
    if ($LASTEXITCODE -ne 0) {
        Write-Host "TEMPLATE REGISTERED, BUT ITS UPDATE SCRIPT DOES NOT START (exit code $LASTEXITCODE). See $root\Logs."
        $exitCode = 1
    }
}
exit $exitCode
