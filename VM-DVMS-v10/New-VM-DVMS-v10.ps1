#Requires -Version 5.1
#Requires -PSEdition Desktop
# Creates a VM from a maintained template (-TemplateName), binds a DVMS license
# to its MAC address and installs a DVMS v10 build silently with its product
# setups: Main Server, Recorder, System Manager and Spotter Desktop, from
# <BuildRoot>\<product folder>\<version>.
[CmdletBinding()]
param(
    [string]$Name,
    [string]$Destination,
    [string]$ComputerName,
    [string]$Version,
    [string]$LicensePath,
    # Left empty, the template is chosen from the VMs with "Template" in the
    # name, and the checkpoint is the one its nightly task refreshes.
    [string]$TemplateName,
    [string]$CheckpointName,
    [string]$BuildRoot = '\\rdfileserver\builds\DVMS',
    # The license signing keys are read from this repository in Azure DevOps.
    [string]$LegacyRepositoryUrl = 'https://mirasys.visualstudio.com/ADV/_git/legacy',
    [string]$LegacyBranch = 'main',
    # For each setup on its own.
    [int]$InstallTimeoutMinutes = 120,
    [ValidateRange(1,65536)][int]$StorageSizeGB = 200,
    # A silent Recorder installation has no default recording mode.
    [ValidateSet('continuous','motion')][string]$RecordingMode = 'continuous',
    [switch]$NoPause
)
$ErrorActionPreference='Stop'
$isAdmin=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $command="& '"+$PSCommandPath.Replace("'","''")+"'"
    foreach ($parameter in $PSBoundParameters.Keys) {
        if ($parameter -eq 'NoPause') { continue }
        if ($PSBoundParameters[$parameter] -is [switch]) {
            if ($PSBoundParameters[$parameter]) { $command+=" -$parameter" }
            continue
        }
        $value=[string]$PSBoundParameters[$parameter]
        $command+=" -$parameter '"+$value.Replace("'","''")+"'"
    }
    if ($NoPause) { $command+=' -NoPause' }
    $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $process=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $encoded"
    exit $process.ExitCode
}
$guestSetup='C:\DVMSSetup'
# The setups write their logs here, on C:.
$guestLogs=Join-Path $guestSetup 'Logs'
# The setups are not copied into Windows: they sit on a disk of their own
# that is mounted as this folder for the installation (DVMS-Media.ps1).
$guestMedia=Join-Path $guestSetup 'Media'
# v10 reads its license only from the Licenses folder of its product folder.
$guestLicense='C:\Program Files\Mirasys VMS\Licenses\License.lic'
# Settings the setups need in silent mode, by setup log name. The Recorder
# records on the D: storage disk this script adds.
$setupArguments=@{Recorder="STORAGE=manual STORAGE_DISKS=D: RECORDING_MODE=$RecordingMode"}
$exitCode=1
try {
    Import-Module Hyper-V
    Add-Type -AssemblyName System.Security
    $repository=Split-Path -Parent $PSScriptRoot
    $nightlyUpdate=Join-Path $repository 'VM-NightlyUpdate'
    $dvms=Join-Path $repository 'VM-DVMS'
    foreach ($file in @('Maintenance-Common.ps1','Credential-Input.ps1','VM-Registration.ps1','Template-Clone.ps1')) { . (Join-Path $nightlyUpdate $file) }
    . (Join-Path $dvms 'DVMS-License.ps1')
    . (Join-Path $dvms 'DVMS-Build.ps1')
    . (Join-Path $dvms 'DVMS-Storage.ps1')
    . (Join-Path $dvms 'DVMS-Media.ps1')
    . (Join-Path $PSScriptRoot 'DVMS-Setups.ps1')

    function Wait-GuestInstall {
        # Waits for a long-running PowerShell Direct job and returns its output.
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
    function Copy-GuestLogs([string]$GuestFolder,[string]$HostFolder) {
        New-Item -ItemType Directory -Path $HostFolder -Force | Out-Null
        $session=New-PSSession -VMId $vm.Id -Credential $credential
        try { Copy-Item -FromSession $session -Path (Join-Path $GuestFolder '*.log') -Destination $HostFolder -Force }
        catch { Write-Warning "Logs in $GuestFolder could not be copied: $($_.Exception.Message)" }
        finally { Remove-PSSession $session }
    }

    function Test-GuestRestartPending {
        # The registry values every v10 setup checks before it starts
        # (Bundle.wxs RebootRequired and ComponentRebootPending): with either,
        # it refuses with 0x81F40001. Installations can leave one behind
        # without returning 3010, as SQL Server Express does.
        [bool](Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Script {
            (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
            (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
        })
    }

    function Restart-Guest {
        try {
            Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Script { & "$env:SystemRoot\System32\shutdown.exe" /r /t 0 } | Out-Null
        } catch { Write-Verbose 'Restart command disconnected; waiting for a new boot.' }
        Wait-VMGuest -VMId $vm.Id -Credential $credential -PreviousBoot $guest.Boot -Deadline (Get-Date).AddMinutes(30)
    }

    # Ask everything first so the long copy and install run unattended.
    $selection=Resolve-TemplateSelection -TemplateName $TemplateName -CheckpointName $CheckpointName -BaseDirectory $nightlyUpdate
    $template=$selection.VM; $TemplateName=$selection.Name; $CheckpointName=$selection.CheckpointName
    $credential=Get-TemplateGuestCredential -TemplateName $TemplateName -BaseDirectory $nightlyUpdate
    $settings=Read-TemplateCopySettings -Name $Name -Destination $Destination -ComputerName $ComputerName -DefaultName $selection.DefaultCopyName

    if ([string]::IsNullOrWhiteSpace($Version)) {
        Write-Host "Looking for DVMS v10 builds with all product setups in $BuildRoot..."
        $versions=@(Get-DVMSSetupVersions $BuildRoot | Sort-Object Updated -Descending)
        if (-not $versions.Count) { throw "No version under $(Join-Path $BuildRoot $script:DVMSSetups[0].Folder) has every product setup ($(($script:DVMSSetups | ForEach-Object File) -join ', '))." }
        $Version=Read-DVMSVersionChoice -Versions $versions
    }
    $setups=@(Get-DVMSSetups -BuildRoot $BuildRoot -Version $Version)
    $setupBytes=[long]($setups | Measure-Object Bytes -Sum).Sum

    if ([string]::IsNullOrWhiteSpace($LicensePath)) {
        # The license used for VM-DVMS works here too.
        $default=Join-Path $PSScriptRoot 'License.lic'
        $shared=Join-Path $dvms 'License.lic'
        if (-not (Test-Path -LiteralPath $default) -and (Test-Path -LiteralPath $shared)) { $default=$shared }
        $entered=(Read-Host "License file [$default]").Trim().Trim('"')
        $LicensePath=if ($entered) { $entered } else { $default }
    }
    if (-not (Test-Path -LiteralPath $LicensePath -PathType Leaf)) { throw "License file not found: $LicensePath" }
    $keys=Get-DVMSLicenseKeys -RepositoryUrl $LegacyRepositoryUrl -Branch $LegacyBranch
    Write-Host "License keys read from $($keys.Source)."
    $license=Read-DVMSLicense -Path $LicensePath -PublicKey $keys.PublicKey
    if (-not $license.Macs.Count) { throw 'The license has no MAC protection entry to bind to the new VM.' }

    # Copy, install media disk and installed files all land on the VM's drive.
    $templateDisks=@(Get-VMHardDiskDrive -VM $template) + @(Get-VMSnapshot -VM $template | ForEach-Object { Get-VMHardDiskDrive -VMSnapshot $_ })
    $templateBytes=0; $seen=@{}
    foreach ($drive in $templateDisks) {
        $path=$drive.Path
        while ($path -and -not $seen.ContainsKey($path)) { $seen[$path]=$true; $vhd=Get-VHD -Path $path; $templateBytes+=$vhd.FileSize; $path=$vhd.ParentPath }
    }
    $needed=@{}
    $vmDrive=[IO.Path]::GetPathRoot([IO.Path]::GetFullPath($settings.Destination))
    # The media disk, and Windows Installer's package cache in the VM again.
    $needed[$vmDrive]=$templateBytes+2*$setupBytes+15GB
    $setupCache=Join-Path (Join-Path $PSScriptRoot '.cache') 'setups'
    $cacheDrive=[IO.Path]::GetPathRoot([IO.Path]::GetFullPath($setupCache))
    foreach ($file in @($setups | ForEach-Object { $_.Files })) {
        if (-not (Test-DVMSSetupFileCached $file.File $setupCache)) { $needed[$cacheDrive]=[long]$needed[$cacheDrive]+$file.File.Length }
    }
    foreach ($drive in $needed.Keys) {
        $free=(New-Object IO.DriveInfo $drive).AvailableFreeSpace
        if ($free -lt $needed[$drive]) { throw ("Drive {0} has {1:N1} GB free; about {2:N1} GB is needed." -f $drive,($free/1GB),($needed[$drive]/1GB)) }
    }

    Write-Host ''
    Write-Host "Template:       $TemplateName (checkpoint '$CheckpointName')"
    Write-Host "New VM:         $($settings.Name)"
    Write-Host "Destination:    $($settings.Destination)"
    Write-Host "Computer name:  $($settings.ComputerName)"
    Write-Host "Version:        $Version"
    foreach ($setup in $setups) {
        Write-Host ("  {0,-15} {1} ({2:yyyy-MM-dd HH:mm}, {3} files, {4:N1} GB)" -f $setup.Name,$setup.Setup.FullName,$setup.Setup.LastWriteTime,$setup.Files.Count,($setup.Bytes/1GB))
    }
    Write-Host "Recording:      $RecordingMode, on D:"
    Write-Host "Storage disk:   D:, $StorageSizeGB GB, dynamically expanding"
    Write-Host ("License:        {0} (product {1}, serial {2}, MACs {3})" -f $LicensePath,$license.Product,$license.SerialNumber,($license.Macs -join ', '))
    Write-Host ''

    Write-Host "Updating cached setups in $setupCache..."
    $mediaFiles=@(foreach ($setup in $setups) {
        foreach ($file in $setup.Files) { [pscustomobject]@{Source=(Save-DVMSSetupFile -Source $file.File -CacheRoot $setupCache);Target=$file.Target} }
        Remove-DVMSStaleSetupFiles -Setup $setup -CacheRoot $setupCache
    })

    Write-Host "Copying template to $($settings.Destination), please wait..."
    $copy=Copy-VMTemplate -TemplateName $TemplateName -Name $settings.Name -Destination $settings.Destination -CheckpointName $CheckpointName
    $storageBytes=Add-DVMSStorageDisk -VMId $copy.Id -Destination $settings.Destination -SizeGB $StorageSizeGB
    $null=Set-VMCopyComputerName -VMId $copy.Id -ComputerName $settings.ComputerName -Credential $credential -CheckpointName $CheckpointName -GuestSetup $DVMSStorageGuestSetup -GuestSetupArguments @($storageBytes)

    # The rename has started the VM once, so Hyper-V has assigned its MAC address.
    $vm=Get-VM -Id $copy.Id
    $adapters=@(Get-VMNetworkAdapter -VM $vm)
    if (-not $adapters.Count) { throw 'The VM has no network adapter, so the license cannot be bound to a MAC address.' }
    if ($adapters.Count -gt 1) { Write-Warning "The VM has $($adapters.Count) network adapters; the license uses '$($adapters[0].Name)'." }
    $mac=ConvertTo-LicenseMac $adapters[0].MacAddress
    # A dynamic address can change when the VM is moved or imported, which
    # would invalidate the license. Keep the assigned address fixed instead.
    if ($adapters[0].DynamicMacAddressEnabled) { Set-VMNetworkAdapter -VMNetworkAdapter $adapters[0] -StaticMacAddress ($mac -replace '-','') }
    $signed=Set-DVMSLicenseMac -Xml $license.Xml -MacAddress $mac -PrivateKey $keys.PrivateKey -PublicKey $keys.PublicKey
    $hostLicense=Join-Path $settings.Destination 'License.lic'
    [IO.File]::WriteAllText($hostLicense,$signed.Code,(New-Object Text.UTF8Encoding($false)))
    Write-Host "License bound to MAC $mac and verified: $hostLicense"

    Write-Host "Starting '$($vm.Name)'..."
    Start-VM -VM $vm
    $guest=Wait-VMGuest -VMId $vm.Id -Credential $credential -Deadline (Get-Date).AddMinutes(15)
    Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Arguments @($signed.Code,$guestLicense,$guestLogs) -Script {
        param($Code,$Path,$Logs)
        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
        [IO.File]::WriteAllText($Path,$Code,(New-Object Text.UTF8Encoding($false)))
        New-Item -ItemType Directory -Path $Logs -Force | Out-Null
    } | Out-Null
    Write-Host "License copied into the VM: $guestLicense."

    $hostLogs=Join-Path $settings.Destination 'Install logs'

    # One disk carries every setup, each in a folder named after its product
    # folder on the share, with its setup media laid out as there.
    $media=Join-Path $settings.Destination 'Install media.vhdx'
    Write-Host ("Preparing the install media disk ({0} files, {1:N1} GB): $media" -f $mediaFiles.Count,($setupBytes/1GB))
    $null=New-DVMSMediaDisk -Path $media -Files $mediaFiles
    $null=Mount-DVMSMediaDisk -VM $vm -Credential $credential -Path $media -GuestPath $guestMedia

    # In the list's order: the Main Server first, then the Recorder, which uses
    # its SQL Server Express, then the clients.
    # The setups' exit code for "restart the computer for Windows updates first".
    $restartFirst=[int]0x81F40001
    foreach ($setup in $setups) {
        for ($attempt=1; $attempt -le 2; $attempt++) {
            if (Test-GuestRestartPending) {
                Write-Host "Windows has a restart pending, which the $($setup.Name) setup does not accept; restarting Windows..."
                $guest=Restart-Guest
            }
            $log=if ($attempt -eq 1) { "$($setup.Log).log" } else { "$($setup.Log)-$attempt.log" }
            $command=Get-DVMSSetupCommand (Join-Path $guestMedia $setup.MediaPath) (Join-Path $guestLogs $log) $setupArguments[$setup.Log]
            Write-Host "Installing $($setup.Name): $($command.FilePath) $($command.Arguments)"
            $started=Get-Date
            $job=Invoke-Command -VMId $vm.Id -Credential $credential -AsJob -ArgumentList $command.FilePath,$command.Arguments -ScriptBlock {
                param($Path,$Arguments)
                (Start-Process -FilePath $Path -ArgumentList $Arguments -Wait -PassThru).ExitCode
            }
            $setupExit=[int](Wait-GuestInstall -Job $job -Started $started -TimeoutMinutes $InstallTimeoutMinutes -Activity "$($setup.Name) installation")
            Write-Host ("{0} setup exited with code {1} after {2:N0} min." -f $setup.Name,$setupExit,((Get-Date)-$started).TotalMinutes)
            # Bring the logs next to the VM before judging the result.
            Copy-GuestLogs $guestLogs $hostLogs
            # 1603 is a failed installation that the setup rolled back. The
            # first Main Server run on a fresh VM has failed that way once,
            # in the NATS MSI's stream setup while the new database servers
            # were starting, and the same setup then passed; so it gets one
            # more run. 0x81F40001 means a restart became pending after the
            # check above; the next attempt restarts first. Other codes (87
            # for a bad setting, ...) are final.
            if ($attempt -eq 2) { break }
            if ($setupExit -eq $restartFirst) { Write-Host "The $($setup.Name) setup asks for a restart first; restarting Windows and running it again."; continue }
            if ($setupExit -ne 1603) { break }
            Write-Warning "$($setup.Name) installation failed with exit code 1603 (rolled back); see $log in $hostLogs. Running it once more."
        }
        if ($setupExit -notin @(0,3010)) { throw "$($setup.Name) installation failed with exit code $setupExit. Logs: $hostLogs" }
        if ($setupExit -eq 3010) {
            Write-Host "The $($setup.Name) setup requested a restart; restarting Windows..."
            $guest=Restart-Guest
        }
    }
    # Everything is installed; the media disk leaves the VM again.
    Dismount-DVMSMediaDisk -VM $vm -Credential $credential -Path $media -GuestPath $guestMedia

    $products=@($setups | ForEach-Object Product)
    $installed=Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Arguments @($products,$guestLicense) -Script {
        param($Products,$License)
        $keys=@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
        $registered=@(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName })
        [pscustomobject]@{
            Products=@($registered | Where-Object { $_.DisplayName -in $Products } | ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" } | Sort-Object -Unique)
            MissingProducts=@($Products | Where-Object { $_ -notin @($registered | ForEach-Object DisplayName) })
            License=[bool](Test-Path -LiteralPath $License)
            Storage=[bool](Get-Volume -DriveLetter D -ErrorAction SilentlyContinue | Where-Object FileSystemLabel -EQ 'Storage')
            Services=@(Get-Service -Name 'VMS*' -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { [pscustomobject]@{Name=$_.Name;Status=[string]$_.Status} })
        }
    }
    if ($installed.MissingProducts.Count) { throw "The setups reported success, but these products are not registered in the VM: $($installed.MissingProducts -join ', '). Logs: $hostLogs" }
    if (-not $installed.Storage) { throw 'The Storage volume D: is missing in the VM.' }
    if (-not $installed.License) { Write-Warning "$guestLicense is missing after installation." }
    # The recorder, watchdog and system management services are delayed-start:
    # Windows starts them about two minutes after the last restart. They are
    # started here instead of waited for; one that will not start yet is left
    # to Windows, and the wait below still ends after 5 minutes of uptime.
    $vmsServices=$installed.Services
    $stopped=@($vmsServices | Where-Object Status -NE 'Running')
    if ($stopped.Count) {
        for ($wait=0; $wait -lt 60; $wait++) {
            $current=Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Arguments @(-not $wait) -TimeoutSeconds 300 -Script {
                param($StartStopped)
                if ($StartStopped) {
                    Get-Service -Name 'VMS*' -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Stopped' -and $_.StartType -eq 'Automatic' } |
                        ForEach-Object { try { Start-Service -InputObject $_ -ErrorAction Stop -WarningAction SilentlyContinue } catch { } }
                }
                [pscustomobject]@{
                    Uptime=((Get-Date)-(Get-CimInstance Win32_OperatingSystem).LastBootUpTime).TotalSeconds
                    Services=@(Get-Service -Name 'VMS*' -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { [pscustomobject]@{Name=$_.Name;Status=[string]$_.Status} })
                }
            }
            $vmsServices=$current.Services
            $stopped=@($vmsServices | Where-Object Status -NE 'Running')
            if (-not $stopped.Count -or $current.Uptime -gt 300) { break }
            if (-not $wait) { Write-Host 'Started the delayed-start services; waiting for the rest...' }
            Start-Sleep -Seconds 5
        }
    }
    if ($stopped.Count) { Write-Warning ("Services not running: {0}" -f (($stopped | ForEach-Object { "$($_.Name) ($($_.Status))" }) -join ', ')) }

    Write-Host ''
    Write-Host "DVMS v10 VM ready: $($settings.Name) (computer name $($settings.ComputerName), MAC $mac)." -ForegroundColor Green
    foreach ($product in @($installed.Products)) { Write-Host "  Installed: $product" }
    Write-Host ("  Services: {0} of {1} VMS* services running." -f ($vmsServices.Count-$stopped.Count),$vmsServices.Count)
    Write-Host "  License: $guestLicense (host copy: $hostLicense)"
    Write-Host "  Storage: D: ($StorageSizeGB GB, Virtual Hard Disks\Storage.vhdx), recording $RecordingMode"
    Write-Host "  Installer logs: $hostLogs"
    Write-Host "  The VM is running. Checkpoint '$CheckpointName' is the renamed Windows state before DVMS was installed."
    $exitCode=0
} catch { Write-Host "DVMS VM SETUP FAILED: $($_.Exception.Message)" -ForegroundColor Red }
if (-not $NoPause) {
    Write-Host 'Press any key to continue...' -NoNewline
    $null=$Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
    Write-Host
}
exit $exitCode
