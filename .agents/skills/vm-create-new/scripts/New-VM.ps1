#Requires -Version 5.1
#Requires -PSEdition Desktop
# Creates a Hyper-V VM with a fresh Windows from an ISO of the "OS images"
# folder: applies the chosen edition to a new disk, starts it with an answer
# file that creates the administrator account and skips the first-run
# questions, installs every offered Windows update and leaves the VM Off with
# a checkpoint.
#
#   -Name <vm>                 name of the new VM
#   -OS 'Windows Server 2022'  the OS in words; the ISO is found by them
#   -Image <iso>               or the ISO itself: a full path, or a path below
#                              the OS images folder
#   -Edition 'Datacenter'      default: Standard (Desktop Experience) on
#                              servers, Pro on client Windows; 'core' in the
#                              words picks a server without the desktop
#   -Folder <path>             the VM gets <Folder>\<Name>; default: the
#                              "VM folder" setting
#   -ComputerName <name>       default: made from -Name
#   -SecretName vm-default     secrets entry with the administrator to create
#   -CheckpointName clean
#   -NoUpdates                 skip Windows Update; only the checkpoint
#   -Plan                      show the image, edition and VM and change nothing
#
# Hardware comes from the settings file (VM processors, VM memory GB,
# VM disk GB, VM switch) unless given here. Windows 10 / Server 2016 or later
# only: older Windows has no PowerShell Direct. Windows is not activated.
# Run through vm-use\scripts\Invoke-Elevated.ps1. Exit codes: 0 done, 1 failed,
# 3 the account is not saved yet (vm-secrets).
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [string]$OS,
    [string]$Image,
    [string]$Edition,
    [string]$Folder,
    [string]$ComputerName,
    [string]$SecretName = 'vm-default',
    [string]$CheckpointName = 'clean',
    [ValidateRange(0,64)][int]$Processors = 0,
    [ValidateRange(0,512)][int]$MemoryGB = 0,
    [ValidateRange(0,4096)][int]$DiskGB = 0,
    [string]$SwitchName,
    [string]$Language = 'en-US',
    [string]$TimeZone,
    [int]$SetupTimeoutMinutes = 60,
    [switch]$NoUpdates,
    [switch]$Plan
)
$ErrorActionPreference='Stop'
$exitCode=1
$isoMounted=$null; $vhdMounted=$null; $vm=$null; $createdFolder=$null
$letters=New-Object 'System.Collections.Generic.List[object]'
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    . (Join-Path $PSScriptRoot 'OS-Image.ps1')
    Assert-VMAdministrator
    if (-not $OS -and -not $Image) { throw 'Name the operating system with -OS, for example -OS "Windows Server 2022", or give the ISO with -Image.' }
    if ($Name -notmatch '^[^\\/:*?"<>|]{1,80}$' -or $Name.Trim() -ne $Name) { throw "'$Name' cannot be a VM name: it becomes a folder name too." }
    if (@(Get-VM | Where-Object Name -EQ $Name).Count) { throw "A VM named '$Name' already exists." }
    if (-not $Folder) { $Folder=Get-VMSetting 'VM folder' }
    $vmFolder=Join-Path $Folder $Name
    if ((Test-Path -LiteralPath $vmFolder) -and @(Get-ChildItem -LiteralPath $vmFolder -Force).Count) { throw "The folder $vmFolder already exists and is not empty." }
    if (-not $ComputerName) { $ComputerName=ConvertTo-GuestComputerName $Name }
    if (-not (Test-GuestComputerName $ComputerName)) { throw "'$ComputerName' is not a valid Windows computer name (1-15 letters, digits or hyphens, not digits only). Pass -ComputerName." }
    if (-not $Processors) { $Processors=[int](Get-VMSetting 'VM processors') }
    if (-not $MemoryGB) { $MemoryGB=[int](Get-VMSetting 'VM memory GB') }
    if (-not $DiskGB) { $DiskGB=[int](Get-VMSetting 'VM disk GB') }
    if (-not $SwitchName) { $SwitchName=Get-VMSetting 'VM switch' }
    if (-not @(Get-VMSwitch | Where-Object Name -EQ $SwitchName).Count) { throw "There is no virtual switch named '$SwitchName' (setting ""VM switch""). The host has: $((Get-VMSwitch | ForEach-Object Name) -join ', ')." }
    if (-not $TimeZone) { $TimeZone=(Get-TimeZone).Id }

    # ---- The image and the edition -------------------------------------------
    if ($Image) {
        if (-not (Test-Path -LiteralPath $Image -PathType Leaf)) { $Image=Join-Path (Get-VMSetting 'OS images') $Image }
        if (-not (Test-Path -LiteralPath $Image -PathType Leaf)) { throw "ISO not found: $Image" }
        $isoSource=(Get-Item -LiteralPath $Image).FullName
    } else { $isoSource=(Select-VMOSImage -OS $OS).Path }
    $isoPath=Save-VMOSImage -Path $isoSource -NoCopy:$Plan
    $isoMounted=Mount-DiskImage -ImagePath $isoPath -StorageType ISO -Access ReadOnly -PassThru
    $isoLetter=($isoMounted | Get-Volume).DriveLetter
    if (-not $isoLetter) { throw "The image was mounted but got no drive letter: $isoPath" }
    $wim=@('install.wim','install.esd') | ForEach-Object { "${isoLetter}:\sources\$_" } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $wim) { throw "$isoSource has no sources\install.wim or install.esd, so it is not a Windows installation image. Linux and other systems are not supported." }
    $editions=@(Get-WindowsImage -ImagePath $wim)
    $chosen=Select-VMOSEdition -Editions $editions -Edition $Edition
    $details=Get-WindowsImage -ImagePath $wim -Index $chosen.ImageIndex
    $version=[version]$details.Version
    if ($version.Major -lt 10) { throw "$($details.ImageName) is Windows version $($details.Version). Only Windows 10 / Server 2016 or later can be created: older Windows has no PowerShell Direct, which every script here uses." }
    if ($details.Architecture -ne 9) { throw "$($details.ImageName) is not a 64-bit (x64) image." }
    $server=[string]$details.InstallationType -like 'Server*'
    # Windows 11 expects a TPM.
    $tpm=(-not $server) -and $version.Build -ge 22000

    $credential=Get-VMSecret -Name $SecretName
    $user=if ($credential) { ($credential.UserName -split '\\')[-1] } else { $null }
    $free=(New-Object IO.DriveInfo ([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Folder)))).AvailableFreeSpace
    $neededBytes=[long]$details.ImageSize+$(if ($NoUpdates) { 6GB } else { 20GB })

    Write-Host $(if ($Plan) { 'PLAN (nothing is created):' } else { 'Creating:' })
    Write-Host "  VM:            $Name"
    Write-Host "  Image:         $isoSource"
    Write-Host ("  Edition:       {0} (version {1}, {2:N1} GB applied)" -f $details.ImageName,$details.Version,($details.ImageSize/1GB))
    if ($editions.Count -gt 1) { Write-Host "  Other editions: $(($editions | Where-Object ImageIndex -NE $chosen.ImageIndex | ForEach-Object ImageName) -join '; ')" }
    Write-Host "  Computer name: $ComputerName"
    Write-Host ("  Folder:        {0} ({1:N0} GB free, about {2:N0} GB needed)" -f $vmFolder,($free/1GB),($neededBytes/1GB))
    Write-Host "  Hardware:      $Processors processors, $MemoryGB GB memory, $DiskGB GB disk (dynamic), switch '$SwitchName'$(if ($tpm) { ', TPM' })"
    Write-Host "  Administrator: $(if ($user) { "$user (secret '$SecretName')" } else { "secret '$SecretName' is NOT saved yet" })"
    Write-Host "  Afterwards:    $(if ($NoUpdates) { 'no Windows updates' } else { 'every offered Windows update installed' }), Off, checkpoint '$CheckpointName', not activated"
    if ($Plan) { exit 0 }
    Write-Host ''
    if (-not $credential) {
        Write-Host "NEEDS ACCOUNT: the secrets file has no entry '$SecretName'. Have the user save the administrator account new VMs get, with the vm-secrets skill: Set-VMSecret.ps1 -Name $SecretName. Do not ask for the password in chat. Then run this again."
        exit 3
    }
    if ($free -lt $neededBytes) { throw ("Drive {0} has {1:N1} GB free; about {2:N1} GB is needed." -f [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Folder)),($free/1GB),($neededBytes/1GB)) }
    if ($user -notmatch '^[^"/\\\[\]:;|=,+*?<>@]{1,20}$') { throw "The user name of secret '$SecretName' cannot be a local Windows account name." }
    # Windows Server refuses a local account whose password does not meet its
    # complexity rule, and first-run setup then stops at an error screen.
    $plain=$credential.GetNetworkCredential().Password
    $classes=@('[a-z]','[A-Z]','[0-9]','[^a-zA-Z0-9]' | Where-Object { $plain -cmatch $_ }).Count
    $weak=$plain.Length -lt 8 -or $classes -lt 3 -or ($user.Length -ge 3 -and $plain -like "*$user*")
    $plain=$null
    if ($weak) {
        $rule="The password of secret '$SecretName' does not meet the Windows Server rule (8 or more characters from three of: lower case, upper case, digits, symbols; not containing the user name)."
        if ($server) { throw "$rule Have the user save a stronger one with vm-secrets." } else { Write-Warning $rule }
    }

    # ---- The disk ------------------------------------------------------------
    if (-not (Test-Path -LiteralPath $vmFolder)) { $createdFolder=$vmFolder }
    $diskFolder=Join-Path $vmFolder 'Virtual Hard Disks'
    New-Item -ItemType Directory -Path $diskFolder -Force | Out-Null
    $vhd=Join-Path $diskFolder "$Name.vhdx"
    $null=New-VHD -Path $vhd -SizeBytes ([long]$DiskGB*1GB) -Dynamic
    $disk=Mount-VHD -Path $vhd -NoDriveLetter -Passthru | Get-Disk
    $vhdMounted=$vhd
    Initialize-Disk -Number $disk.Number -PartitionStyle GPT
    # Initialize-Disk makes the reserved partition itself on most hosts.
    if (-not @(Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue | Where-Object Type -EQ 'Reserved').Count) {
        $null=New-Partition -DiskNumber $disk.Number -Size 16MB -GptType '{e3c9e316-0b5c-4db8-817d-f92df00215ae}'
    }
    # The EFI system partition is formatted as an ordinary partition and gets
    # its type afterwards: Windows does not format a partition of that type.
    $efi=New-Partition -DiskNumber $disk.Number -Size 260MB -GptType '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'
    $null=Format-Volume -Partition $efi -FileSystem FAT32 -NewFileSystemLabel 'System' -Confirm:$false
    $windows=New-Partition -DiskNumber $disk.Number -UseMaximumSize -GptType '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'
    $null=Format-Volume -Partition $windows -FileSystem NTFS -NewFileSystemLabel 'Windows' -Confirm:$false
    foreach ($partition in @($efi,$windows)) {
        Add-PartitionAccessPath -DiskNumber $disk.Number -PartitionNumber $partition.PartitionNumber -AssignDriveLetter
        $letter=(Get-Partition -DiskNumber $disk.Number -PartitionNumber $partition.PartitionNumber).DriveLetter
        if (-not $letter -or $letter -eq [char]0) { throw 'The host has no free drive letter for the new disk.' }
        $letters.Add([pscustomobject]@{Disk=$disk.Number;Partition=$partition.PartitionNumber;Letter=[string]$letter})
    }
    $efiLetter=$letters[0].Letter; $windowsLetter=$letters[1].Letter

    Write-Host "Applying $($details.ImageName) to $vhd, please wait..."
    $null=Expand-WindowsImage -ImagePath $wim -Index $chosen.ImageIndex -ApplyPath "${windowsLetter}:\"
    $bcd=& "$env:SystemRoot\System32\bcdboot.exe" "${windowsLetter}:\Windows" /s "${efiLetter}:" /f UEFI 2>&1
    if ($LASTEXITCODE -ne 0) { throw "bcdboot failed with exit code ${LASTEXITCODE}: $($bcd -join ' ')" }
    $panther="${windowsLetter}:\Windows\Panther"
    New-Item -ItemType Directory -Path $panther -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $panther 'unattend.xml'),(New-VMUnattendXml -ComputerName $ComputerName -Credential $credential -Language $Language -TimeZone $TimeZone),(New-Object Text.UTF8Encoding($false)))
    foreach ($entry in $letters) { Remove-PartitionAccessPath -DiskNumber $entry.Disk -PartitionNumber $entry.Partition -AccessPath "$($entry.Letter):\" }
    $letters.Clear()
    Set-Partition -DiskNumber $disk.Number -PartitionNumber $efi.PartitionNumber -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
    Dismount-VHD -Path $vhd; $vhdMounted=$null
    Dismount-DiskImage -ImagePath $isoPath | Out-Null; $isoMounted=$null

    # ---- The VM --------------------------------------------------------------
    $vm=New-VM -Name $Name -Generation 2 -MemoryStartupBytes ([long]$MemoryGB*1GB) -VHDPath $vhd -Path $Folder -SwitchName $SwitchName
    Set-VMProcessor -VM $vm -Count $Processors
    Set-VMMemory -VM $vm -DynamicMemoryEnabled $true -MinimumBytes ([long][math]::Min(2,$MemoryGB)*1GB) -StartupBytes ([long]$MemoryGB*1GB) -MaximumBytes ([long]$MemoryGB*1GB)
    Set-VM -VM $vm -AutomaticCheckpointsEnabled $false -CheckpointType Standard -AutomaticStartAction Nothing -AutomaticStopAction ShutDown -Notes "Created from $(Split-Path -Leaf $isoSource), $($details.ImageName), on $(Get-Date -Format 'yyyy-MM-dd') by the vm-create-new skill."
    Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate MicrosoftWindows -FirstBootDevice (Get-VMHardDiskDrive -VM $vm)
    if ($tpm) {
        Set-VMKeyProtector -VM $vm -NewLocalKeyProtector
        Enable-VMTPM -VM $vm
    }
    $createdFolder=$null
    Write-Host "Starting '$Name' for Windows' first-run setup (usually 5-15 minutes)..."
    Start-VM -VM $vm
    $direct=[Management.Automation.PSCredential]::new($user,$credential.Password)
    $deadline=(Get-Date).AddMinutes($SetupTimeoutMinutes)
    $guest=Wait-VMGuest -VMId $vm.Id -Credential $direct -Deadline $deadline
    # The account answers before setup has finished its last steps.
    do {
        $pending=$true
        try {
            $pending=[bool](Invoke-VMGuestCommand -VMId $vm.Id -Credential $direct -Script {
                $setup=Get-ItemProperty 'HKLM:\SYSTEM\Setup'
                $setup.OOBEInProgress -ne 0 -or $setup.SystemSetupInProgress -ne 0 -or [bool](Get-Process -Name windeploy,oobe*,msoobe,FirstLogonAnim -ErrorAction SilentlyContinue)
            })
        } catch { Write-Verbose "Setup state not read: $($_.Exception.Message)" }
        if (-not $pending) { break }
        if ((Get-Date) -ge $deadline) { throw "Windows' first-run setup in '$Name' did not finish within $SetupTimeoutMinutes minutes. The VM was left running; look at its console." }
        Start-Sleep -Seconds 10
    } while ($true)
    $guest=Invoke-VMGuestCommand -VMId $vm.Id -Credential $direct -Arguments @($user) -TimeoutSeconds 120 -Script {
        param($User)
        $ErrorActionPreference='Stop'
        # The answer file has done its work; Windows keeps copies of it.
        foreach ($file in @('Panther\unattend.xml','Panther\unattend-original.xml','System32\Sysprep\unattend.xml','System32\Sysprep\Panther\unattend.xml')) {
            Remove-Item -LiteralPath (Join-Path $env:SystemRoot $file) -Force -ErrorAction SilentlyContinue
        }
        Set-LocalUser -Name $User -PasswordNeverExpires $true
        # No privacy questions at a first sign-in, no Server Manager at each
        # sign-in and no "allow this PC to be discoverable" panel.
        $null=New-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE' -Force
        Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE' -Name DisablePrivacyExperience -Value 1 -Type DWord
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\ServerManager') { Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\ServerManager' -Name DoNotOpenServerManagerAtLogon -Value 1 -Type DWord }
        $null=New-Item -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Network\NewNetworkWindowOff' -Force
        $os=Get-CimInstance Win32_OperatingSystem
        [pscustomobject]@{Name=$env:COMPUTERNAME;Caption=$os.Caption;Version=$os.Version}
    }
    Write-Host "Windows is set up: $($guest.Caption) $($guest.Version), computer name $($guest.Name). Shutting it down..."
    Stop-VMUseGuest -VM $vm -Credential $direct

    # ---- Updates and the checkpoint ------------------------------------------
    $updates='not installed (-NoUpdates)'
    if ($NoUpdates) { Checkpoint-VM -VM $vm -SnapshotName $CheckpointName }
    else {
        # Update-VM.ps1 reads its target from a folder; its logs stay there.
        $root=Join-Path $vmFolder 'Setup'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        [ordered]@{ VMName=$vm.Name; VMId=$vm.Id.ToString(); Checkpoint=$CheckpointName } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $root 'config.json') -Encoding UTF8
        Write-Host 'Installing Windows updates (this can take one to three hours)...'
        $global:LASTEXITCODE=0
        & (Join-Path $PSScriptRoot 'Update-VM.ps1') -Root $root -VMCredential $direct
        $result=Get-Content -LiteralPath (Join-Path $root 'Logs\latest.json') -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0 -or -not $result -or $result.State -ne 'Succeeded') {
            throw "Windows is installed, but the update run did not succeed$(if ($result) { ": $($result.Message)" }). Logs: $root\Logs. The VM was kept, Off or as the run left it, without a new checkpoint."
        }
        $updates="installed; logs in $root\Logs"
    }
    $vm=Get-VM -Id $vm.Id
    if (@(Get-VMSnapshot -VM $vm | Where-Object Name -EQ $CheckpointName).Count -ne 1) { throw "The VM is ready, but it does not have exactly one checkpoint '$CheckpointName'." }
    Write-Host ''
    Write-Host "VM READY: $Name"
    Write-Host "  Windows:       $($guest.Caption) $($guest.Version), not activated"
    Write-Host "  Computer name: $($guest.Name)"
    Write-Host "  Administrator: $user (secret '$SecretName')"
    Write-Host "  Updates:       $updates"
    Write-Host "  Folder:        $vmFolder"
    Write-Host "  State:         $($vm.State), checkpoint '$CheckpointName'"
    $exitCode=0
} catch {
    Write-Host "VM NOT READY: $($_.Exception.Message)"
    if ($vm) { Write-Host "  The VM '$Name' exists and was left as it is for inspection ($((Get-VM -Id $vm.Id).State)). Delete it with vm-use\scripts\Remove-TestVM.ps1 when it is not needed." }
    $exitCode=1
} finally {
    foreach ($entry in $letters) { try { Remove-PartitionAccessPath -DiskNumber $entry.Disk -PartitionNumber $entry.Partition -AccessPath "$($entry.Letter):\" } catch { } }
    if ($vhdMounted) { try { Dismount-VHD -Path $vhdMounted } catch { } }
    if ($isoMounted) { try { Dismount-DiskImage -ImagePath $isoMounted.ImagePath | Out-Null } catch { } }
    # A half-built disk without a VM is of no use to anybody.
    if ($createdFolder -and -not $vm -and (Test-Path -LiteralPath $createdFolder)) { try { Remove-Item -LiteralPath $createdFolder -Recurse -Force } catch { } }
}
exit $exitCode
