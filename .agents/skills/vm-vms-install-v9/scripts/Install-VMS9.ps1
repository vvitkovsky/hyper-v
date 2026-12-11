#Requires -Version 5.1
#Requires -PSEdition Desktop
# Installs a VMS v9 build silently in an existing test VM: adds the recording
# disk D:, carries the installer into the VM on an install media disk that is
# removed afterwards, runs it and checks the result. The VM must already have
# its license (vm-vms-license, Set-VMSLicense.ps1 -Product v9).
#
#   -Name <vm>
#   -Version release-v9.8   default: the newest release-v9.* on the build share
#   -Installer <file name>  default: the unbranded full installer of the version
#   -Plan                   prints what would be installed and changes nothing
#
# The VM is left running, signed in on its console (unless -NoSignIn), with
# parking armed. Its 'clean' checkpoint still predates the installation.
# Run through vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [string]$Version,
    [string]$Installer,
    [string]$InstallerArguments = '/i /q /norestart',
    [int]$InstallTimeoutMinutes = 120,
    # Default: the "VMS storage GB" setting.
    [ValidateRange(0,65536)][int]$StorageSizeGB = 0,
    [switch]$NoSignIn,
    [switch]$Plan
)
$ErrorActionPreference='Stop'
$guestSetup='C:\DVMSSetup'
$guestLicense='C:\Program Files\DVMS\Licenses\License.lic'
$exitCode=1
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    foreach ($file in @('VMS-Build.ps1','VMS-Storage.ps1','VMS-Media.ps1','VMS-Install.ps1')) { . (Join-Path $PSScriptRoot $file) }
    Assert-VMAdministrator
    $vm=Get-VMSTestVM $Name
    $buildRoot=Get-VMSetting 'VMS builds'
    if (-not $StorageSizeGB) { $StorageSizeGB=[int](Get-VMSetting 'VMS storage GB') }

    if (-not $Version) {
        $latest=Get-VMSBuildVersions $buildRoot | Where-Object Version -Match '^release-v9\.' | Sort-Object Updated -Descending | Select-Object -First 1
        if (-not $latest) { throw "No release-v9.* version with an installer was found under $buildRoot. Name one with -Version." }
        $Version=$latest.Version
    }
    $installers=@(Get-VMSInstallers -BuildRoot $buildRoot -Version $Version)
    if (-not $installers.Count) { throw "Version '$Version' has no VMS installer under $buildRoot. A build may still be publishing; look again later." }
    if ($Installer) {
        $selected=$installers | Where-Object Name -EQ $Installer | Select-Object -First 1
        if (-not $selected) { throw "Installer '$Installer' is not in version '$Version'. It has: $(($installers | ForEach-Object Name) -join ', ')." }
    } else { $selected=$installers[0] }

    # The media disk and the installed files land on the VM's drive.
    $folder=$vm.ConfigurationLocation
    $needed=@{}
    $vmDrive=[IO.Path]::GetPathRoot([IO.Path]::GetFullPath($folder))
    $needed[$vmDrive]=$selected.Length+10GB
    $cacheDirectory=Join-Path (Join-Path (Get-VMCacheFolder) 'vms') $Version
    $cacheDrive=[IO.Path]::GetPathRoot([IO.Path]::GetFullPath($cacheDirectory))
    $cachedFile=Get-Item -LiteralPath (Join-Path $cacheDirectory $selected.Name) -ErrorAction SilentlyContinue
    if (-not ($cachedFile -and $cachedFile.Length -eq $selected.Length -and $cachedFile.LastWriteTimeUtc -eq $selected.LastWriteTimeUtc)) {
        $needed[$cacheDrive]=[long]$needed[$cacheDrive]+$selected.Length
    }
    foreach ($drive in $needed.Keys) {
        $free=(New-Object IO.DriveInfo $drive).AvailableFreeSpace
        if ($free -lt $needed[$drive]) { throw ("Drive {0} has {1:N1} GB free; about {2:N1} GB is needed." -f $drive,($free/1GB),($needed[$drive]/1GB)) }
    }

    Write-Host $(if ($Plan) { 'PLAN (nothing is installed):' } else { 'Installing:' })
    Write-Host "  VM:           $Name ($($vm.State)), folder $folder"
    Write-Host ("  Installer:    {0} ({1:N1} GB, {2:yyyy-MM-dd HH:mm})" -f $selected.FullName,($selected.Length/1GB),$selected.LastWriteTime)
    Write-Host "  Arguments:    $InstallerArguments"
    Write-Host "  Storage disk: D:, $StorageSizeGB GB, dynamically expanding, unless the VM has it"
    Write-Host "  License:      $guestLicense must be in the VM"
    if ($Plan) { exit 0 }
    Write-Host ''

    $cached=Save-VMSInstaller -Source $selected -CacheDirectory $cacheDirectory
    # Marks the VM as in use, so parking waits until this script has ended.
    $vm=Start-VMUseVM -VM $vm
    $credential=Get-VMUseCredential -VM $vm
    $guest=Wait-VMGuest -VMId $vm.Id -Credential $credential -Deadline (Get-Date).AddMinutes(15)
    $before=Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Arguments @($guestLicense) -Script {
        param($License)
        $keys=@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
        [pscustomobject]@{
            Products=@(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['DisplayName'] -and ($_.DisplayName -like '*DVMS*' -or $_.DisplayName -like 'Mirasys VMS*') } | ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" } | Sort-Object -Unique)
            License=[bool](Test-Path -LiteralPath $License)
        }
    }
    if ($before.Products.Count) { throw "VMS is already installed in '$Name': $($before.Products -join ', '). Restore the 'clean' checkpoint first if the user wants a fresh installation." }
    if (-not $before.License) { throw "'$Name' has no license at $guestLicense. Run the vm-vms-license skill first: Set-VMSLicense.ps1 -Name '$Name' -Product v9." }

    Write-Host "Storage: $(Initialize-VMSStorage -VM $vm -Credential $credential -SizeGB $StorageSizeGB)"

    # The installer is not copied into Windows: it sits on a disk of its own
    # that is attached for the installation and removed afterwards.
    $media=Join-Path $folder 'Install media.vhdx'
    $guestMedia=Join-Path $guestSetup 'Media'
    Reset-VMSMediaDisk -VM $vm -Credential $credential -Path $media -GuestPath $guestMedia
    Write-Host ("Preparing the install media disk ({0:N1} GB): $media" -f ($selected.Length/1GB))
    $null=New-VMSMediaDisk -Path $media -Files @([pscustomobject]@{Source=$cached;Target=$selected.Name})
    $null=Mount-VMSMediaDisk -VM $vm -Credential $credential -Path $media -GuestPath $guestMedia
    $guestInstaller=Join-Path $guestMedia $selected.Name

    $logPath=Join-Path $guestSetup 'DVMS-install.log'
    $arguments="$InstallerArguments /log `"$logPath`""
    Write-Host "Installing: $($selected.Name) $arguments"
    $started=Get-Date
    $job=Invoke-Command -VMId $vm.Id -Credential $credential -AsJob -ArgumentList $guestInstaller,$arguments -ScriptBlock {
        param($Path,$Arguments)
        (Start-Process -FilePath $Path -ArgumentList $Arguments -Wait -PassThru).ExitCode
    }
    $installExit=[int](Wait-VMSGuestInstall -Job $job -Started $started -TimeoutMinutes $InstallTimeoutMinutes -Activity 'The installation')
    Write-Host ("Installer exited with code {0} after {1:N0} min." -f $installExit,((Get-Date)-$started).TotalMinutes)

    # Bring the installer logs next to the VM before judging the result.
    $hostLogs=Join-Path $folder 'Install logs'
    Copy-VMSGuestLogs -VM $vm -Credential $credential -GuestFolder $guestSetup -HostFolder $hostLogs
    if ($installExit -notin @(0,3010)) { throw "VMS installation failed with exit code $installExit. Logs: $hostLogs. The install media disk was left attached." }
    Dismount-VMSMediaDisk -VM $vm -Credential $credential -Path $media -GuestPath $guestMedia
    if ($installExit -eq 3010) {
        Write-Host 'The installer requested a restart; restarting Windows...'
        $guest=Restart-VMSGuest -VM $vm -Credential $credential
    }

    $installed=Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Arguments @($guestLicense) -Script {
        param($License)
        $keys=@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
        [pscustomobject]@{
            Products=@(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -like '*DVMS*' } |
                ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" } | Sort-Object -Unique)
            License=[bool](Test-Path -LiteralPath $License)
            Storage=[bool](Get-Volume -DriveLetter D -ErrorAction SilentlyContinue | Where-Object FileSystemLabel -EQ 'Storage')
        }
    }
    if (-not $installed.Products.Count) { throw "The installer reported success, but no DVMS product is registered in the VM. Logs: $hostLogs" }
    if (-not $installed.Storage) { throw 'The Storage volume D: is missing in the VM.' }
    if (-not $installed.License) { Write-Warning "$guestLicense is missing after installation." }

    $console='nobody signed in (-NoSignIn)'
    if (-not $NoSignIn) {
        try { $console="signed in as $(Connect-VMUseConsole -VM $vm -Credential $credential)" }
        catch { $console="NOT signed in: $($_.Exception.Message)" }
    }
    $due=Register-VMUsePark -VM $vm
    Write-Host ''
    Write-Host "VMS V9 INSTALLED: $Name"
    foreach ($product in $installed.Products) { Write-Host "  Installed: $product" }
    Write-Host "  License:   $guestLicense"
    Write-Host '  Storage:   D:'
    Write-Host "  Logs:      $hostLogs"
    Write-Host "  Console:   $console"
    Write-Host "  State:     Running, parks at $($due.ToString('HH:mm')) unless used. Checkpoint 'clean' predates this installation."
    $exitCode=0
} catch { Write-Host "VMS V9 INSTALLATION FAILED: $($_.Exception.Message)" }
exit $exitCode
