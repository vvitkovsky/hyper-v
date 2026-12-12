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
# A relative folder would be taken from the elevated process's working folder,
# which is C:\Windows\System32.
if ($Folder -notmatch '^(?:[A-Za-z]:[\\/]|\\\\[^\\/])') { throw "The folder must be a full path, for example C:\VMs: '$Folder'." }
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
    # Boot files. bcdboot is the tool for it, always with /s naming the new
    # disk's EFI partition. It can fail on a newer host: with Secure Boot and
    # Microsoft's 2023 certificate it wants the boot files signed with that
    # certificate (Windows\Boot\EFI_EX), which an image from before 2024 does
    # not have ("Failure when attempting to copy boot files"); /offline skips
    # that. On a Windows 11 26300 host every bcdboot then still failed at
    # creating the boot store ("Failed to create a new system store",
    # c0000035). When no bcdboot works the store is made here instead.
    $runTool={ param($Tool,$Arguments) $ErrorActionPreference='Continue'; $text=@(& $Tool @Arguments 2>&1 | ForEach-Object { if ($_ -is [Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } }); [pscustomobject]@{Code=$LASTEXITCODE;Text=(($text -join ' ').Trim())} }
    $efiRoot="${efiLetter}:\EFI"
    $bootFolder="$efiRoot\Microsoft\Boot"
    $store="$bootFolder\BCD"
    $booted=$false; $bootErrors=@()
    $bootArguments=@("${windowsLetter}:\Windows",'/s',"${efiLetter}:",'/f','UEFI')
    foreach ($attempt in @(
        @{Tool="$env:SystemRoot\System32\bcdboot.exe";Arguments=$bootArguments},
        @{Tool="$env:SystemRoot\System32\bcdboot.exe";Arguments=$bootArguments+'/offline'},
        @{Tool="${windowsLetter}:\Windows\System32\bcdboot.exe";Arguments=$bootArguments})) {
        if (-not (Test-Path -LiteralPath $attempt.Tool -PathType Leaf)) { continue }
        if (Test-Path -LiteralPath $efiRoot) { Remove-Item -LiteralPath $efiRoot -Recurse -Force }
        $boot=& $runTool $attempt.Tool $attempt.Arguments
        if ($boot.Code -eq 0 -and (Test-Path -LiteralPath "$bootFolder\bootmgfw.efi") -and (Test-Path -LiteralPath $store)) { $booted=$true; Write-Host "Boot files written by $($attempt.Tool)$(if ($attempt.Arguments -contains '/offline') { ' /offline' })."; break }
        $bootErrors+="$($attempt.Tool)$(if ($attempt.Arguments -contains '/offline') { ' /offline' }): exit $($boot.Code), $($boot.Text)"
    }
    if (-not $booted) {
        Write-Host "bcdboot could not write the boot files ($($bootErrors -join ' | ')). Copying the image's boot files and creating the boot store here."
        $source="${windowsLetter}:\Windows\Boot"
        if (-not (Test-Path -LiteralPath "$source\EFI\bootmgfw.efi")) { throw "The image has no Windows\Boot\EFI\bootmgfw.efi, so it cannot be made bootable here." }
        if (Test-Path -LiteralPath $efiRoot) { Remove-Item -LiteralPath $efiRoot -Recurse -Force }
        $null=New-Item -ItemType Directory -Path $bootFolder,"$efiRoot\Boot" -Force
        Copy-Item -Path "$source\EFI\*" -Destination $bootFolder -Recurse -Force
        foreach ($bootItem in 'Fonts','Resources') { if (Test-Path -LiteralPath "$source\$bootItem") { Copy-Item -LiteralPath "$source\$bootItem" -Destination $bootFolder -Recurse -Force } }
        # The firmware of a new VM has no boot entry yet and starts this file.
        $fallbackName=if ([int]$details.Architecture -eq 12) { 'bootaa64.efi' } else { 'bootx64.efi' }
        Copy-Item -LiteralPath "$source\EFI\bootmgfw.efi" -Destination "$efiRoot\Boot\$fallbackName" -Force

        # 1. The store and its two entries, with bcdedit (/store always names
        #    the new disk's file).
        $loader='{'+[guid]::NewGuid().ToString()+'}'
        $storeSteps=@(
            @('/createstore',$store),
            @('/store',$store,'/create','{bootmgr}','/d','Windows Boot Manager'),
            @('/store',$store,'/set','{bootmgr}','path','\EFI\Microsoft\Boot\bootmgfw.efi'),
            @('/store',$store,'/set','{bootmgr}','locale',$Language),
            @('/store',$store,'/set','{bootmgr}','timeout','30'),
            @('/store',$store,'/create',$loader,'/d',[string]$details.ImageName,'/application','osloader'),
            @('/store',$store,'/set',$loader,'path','\Windows\system32\winload.efi'),
            @('/store',$store,'/set',$loader,'systemroot','\Windows'),
            @('/store',$store,'/set',$loader,'locale',$Language),
            @('/store',$store,'/set',$loader,'nx',$(if ("$($details.InstallationType)" -like 'Server*') { 'OptOut' } else { 'OptIn' })),
            @('/store',$store,'/set',$loader,'bootmenupolicy','Standard'),
            @('/store',$store,'/set','{bootmgr}','default',$loader),
            @('/store',$store,'/set','{bootmgr}','displayorder',$loader)
        )
        foreach ($step in $storeSteps) {
            $result=& $runTool "$env:SystemRoot\System32\bcdedit.exe" $step
            if ($result.Code -ne 0) { throw "bcdedit $($step -join ' ') failed with exit code $($result.Code): $($result.Text)" }
        }
        # The settings entries every Windows boot store has; the VM starts
        # without them, so a refusal is only reported.
        $settingSteps=@(
            @('/store',$store,'/create','{dbgsettings}'),
            @('/store',$store,'/set','{dbgsettings}','debugtype','Local'),
            @('/store',$store,'/create','{emssettings}'),
            @('/store',$store,'/create','{badmemory}'),
            @('/store',$store,'/create','{globalsettings}'),
            @('/store',$store,'/set','{globalsettings}','inherit','{dbgsettings}','{emssettings}','{badmemory}'),
            @('/store',$store,'/create','{hypervisorsettings}'),
            @('/store',$store,'/create','{bootloadersettings}'),
            @('/store',$store,'/set','{bootloadersettings}','inherit','{globalsettings}','{hypervisorsettings}'),
            @('/store',$store,'/create','{resumeloadersettings}'),
            @('/store',$store,'/set','{resumeloadersettings}','inherit','{globalsettings}'),
            @('/store',$store,'/set','{bootmgr}','inherit','{globalsettings}'),
            @('/store',$store,'/set',$loader,'inherit','{bootloadersettings}')
        )
        $refused=@()
        foreach ($step in $settingSteps) {
            $result=& $runTool "$env:SystemRoot\System32\bcdedit.exe" $step
            if ($result.Code -ne 0) { $refused+="$($step[2..($step.Count-1)] -join ' ') ($($result.Text))" }
        }
        if ($refused.Count) { Write-Warning "The boot store has no standard settings entries for: $($refused -join '; ')" }
        # 2. Where the boot manager and Windows are. bcdedit's partition=<letter>
        #    would record the virtual disk file on this host (vhd=[C:]\...), which
        #    the VM cannot follow (0xc000000e at winload.efi); the BCD provider
        #    records the disk's and the partition's own identifiers.
        $diskGuid=[string](Get-Disk -Number $disk.Number).Guid
        $efiGuid=[string](Get-Partition -DiskNumber $disk.Number -PartitionNumber $efi.PartitionNumber).Guid
        $windowsGuid=[string](Get-Partition -DiskNumber $disk.Number -PartitionNumber $windows.PartitionNumber).Guid
        $storeForProvider=('\??\'+$store) -replace '\\','\\'
        foreach ($device in @(
            @{Id='{9dea862c-5cdd-4e70-acc1-f32b344d4795}';Type=0x11000001;Partition=$efiGuid},
            @{Id=$loader;Type=0x11000001;Partition=$windowsGuid},
            @{Id=$loader;Type=0x21000001;Partition=$windowsGuid})) {
            $bcdObject=[wmi]("\\.\root\wmi:BcdObject.Id=`"$($device.Id)`",StoreFilePath=`"$storeForProvider`"")
            $set=$bcdObject.SetQualifiedPartitionDeviceElement([uint32]$device.Type,[uint32]1,$diskGuid,$device.Partition)
            if (-not $set.ReturnValue) { throw "The boot store did not accept the partition of entry $($device.Id)." }
            $bcdObject.Dispose()
        }
        $bcdObject=$null; [gc]::Collect(); [gc]::WaitForPendingFinalizers()
        # 3. The mark of a system store. Windows' first-run setup refuses a
        #    store without it ("File is not system store", then "Windows Setup
        #    could not configure Windows to run on this computer's hardware").
        #    The store is a registry hive file; the offline registry library
        #    changes it without loading it into this host's registry.
        if (-not ('VMSkill.OfflineRegistry' -as [type])) {
            Add-Type -Namespace VMSkill -Name OfflineRegistry -MemberDefinition (@(
                '[DllImport("offreg.dll", CharSet=CharSet.Unicode)] public static extern int OROpenHive(string path, out IntPtr hive);',
                '[DllImport("offreg.dll", CharSet=CharSet.Unicode)] public static extern int ORCreateKey(IntPtr handle, string subKey, string cls, uint options, IntPtr security, out IntPtr key, out uint disposition);',
                '[DllImport("offreg.dll", CharSet=CharSet.Unicode)] public static extern int ORSetValue(IntPtr key, string name, uint type, byte[] data, uint length);',
                '[DllImport("offreg.dll", CharSet=CharSet.Unicode)] public static extern int ORSaveHive(IntPtr hive, string path, uint osMajor, uint osMinor);',
                '[DllImport("offreg.dll")] public static extern int ORCloseKey(IntPtr key);',
                '[DllImport("offreg.dll")] public static extern int ORCloseHive(IntPtr hive);') -join "`n")
        }
        $registry=[VMSkill.OfflineRegistry]
        $hive=[IntPtr]::Zero; $key=[IntPtr]::Zero; $disposition=[uint32]0; $opened=1
        for ($try=0; $try -lt 15 -and $opened -ne 0; $try++) { if ($try) { Start-Sleep -Seconds 1 }; $opened=$registry::OROpenHive($store,[ref]$hive) }
        if ($opened -ne 0) { throw "The new boot store could not be opened to mark it as the system store (error $opened)." }
        $marked="$store.new"
        try {
            $code=$registry::ORCreateKey($hive,'Description',$null,0,[IntPtr]::Zero,[ref]$key,[ref]$disposition)
            if ($code -ne 0) { throw "The boot store's Description key could not be opened (error $code)." }
            $keyName=[Text.Encoding]::Unicode.GetBytes("BCD00000000`0"); $one=[BitConverter]::GetBytes([uint32]1)
            foreach ($value in @(@{Name='KeyName';Type=1;Data=$keyName},@{Name='System';Type=4;Data=$one},@{Name='TreatAsSystem';Type=4;Data=$one})) {
                $code=$registry::ORSetValue($key,$value.Name,[uint32]$value.Type,[byte[]]$value.Data,[uint32]$value.Data.Length)
                if ($code -ne 0) { throw "The boot store's value $($value.Name) could not be written (error $code)." }
            }
            $null=$registry::ORCloseKey($key)
            if (Test-Path -LiteralPath $marked) { Remove-Item -LiteralPath $marked -Force }
            $code=$registry::ORSaveHive($hive,$marked,6,1)
            if ($code -ne 0) { throw "The marked boot store could not be saved (error $code)." }
        } finally { $null=$registry::ORCloseHive($hive) }
        # The old file goes with its transaction logs, which do not fit the new one.
        Get-ChildItem -LiteralPath $bootFolder -Force | Where-Object { $_.Name -like 'BCD*' -and $_.Name -ne 'BCD.new' } | Remove-Item -Force
        Move-Item -LiteralPath $marked -Destination $store
        if (-not (Test-Path -LiteralPath "$bootFolder\bootmgfw.efi") -or -not (Test-Path -LiteralPath $store)) { throw 'The boot files are not on the EFI partition after copying them.' }
        Write-Host "Boot files copied ($(@(Get-ChildItem -LiteralPath $efiRoot -Recurse -File -Force).Count) files) and boot store created."
    }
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
