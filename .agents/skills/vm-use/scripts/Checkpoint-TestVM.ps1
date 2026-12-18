#Requires -Version 5.1
# List by default. Creation never removes or replaces a checkpoint.
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory)][string]$Name,
    [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9_.-]{0,79}\z')][string]$Create
)
$ErrorActionPreference='Stop'
try {
    . (Join-Path $PSScriptRoot 'VM-Use.ps1')
    $vm=Lock-VMUseTest (Get-VMUseVM $Name)
    if ($Create) {
        Assert-VMUseNetworkRestored $vm
        if ($Create -eq 'clean' -or @(Get-VMSnapshot -VM $vm | Where-Object Name -EQ $Create).Count) {
            throw 'Reserved or existing checkpoint name. Choose a new name.'
        }
        if ($vm.State -notin 'Off','Running') { throw 'Checkpoint a stopped or running VM.' }
        if (Get-VMGpuPartitionAdapter -VM $vm -ErrorAction Stop) { throw 'Remove the GPU before creating a checkpoint.' }
        $drives=@(Get-VMHardDiskDrive -VM $vm)
        if (!$drives.Count) { throw 'No virtual disks found.' }
        foreach ($disk in $drives) {
            if (!$disk.Path -or $disk.SupportPersistentReservations -or $disk.Path -match '\.vhds$|\\Install media\.vhdx$') {
                throw 'Unsupported disk or installer media attached.'
            }
            $root=[IO.Path]::GetPathRoot($disk.Path)
            if ((Get-VMUseFreeBytes $root) -lt 5GB) { throw "Low disk space on $root." }
        }
        $snapshotRoot=[IO.Path]::GetPathRoot($vm.SnapshotFileLocation)
        if ((Get-VMUseFreeBytes $snapshotRoot) -lt ($vm.MemoryAssigned+5GB)) {
            throw 'Insufficient checkpoint space for assigned memory plus 5 GB.'
        }
        Write-Warning 'Restoring this checkpoint can roll back all included disks, including recordings.'
        if ($PSCmdlet.ShouldProcess($vm.Name,"Create checkpoint '$Create'")) {
            Checkpoint-VM -VM $vm -SnapshotName $Create -ErrorAction Stop
            if (@(Get-VMSnapshot -VM $vm | Where-Object Name -EQ $Create).Count -ne 1) {
                throw 'Checkpoint creation could not be verified.'
            }
            Write-Host "CHECKPOINT CREATED: $Create"
        }
    }
    $list=@(Get-VMUseCheckpointInfo $vm)
    foreach ($item in $list) {
        Write-Host ("{0}  {1:yyyy-MM-dd HH:mm}  referenced disk files {2} GB  disk chain verified: {3}" -f $item.Name,$item.Created,$item.DiskGB,$item.ChainVerified)
    }
    Write-Host "CHECKPOINTS: $($list.Count)"
    exit 0
} catch { Write-Host "CHECKPOINT FAILED: $($_.Exception.Message)"; exit 1 }
