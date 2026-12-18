#Requires -Version 5.1
# Resets a test VM to its checkpoint (default 'clean'): everything done in it
# since then is discarded, with a parked VM's saved state and, for a VM with
# VMS, VMS itself and the license file inside the VM. The checkpoint is kept.
# The VM is left as the checkpoint has it (Off for a copy of a template)
# unless -Start starts it and signs in on the console.
# -WhatIf shows what would be discarded and changes nothing.
# Run through Invoke-Elevated.ps1.
#   -Name <vm>
#   -CheckpointName <name>   default clean
#   -Start                   start it afterwards, sign in, arm parking
#   -NoSignIn                with -Start: do not sign in on the console
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [string]$CheckpointName='clean',
    [switch]$Start,
    [switch]$NoSignIn
)
$ErrorActionPreference='Stop'
$exitCode=1
try {
    . (Join-Path $PSScriptRoot 'VM-Use.ps1')
    $vm=Get-VMUseVM $Name
    $vm=Lock-VMUseTest $vm
    Assert-VMUseNetworkRestored $vm
    $keep=(Read-VMUseState $vm).Mode -eq 'Keep'
    $checkpoints=@(Get-VMSnapshot -VM $vm | Where-Object Name -EQ $CheckpointName)
    if ($checkpoints.Count -ne 1) { throw "Expected exactly one '$CheckpointName' checkpoint on '$Name'; found $($checkpoints.Count)." }
    $checkpoint=$checkpoints[0]
    $products=$null
    if ($vm.State -eq 'Running') {
        # Only a running VM can say what is installed; a parked one is not woken for it.
        try {
            $products=Invoke-VMGuestCommand -VMId $vm.Id -Credential (Get-VMUseCredential -VM $vm) -TimeoutSeconds 30 -Script {
                @('C:\Program Files\DVMS','C:\Program Files\Mirasys VMS' | Where-Object { Test-Path -LiteralPath $_ }) -join ', '
            }
        } catch { $products=$null }
    }
    # ForEach-Object <property name> returns nothing under -WhatIf, hence the script blocks.
    Write-Host "VM:         $($vm.Name) ($($vm.Id)), $($vm.State)$(if ($vm.State -eq 'Saved') { ' (parked; its saved state is discarded)' })"
    Write-Host ("Checkpoint: '{0}' of {1:yyyy-MM-dd HH:mm}; everything done in the VM since then is discarded" -f $checkpoint.Name,$checkpoint.CreationTime)
    if ($products) { Write-Host "Installed now, gone afterwards unless the checkpoint has it: $products" }
    if (Test-VMUseGpu $vm) { Write-Host "Share of the host's GPU: gone afterwards unless the checkpoint has it; Set-VMGpu.ps1 adds it again" }
    $storage=@(Get-VMHardDiskDrive -VM $vm | Where-Object { (Split-Path -Leaf $_.Path) -eq 'Storage.vhdx' } | ForEach-Object { $_.Path })
    if ($storage.Count -and $CheckpointName -eq 'clean') { Write-Host "Kept on the host: $($storage -join ', ') (detached by the restore; the VMS install scripts attach it again)" }
    if ($CheckpointName -ne 'clean') {
        Write-Warning 'All disks included in the checkpoint can roll back, including recording data. Export evidence first.'
        $check=Get-VMUseCheckpointInfo $vm | Where-Object Id -EQ $checkpoint.Id
        if (!$check.ChainVerified) { throw 'Checkpoint disk chain could not be verified.' }
    }
    Write-Host "Afterwards: $(if ($Start) { "started$(if (-not $NoSignIn) { ', signed in on the console' })" } else { 'as the checkpoint has it' }). $(if ($keep) { 'Keep-running request preserved.' } else { 'Parking armed if running.' })"

    if ($PSCmdlet.ShouldProcess($vm.Name,"Restore checkpoint '$($checkpoint.Name)'")) {
        try { $null=Unregister-VMUsePark -VM $vm } catch { Write-Warning "Pending parking could not be cancelled: $($_.Exception.Message)" }
        # A parked VM's saved state is discarded first, so the restore does not
        # have to deal with it.
        if ($vm.State -eq 'Saved') { Remove-VMSavedState -VM $vm }
        Restore-VMSnapshot -VMSnapshot $checkpoint -Confirm:$false
        # Hyper-V can report the state from before the restore for a moment.
        $until=(Get-Date).AddSeconds(60)
        do { $vm=Get-VM -Id $vm.Id; if ("$($vm.State)" -in 'Off','Running','Saved','Paused' -and $vm.Status -match 'Operating normally') { break }; Start-Sleep -Seconds 2 } while ((Get-Date) -lt $until)
        $state="$($vm.State)"
        if ($vm.Status -notmatch 'Operating normally' -or $state -notin 'Off','Running','Saved','Paused') { throw 'Restored VM did not settle within 60 seconds.' }
        if ($Start) {
            $vm=Start-VMUseVM -VM $vm -NoPark:$keep
            $state='Running'
            if (-not $NoSignIn) {
                try { $state+=", signed in as $(Connect-VMUseConsole -VM $vm -Credential (Get-VMUseCredential -VM $vm))" }
                catch { $state+=", NOT signed in: $($_.Exception.Message)" }
            }
        }
        if ($vm.State -in 'Running','Paused' -and !$keep) {
            $state+=", parks at $((Register-VMUsePark -VM $vm).ToString('HH:mm')) unless used"
        }
        Write-Host "VM RESET: '$Name' is back at checkpoint '$($checkpoint.Name)'. State: $state."
    } else { Write-Host 'Nothing was changed (-WhatIf).' }
    $exitCode=0
} catch { Write-Host "RESET FAILED: $($_.Exception.Message)" }
exit $exitCode
