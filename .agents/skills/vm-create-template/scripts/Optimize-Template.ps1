#Requires -Version 5.1
# Makes a template's disk files smaller without changing what is on them.
# Space that Windows frees inside a disk stays in the disk file, and each
# nightly update merges into it, so the file only grows. This puts the template
# back to its checkpoint, merges the checkpoint into the disk, compacts the
# disk and takes the checkpoint again under the same name. Copies made
# afterwards are smaller and quicker to make.
#
# The template must be Off and no update or copy may run on it. Changes made
# after the checkpoint (an update run that did not finish leaves them) are
# refused; -DiscardChanges throws them away. A copy of each disk is kept beside
# it until the new checkpoint is verified. -WhatIf shows the disks and what
# would be done, and changes nothing.
# Run through vm-use\scripts\Invoke-Elevated.ps1.
#
# Exit codes: 0 compacted (or -WhatIf printed), 1 not compacted.
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory=$true)][string]$VMName,
    [switch]$DiscardChanges
)
$ErrorActionPreference='Stop'
$exitCode=1
$vmMutex=$null
$backups=@()
$merged=$false
try {
    # Loading the Hyper-V module under -WhatIf prints a "What if" line for
    # each alias it defines; load it first without.
    $whatIf=$WhatIfPreference; $WhatIfPreference=$false
    Import-Module Hyper-V -ErrorAction Stop
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    $WhatIfPreference=$whatIf
    Assert-VMAdministrator

    $template=@(Get-VMUseTemplates | Where-Object { $_.Name -eq $VMName })
    if ($template.Count -ne 1) { throw "'$VMName' is not a template: no VM with ""Template"" in its name or registered for nightly updates has this name." }
    $template=$template[0]
    $checkpointName=$template.Checkpoint
    $vm=Get-VMUseVM $VMName
    $vmMutex=Enter-VMUpdateMutex -VMId $vm.Id
    $task=Get-ScheduledTask -TaskName ('HyperVNightlyUpdate-'+([guid]$vm.Id).ToString('D')) -ErrorAction SilentlyContinue
    if ($task -and $task.State -eq 'Running') { throw 'Its nightly update is running. Wait for it to finish.' }
    $vm=Get-VM -Id $vm.Id
    if ($vm.State -ne 'Off') { throw "It is $($vm.State); a template is compacted only when it is Off." }
    $snapshots=@(Get-VMSnapshot -VM $vm)
    if ($snapshots.Count -ne 1 -or $snapshots[0].Name -ne $checkpointName) {
        throw "It needs exactly one checkpoint, '$checkpointName'; it has: $((@($snapshots | ForEach-Object { $_.Name }) -join ', '))."
    }
    $snapshot=$snapshots[0]

    # Each disk is a differencing disk on top of the checkpoint's disk.
    function Get-TemplateDisks($Machine) {
        foreach ($drive in @(Get-VMHardDiskDrive -VM $Machine)) {
            $top=Get-VHD -Path $drive.Path
            if (-not $top.ParentPath) { throw "Disk $($drive.Path) is not on top of the checkpoint." }
            $base=Get-VHD -Path $top.ParentPath
            if ($base.ParentPath) { throw "Disk $($base.Path) has a parent of its own; only one checkpoint level is handled." }
            if ([string]$base.VhdType -ne 'Dynamic') { throw "Disk $($base.Path) is $($base.VhdType); only dynamic disks get smaller." }
            [pscustomobject]@{
                ControllerType=$drive.ControllerType; ControllerNumber=$drive.ControllerNumber; ControllerLocation=$drive.ControllerLocation
                Top=$top.Path; TopBytes=[long]$top.FileSize; Base=$base.Path; BaseBytes=[long]$base.FileSize
            }
        }
    }
    # Right after a restore or a checkpoint Hyper-V can still report the old
    # disk paths for some seconds: read again until they make sense.
    function Read-TemplateDisks([guid]$VMId) {
        $deadline=(Get-Date).AddSeconds(90)
        while ($true) {
            try { return @(Get-TemplateDisks (Get-VM -Id $VMId)) }
            catch { if ((Get-Date) -ge $deadline) { throw }; Start-Sleep -Seconds 3 }
        }
    }
    $disks=@(Get-TemplateDisks $vm)
    if (-not $disks.Count) { throw 'It has no disks.' }
    $before=Get-VMUseDiskBytes $vm
    # A new, unchanged differencing disk is a few megabytes.
    $changes=[long](($disks | Measure-Object TopBytes -Sum).Sum)
    $changed=$changes -gt 32MB
    $backupBytes=[long](($disks | Measure-Object BaseBytes -Sum).Sum)
    $root=[IO.Path]::GetPathRoot($disks[0].Base)
    $free=(New-Object IO.DriveInfo $root).AvailableFreeSpace

    Write-Host "Template:    $VMName ($($vm.Id)), $($vm.State)"
    Write-Host "Checkpoint:  $checkpointName, taken $($snapshot.CreationTime)"
    foreach ($disk in $disks) {
        Write-Host ("Disk:        {0} ({1:N1} GB)" -f $disk.Base,($disk.BaseBytes/1GB))
        Write-Host ("  changes after the checkpoint: {0} ({1:N2} GB)" -f $disk.Top,($disk.TopBytes/1GB))
    }
    Write-Host ("Disk files:  {0:N1} GB; {1:N0} GB free on {2}, the copies kept while compacting need {3:N1} GB" -f ($before/1GB),($free/1GB),$root,($backupBytes/1GB))
    if ($changed -and -not $DiscardChanges) {
        throw ("It has {0:N1} GB of changes after its checkpoint, for example from an update run that did not finish. Pass -DiscardChanges to throw them away; the next nightly update installs again what they held." -f ($changes/1GB))
    }
    if ($free -lt $backupBytes+2GB) { throw ("{0} has {1:N0} GB free; the copies of the disks kept while compacting need {2:N0} GB." -f $root,($free/1GB),(($backupBytes+2GB)/1GB)) }
    if ($changed) { Write-Host ("Discarded:   {0:N1} GB of changes after the checkpoint (-DiscardChanges)" -f ($changes/1GB)) }

    if ($PSCmdlet.ShouldProcess($VMName,"Compact its disks and take checkpoint '$checkpointName' again")) {
        # 1. Back to the checkpoint, so exactly its content is kept.
        Restore-VMSnapshot -VMSnapshot $snapshot -Confirm:$false
        $vm=Get-VM -Id $vm.Id
        $disks=@(Read-TemplateDisks $vm.Id)
        # 2. A copy of each disk, in case compacting fails.
        foreach ($disk in $disks) {
            $copy=$disk.Base+'.before-compact'
            if (Test-Path -LiteralPath $copy) { throw "A copy from an earlier compaction is still there: $copy. Check the template and remove it first." }
            Write-Host "Copying $($disk.Base) to $copy..."
            Copy-Item -LiteralPath $disk.Base -Destination $copy
            $backups+=$copy
        }
        # 3. Merge the checkpoint into the disks; Hyper-V merges in the background.
        $merged=$true
        Remove-VMSnapshot -VMSnapshot $snapshot -Confirm:$false
        $deadline=(Get-Date).AddMinutes(30)
        while ($true) {
            $pending=@(foreach ($disk in $disks) {
                $now=@(Get-VMHardDiskDrive -VM $vm | Where-Object { $_.ControllerType -eq $disk.ControllerType -and $_.ControllerNumber -eq $disk.ControllerNumber -and $_.ControllerLocation -eq $disk.ControllerLocation })
                if ($now.Count -ne 1 -or $now[0].Path -ne $disk.Base -or (Test-Path -LiteralPath $disk.Top)) { $disk }
            })
            if (-not $pending.Count) { break }
            if ((Get-Date) -ge $deadline) { throw "The checkpoint was removed, but its merge into $($pending[0].Base) did not finish within 30 minutes." }
            Start-Sleep -Seconds 5
        }
        # 4. Compact: a disk mounted read-only lets Hyper-V find the unused blocks.
        # One pass does not free everything (a second one freed 6 GB more of a
        # 34 GB disk): repeat while a pass frees at least 256 MB.
        foreach ($disk in $disks) {
            Write-Host "Compacting $($disk.Base)..."
            for ($pass=1; $pass -le 5; $pass++) {
                $was=[long](Get-VHD -Path $disk.Base).FileSize
                $mounted=$false
                try {
                    Mount-VHD -Path $disk.Base -ReadOnly -NoDriveLetter
                    $mounted=$true
                    Optimize-VHD -Path $disk.Base -Mode Full
                } finally { if ($mounted) { Dismount-VHD -Path $disk.Base } }
                $now=[long](Get-VHD -Path $disk.Base).FileSize
                Write-Host ("  pass {0}: {1:N1} GB -> {2:N1} GB" -f $pass,($was/1GB),($now/1GB))
                if ($was-$now -lt 256MB) { break }
            }
            if (-not (Test-VHD -Path $disk.Base)) { throw "Disk $($disk.Base) failed validation after compacting." }
        }
        # 5. The checkpoint again, under the same name.
        Checkpoint-VM -VM $vm -SnapshotName $checkpointName
        $vm=Get-VM -Id $vm.Id
        $snapshots=@(Get-VMSnapshot -VM $vm)
        if ($snapshots.Count -ne 1 -or $snapshots[0].Name -ne $checkpointName) { throw "Checkpoint '$checkpointName' could not be verified after compacting." }
        $null=@(Read-TemplateDisks $vm.Id)
        foreach ($copy in $backups) { Remove-Item -LiteralPath $copy -Force }
        $backups=@()
        $after=Get-VMUseDiskBytes $vm
        Write-Host ("TEMPLATE COMPACTED: {0}, disk files {1:N1} GB -> {2:N1} GB, checkpoint '{3}' taken again." -f $VMName,($before/1GB),($after/1GB),$checkpointName)
    } else { Write-Host 'Nothing was changed (-WhatIf).' }
    $exitCode=0
} catch {
    Write-Host "TEMPLATE NOT COMPACTED: $($_.Exception.Message)"
    if ($merged) { Write-Host "  Its checkpoint was already merged into the disks: check the template before copying it (Show-VMs.ps1)." }
    foreach ($copy in $backups) { Write-Host "  A copy of the disk as it was before compacting is kept: $copy" }
} finally {
    if ($vmMutex) { Exit-VMUpdateMutex $vmMutex }
}
exit $exitCode
