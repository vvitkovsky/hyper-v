#Requires -Version 5.1
# The recorder stores video on D:. A test VM gets a dynamically expanding disk
# for it before VMS is installed: Storage.vhdx beside the VM's system disk,
# formatted as D: with the label Storage. Needs vm-use\scripts\VM-Use.ps1.

# Runs in the guest. With a volume labelled Storage it only makes sure the
# volume is D:; otherwise it formats the one empty disk of the given size.
$script:VMSStorageGuestSetup={
    param([long]$SizeBytes)
    $ErrorActionPreference='Stop'
    # A disk added to a running Windows can take a moment to appear, and some
    # Windows editions leave it offline or read-only.
    $deadline=(Get-Date).AddSeconds(120)
    do {
        Get-Disk | Where-Object IsOffline | ForEach-Object { try { Set-Disk -Number $_.Number -IsOffline $false } catch { } }
        $existing=Get-Volume | Where-Object FileSystemLabel -EQ 'Storage' | Select-Object -First 1
        $disks=@(Get-Disk | Where-Object { $_.PartitionStyle -eq 'RAW' -and $_.Size -eq $SizeBytes })
        if ($existing -or $disks.Count) { break }
        Start-Sleep -Seconds 2
    } while ((Get-Date) -lt $deadline)
    if ($existing -and $existing.DriveLetter -eq 'D') { return 'D:' }
    if (-not $existing -and $disks.Count -ne 1) { throw "Expected one empty $($SizeBytes/1GB) GB disk for D:, found $($disks.Count)." }
    # A DVD drive usually holds D:; give it the next free letter.
    $holder=Get-CimInstance Win32_Volume -Filter "DriveLetter='D:'"
    if ($holder) {
        if ($holder.DriveType -ne 5) { throw "D: is already used by $($holder.Name) ($($holder.Label)), not a DVD drive." }
        $used=@(Get-CimInstance Win32_Volume | Where-Object DriveLetter | ForEach-Object { $_.DriveLetter[0] })
        $free=[char[]](69..90) | Where-Object { $used -notcontains $_ } | Select-Object -First 1
        Set-CimInstance -InputObject $holder -Property @{DriveLetter=$(if ($free) { "${free}:" } else { $null })}
    }
    if ($existing) {
        $partition=$existing | Get-Partition
        Get-Disk -Number $partition.DiskNumber | Where-Object IsReadOnly | Set-Disk -IsReadOnly $false
        if ($partition.DriveLetter) { Set-Partition -DiskNumber $partition.DiskNumber -PartitionNumber $partition.PartitionNumber -NewDriveLetter D }
        else { Add-PartitionAccessPath -DiskNumber $partition.DiskNumber -PartitionNumber $partition.PartitionNumber -AccessPath 'D:\' }
        return 'D:'
    }
    $number=$disks[0].Number
    if ($disks[0].IsReadOnly) { Set-Disk -Number $number -IsReadOnly $false }
    Initialize-Disk -Number $number -PartitionStyle GPT
    $partition=New-Partition -DiskNumber $number -UseMaximumSize -DriveLetter D
    Format-Volume -Partition $partition -FileSystem NTFS -NewFileSystemLabel 'Storage' -Confirm:$false | Out-Null
    'D:'
}

function Initialize-VMSStorage {
    # Makes sure the running VM has its Storage disk as D:. Creates and
    # attaches Storage.vhdx when the VM has none; a disk left by an earlier
    # installation (for example after the 'clean' checkpoint was restored,
    # which detaches it) is attached again with what it holds.
    # Returns a line describing what was done.
    param([Parameter(Mandatory=$true)]$VM,[Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential,[Parameter(Mandatory=$true)][int]$SizeGB)
    $ready=Invoke-VMGuestCommand -VMId $VM.Id -Credential $Credential -Script {
        [bool](Get-Volume -DriveLetter D -ErrorAction SilentlyContinue | Where-Object FileSystemLabel -EQ 'Storage')
    }
    if ($ready) { return 'D: (Storage) was already there' }
    $system=@(Get-VMHardDiskDrive -VM $VM | Where-Object Path -Like '*.vhdx')[0]
    $folder=if ($system) { Split-Path -Parent $system.Path } else { Join-Path $VM.ConfigurationLocation 'Virtual Hard Disks' }
    $path=Join-Path $folder 'Storage.vhdx'
    $done="D: (Storage), $SizeGB GB, dynamically expanding: $path"
    if (Test-Path -LiteralPath $path) {
        $bytes=(Get-VHD -Path $path).Size
        $done="D: (Storage), the existing disk attached again: $path"
    } else { $bytes=(New-VHD -Path $path -SizeBytes ([long]$SizeGB*1GB) -Dynamic).Size }
    if (-not @(Get-VMHardDiskDrive -VM $VM | Where-Object Path -EQ $path).Count) { Add-VMHardDiskDrive -VM $VM -ControllerType SCSI -Path $path }
    $null=Invoke-VMGuestCommand -VMId $VM.Id -Credential $Credential -Script $script:VMSStorageGuestSetup -Arguments @($bytes) -TimeoutSeconds 600
    $done
}
