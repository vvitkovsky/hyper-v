#Requires -Version 5.1
#Requires -PSEdition Desktop
# Installs a VMS v10 build silently in an existing test VM with its product
# setups, one after another: Main Server, Recorder, System Manager and Spotter
# Desktop, each from <VMS builds>\<product folder>\<version>. It adds the
# recording disk D: first and carries the setups into the VM on an install
# media disk that is removed afterwards. The VM must already have its license
# (vm-vms-license, Set-VMSLicense.ps1 -Product v10).
#
#   -Name <vm>
#   -Version main            default: main
#   -RecordingMode motion    default: continuous
#   -Plan                    prints what would be installed and changes nothing
#
# The VM is left running, signed in on its console (unless -NoSignIn), with
# parking armed. Its 'clean' checkpoint still predates the installation.
# Run through vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [string]$Version = 'main',
    # For each setup on its own.
    [int]$InstallTimeoutMinutes = 120,
    # Default: the "VMS storage GB" setting.
    [ValidateRange(0,65536)][int]$StorageSizeGB = 0,
    # A silent Recorder installation has no default recording mode.
    [ValidateSet('continuous','motion')][string]$RecordingMode = 'continuous',
    [switch]$NoSignIn,
    [switch]$Plan
)
$ErrorActionPreference='Stop'
$guestSetup='C:\DVMSSetup'
# The setups write their logs here, on C:.
$guestLogs=Join-Path $guestSetup 'Logs'
# The setups are not copied into Windows: they sit on a disk of their own
# that is mounted as this folder for the installation (VMS-Media.ps1).
$guestMedia=Join-Path $guestSetup 'Media'
# v10 reads its license only from the Licenses folder of its product folder.
$guestLicense='C:\Program Files\Mirasys VMS\Licenses\License.lic'
# Settings the setups need in silent mode, by setup log name. The Recorder
# records on the D: storage disk this script adds.
$setupArguments=@{Recorder="STORAGE=manual STORAGE_DISKS=D: RECORDING_MODE=$RecordingMode"}
$exitCode=1
try {
    $skills=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    . (Join-Path $skills 'vm-use\scripts\VM-Use.ps1')
    # The build share, storage disk and media disk steps are shared with v9.
    foreach ($file in @('VMS-Build.ps1','VMS-Storage.ps1','VMS-Media.ps1','VMS-Install.ps1')) { . (Get-VMSkillScript vm-vms-install-v9 $file) }
    . (Join-Path $PSScriptRoot 'VMS-Setups.ps1')
    Assert-VMAdministrator
    $vm=Get-VMSTestVM $Name
    $buildRoot=Get-VMSetting 'VMS builds'
    if (-not $StorageSizeGB) { $StorageSizeGB=[int](Get-VMSetting 'VMS storage GB') }

    try { $setups=@(Get-VMSSetups -BuildRoot $buildRoot -Version $Version) }
    catch { throw "Version '$Version' is not complete under $buildRoot ($($_.Exception.Message)) A build may still be publishing; look again later, or ask the user." }
    $setupBytes=[long]($setups | Measure-Object Bytes -Sum).Sum

    # The media disk, and Windows Installer's package cache in the VM again.
    $folder=$vm.ConfigurationLocation
    $needed=@{}
    $vmDrive=[IO.Path]::GetPathRoot([IO.Path]::GetFullPath($folder))
    $needed[$vmDrive]=2*$setupBytes+15GB
    $setupCache=Join-Path (Join-Path (Get-VMCacheFolder) 'vms') 'setups'
    $cacheDrive=[IO.Path]::GetPathRoot([IO.Path]::GetFullPath($setupCache))
    foreach ($file in @($setups | ForEach-Object { $_.Files })) {
        if (-not (Test-VMSSetupFileCached $file.File $setupCache)) { $needed[$cacheDrive]=[long]$needed[$cacheDrive]+$file.File.Length }
    }
    foreach ($drive in $needed.Keys) {
        $free=(New-Object IO.DriveInfo $drive).AvailableFreeSpace
        if ($free -lt $needed[$drive]) { throw ("Drive {0} has {1:N1} GB free; about {2:N1} GB is needed." -f $drive,($free/1GB),($needed[$drive]/1GB)) }
    }

    Write-Host $(if ($Plan) { 'PLAN (nothing is installed):' } else { 'Installing:' })
    Write-Host "  VM:           $Name ($($vm.State)), folder $folder"
    Write-Host "  Version:      $Version"
    foreach ($setup in $setups) {
        Write-Host ("    {0,-15} {1} ({2:yyyy-MM-dd HH:mm}, {3} files, {4:N1} GB)" -f $setup.Name,$setup.Setup.FullName,$setup.Setup.LastWriteTime,$setup.Files.Count,($setup.Bytes/1GB))
    }
    Write-Host "  Recording:    $RecordingMode, on D:"
    Write-Host "  Storage disk: D:, $StorageSizeGB GB, dynamically expanding, unless the VM has it"
    Write-Host "  License:      $guestLicense must be in the VM"
    if ($Plan) { exit 0 }
    Write-Host ''

    Write-Host "Updating cached setups in $setupCache..."
    $mediaFiles=@(foreach ($setup in $setups) {
        foreach ($file in $setup.Files) { [pscustomobject]@{Source=(Save-VMSSetupFile -Source $file.File -CacheRoot $setupCache);Target=$file.Target} }
        Remove-VMSStaleSetupFiles -Setup $setup -CacheRoot $setupCache
    })

    # Marks the VM as in use, so parking waits until this script has ended.
    $vm=Start-VMUseVM -VM $vm
    $credential=Get-VMUseCredential -VM $vm
    $guest=Wait-VMGuest -VMId $vm.Id -Credential $credential -Deadline (Get-Date).AddMinutes(15)
    $products=@($setups | ForEach-Object Product)
    $before=Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Arguments @($guestLicense,$guestLogs) -Script {
        param($License,$Logs)
        $keys=@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
        New-Item -ItemType Directory -Path $Logs -Force | Out-Null
        [pscustomobject]@{
            Products=@(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['DisplayName'] -and ($_.DisplayName -like '*DVMS*' -or $_.DisplayName -like 'Mirasys VMS*') } | ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" } | Sort-Object -Unique)
            License=[bool](Test-Path -LiteralPath $License)
        }
    }
    if ($before.Products.Count) { throw "VMS is already installed in '$Name': $($before.Products -join ', '). Restore the 'clean' checkpoint first if the user wants a fresh installation." }
    if (-not $before.License) { throw "'$Name' has no license at $guestLicense. Run the vm-vms-license skill first: Set-VMSLicense.ps1 -Name '$Name' -Product v10." }

    Write-Host "Storage: $(Initialize-VMSStorage -VM $vm -Credential $credential -SizeGB $StorageSizeGB)"
    $hostLogs=Join-Path $folder 'Install logs'

    # One disk carries every setup, each in a folder named after its product
    # folder on the share, with its setup media laid out as there.
    $media=Join-Path $folder 'Install media.vhdx'
    Reset-VMSMediaDisk -VM $vm -Credential $credential -Path $media -GuestPath $guestMedia
    Write-Host ("Preparing the install media disk ({0} files, {1:N1} GB): $media" -f $mediaFiles.Count,($setupBytes/1GB))
    $null=New-VMSMediaDisk -Path $media -Files $mediaFiles
    $null=Mount-VMSMediaDisk -VM $vm -Credential $credential -Path $media -GuestPath $guestMedia

    # In the list's order: the Main Server first, then the Recorder, which uses
    # its SQL Server Express, then the clients.
    # The setups' exit code for "restart the computer for Windows updates first".
    $restartFirst=[int]0x81F40001
    foreach ($setup in $setups) {
        for ($attempt=1; $attempt -le 2; $attempt++) {
            if (Test-VMSGuestRestartPending -VM $vm -Credential $credential) {
                Write-Host "Windows has a restart pending, which the $($setup.Name) setup does not accept; restarting Windows..."
                $guest=Restart-VMSGuest -VM $vm -Credential $credential
            }
            $log=if ($attempt -eq 1) { "$($setup.Log).log" } else { "$($setup.Log)-$attempt.log" }
            $command=Get-VMSSetupCommand (Join-Path $guestMedia $setup.MediaPath) (Join-Path $guestLogs $log) $setupArguments[$setup.Log]
            Write-Host "Installing $($setup.Name): $($command.FilePath) $($command.Arguments)"
            $started=Get-Date
            $job=Invoke-Command -VMId $vm.Id -Credential $credential -AsJob -ArgumentList $command.FilePath,$command.Arguments -ScriptBlock {
                param($Path,$Arguments)
                (Start-Process -FilePath $Path -ArgumentList $Arguments -Wait -PassThru).ExitCode
            }
            $setupExit=[int](Wait-VMSGuestInstall -Job $job -Started $started -TimeoutMinutes $InstallTimeoutMinutes -Activity "$($setup.Name) installation")
            Write-Host ("{0} setup exited with code {1} after {2:N0} min." -f $setup.Name,$setupExit,((Get-Date)-$started).TotalMinutes)
            # Bring the logs next to the VM before judging the result.
            Copy-VMSGuestLogs -VM $vm -Credential $credential -GuestFolder $guestLogs -HostFolder $hostLogs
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
        if ($setupExit -notin @(0,3010)) { throw "$($setup.Name) installation failed with exit code $setupExit. Logs: $hostLogs. The install media disk was left attached." }
        if ($setupExit -eq 3010) {
            Write-Host "The $($setup.Name) setup requested a restart; restarting Windows..."
            $guest=Restart-VMSGuest -VM $vm -Credential $credential
        }
    }
    # Everything is installed; the media disk leaves the VM again.
    Dismount-VMSMediaDisk -VM $vm -Credential $credential -Path $media -GuestPath $guestMedia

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

    # The desktop applications sign in through the browser; keep Edge's own
    # questions out of the way in this test VM.
    try {
        . (Get-VMSkillScript vm-vms-use-v10 VMS-Browser.ps1)
        $null=Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Script $script:VMSBrowserPolicyGuest
    } catch { Write-Warning "Edge was not prepared for the VMS sign-in (vm-vms-use-v10, Set-VMSBrowserPolicy.ps1): $($_.Exception.Message)" }

    $console='nobody signed in (-NoSignIn)'
    if (-not $NoSignIn) {
        try { $console="signed in as $(Connect-VMUseConsole -VM $vm -Credential $credential)" }
        catch { $console="NOT signed in: $($_.Exception.Message)" }
    }
    $due=Register-VMUsePark -VM $vm
    Write-Host ''
    Write-Host "VMS V10 INSTALLED: $Name"
    foreach ($product in @($installed.Products)) { Write-Host "  Installed: $product" }
    Write-Host ("  Services:  {0} of {1} VMS* services running" -f ($vmsServices.Count-$stopped.Count),$vmsServices.Count)
    Write-Host "  License:   $guestLicense"
    Write-Host "  Storage:   D:, recording $RecordingMode"
    Write-Host "  Logs:      $hostLogs"
    Write-Host "  Console:   $console"
    Write-Host "  State:     Running, parks at $($due.ToString('HH:mm')) unless used. Checkpoint 'clean' predates this installation."
    $exitCode=0
} catch { Write-Host "VMS V10 INSTALLATION FAILED: $($_.Exception.Message)" }
exit $exitCode
