#Requires -Version 5.1
# Stops a VM being a maintained template: removes its nightly task and its
# state folder with the saved account and logs. The VM, its checkpoints and
# the entries of the user's secrets file are kept. -WhatIf shows what would be
# removed and changes nothing.
# Run through vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding(SupportsShouldProcess=$true)]
param([Parameter(Mandatory=$true)][string]$VMName)
$ErrorActionPreference = 'Stop'
$lock = $null
$vmMutex = $null
$exitCode = 1
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    Assert-VMAdministrator
    $registration = Get-VMUpdateRegistration -VMName $VMName -BaseDirectory $VMTemplateBase -InstalledOnly
    if (-not $registration) {
        Write-Host "No template registration was found for '$VMName'."
        exit 0
    }
    $root = $registration.Root
    $taskName = $registration.TaskName
    $vmMutex = Enter-VMUpdateMutex -VMId $registration.VM.Id
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task -and $task.State -eq 'Running') {
        throw 'Maintenance is running. Wait for it to finish before unregistering; the update will not be interrupted.'
    }
    Assert-VMUpdateRemovalPath -Root $root -VMId $registration.VM.Id -BaseDirectory $VMTemplateBase
    # Verify task ownership before deleting a task merely sharing our name.
    if ($task) {
        $expected = @('Update-VM.ps1','Nightly-Update.ps1') | ForEach-Object { '"' + (Join-Path $registration.ScriptDirectory $_) + '"' }
        if (@($task.Actions | Where-Object {
            $arguments = [string]$_.Arguments
            @($expected | Where-Object { $arguments.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count
        }).Count -ne 1) { throw 'The scheduled task does not reference this registration; refusing removal.' }
    }
    Write-Host "Template:   $VMName ($($registration.VM.Id))"
    Write-Host "Task:       $(if ($task) { $taskName } else { 'none' })"
    Write-Host "State:      $root"
    if ($PSCmdlet.ShouldProcess("$VMName ($($registration.VM.Id))",'Remove its nightly update task, saved account and logs')) {
        if (Test-Path -LiteralPath $root) {
            # The same lock is used by maintenance runs.
            $lock = [IO.File]::Open((Join-Path $root 'run.lock'),'OpenOrCreate','ReadWrite','None')
        }
        if ($task) {
            Disable-ScheduledTask -TaskName $taskName | Out-Null
            # Do not race a run which started after the first state check.
            if ((Get-ScheduledTask -TaskName $taskName).State -eq 'Running') {
                Enable-ScheduledTask -TaskName $taskName | Out-Null
                throw 'Maintenance started during removal. Wait for it to finish and retry.'
            }
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        }
        if ($lock) { $lock.Dispose(); $lock=$null }
        if (Test-Path -LiteralPath $root) {
            # Recheck the resolved target immediately before recursive removal.
            Assert-VMUpdateRemovalPath -Root $root -VMId $registration.VM.Id -BaseDirectory $VMTemplateBase
            Remove-Item -LiteralPath ([IO.Path]::GetFullPath($root)) -Recurse -Force
        }
        Write-Host "Unregistered '$VMName'. The VM and its checkpoints were kept; no VM was started or stopped."
    } else { Write-Host 'Nothing was removed (-WhatIf).' }
    $exitCode = 0
} catch {
    Write-Host "TEMPLATE NOT UNREGISTERED: $($_.Exception.Message)"
    $exitCode = 1
} finally {
    try { if ($lock) { $lock.Dispose() } }
    finally { if ($vmMutex) { Exit-VMUpdateMutex $vmMutex } }
}
exit $exitCode
