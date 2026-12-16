#Requires -Version 5.1
# Gives a test VM a share of the host's NVIDIA GPU (a Hyper-V GPU partition),
# so programs in it can render, decode and encode video on the GPU. Copies the
# host's NVIDIA driver files into the guest (they must be the host's version),
# attaches the partition, restarts Windows and checks that the guest's driver
# works. Run it again after a host driver update: it then copies the new files.
#
#   -Name <vm>            add the GPU, or check and refresh it
#   -Name <vm> -Remove    take the GPU away; the driver files stay in the guest
#   -NoSignIn             do not sign in on the console afterwards
#   -NoPark               keep the VM running afterwards
#
# Windows in the VM is shut down and started again, so open programs close.
# While the GPU is attached Hyper-V refuses to save the VM's state and to make
# checkpoints: parking shuts Windows down instead. Restoring a checkpoint from
# before works and takes the GPU and the driver files away again.
#
# Run through Invoke-Elevated.ps1.
# Exit codes: 0 GPU READY or GPU REMOVED, 1 GPU FAILED.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [switch]$Remove,
    [switch]$NoSignIn,
    [switch]$NoPark
)
$ErrorActionPreference='Stop'
$exitCode=1
$work=$null
try {
    . (Join-Path $PSScriptRoot 'VM-Use.ps1')
    Assert-VMAdministrator
    $vm=Get-VMUseVM $Name
    if (@(Get-VMUpdateInstallations -BaseDirectory $VMTemplateBase | Where-Object VMId -EQ $vm.Id).Count -or $vm.Name -like '*Template*') {
        throw "'$($vm.Name)' is a template. A GPU belongs to a test VM: it would not be copied with the template, and it would make the nightly checkpoint fail."
    }
    if (-not (Enter-VMUseLock $vm)) { throw "Another script is using '$($vm.Name)' right now; try again when it has finished." }
    $tar=Join-Path $env:SystemRoot 'System32\tar.exe'

    # Starts Windows when needed and shuts it down again: adapters and memory
    # settings change only while the VM is Off.
    function Stop-GpuVM {
        if ((Get-VM -Id $vm.Id).State -eq 'Off') { return }
        $running=Start-VMUseVM -VM $vm -NoPark:$NoPark
        Stop-VMUseGuest -VM $running -Credential (Get-VMUseCredential -VM $running)
    }
    function Complete-GpuVM {
        # Started, signed in and parked as asked; returns the state as text.
        $running=Start-VMUseVM -VM $vm -NoPark:$NoPark
        $text='Running'
        if (-not $NoSignIn) { $text+=", signed in as $(Connect-VMUseConsole -VM $running -Credential (Get-VMUseCredential -VM $running))" }
        if ($NoPark) { $text+', parking not armed' }
        else { $text+=", shuts down at $((Register-VMUsePark -VM $running).ToString('HH:mm')) unless used"; $text }
    }

    if ($Remove) {
        if (-not (Test-VMUseGpu $vm)) { Write-Host "GPU REMOVED: '$($vm.Name)' has no GPU attached; nothing was changed."; exit 0 }
        $wasOff=$vm.State -eq 'Off'
        Stop-GpuVM
        Get-VMGpuPartitionAdapter -VM $vm | Remove-VMGpuPartitionAdapter
        # Hyper-V's defaults for a new VM.
        Set-VM -VM $vm -GuestControlledCacheTypes $false -LowMemoryMappedIoSpace 128MB -HighMemoryMappedIoSpace 512MB
        $state=if ($wasOff) { 'Off' } else { (Complete-GpuVM) -replace 'shuts down at','parks at' }
        Write-Host "GPU REMOVED: '$($vm.Name)'. State: $state."
        exit 0
    }

    # The host's GPU and the driver folder it runs from.
    $gpu=@(Get-VMHostPartitionableGpu | Where-Object Name -Like '*VEN_10DE*') | Select-Object -First 1
    if (-not $gpu) { throw 'The host has no NVIDIA GPU that can be shared with a VM (Get-VMHostPartitionableGpu). Other makers are not supported by this script.' }
    $service=Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\nvlddmkm' -ErrorAction SilentlyContinue
    if (-not $service) { throw 'The NVIDIA driver is not installed on the host.' }
    $driverFolder=Split-Path -Parent ($service.ImagePath -replace '^\\SystemRoot',$env:SystemRoot)
    $driverName=Split-Path -Leaf $driverFolder
    $size=Get-ChildItem -LiteralPath $driverFolder -Recurse -File | Measure-Object Length -Sum
    $controller=Get-CimInstance Win32_VideoController | Where-Object Name -Like '*NVIDIA*' | Select-Object -First 1
    Write-Host ("Host GPU:    {0}, driver {1} ({2}, {3:N1} GB)" -f $controller.Name,$controller.DriverVersion,$driverName,($size.Sum/1GB))

    $running=Start-VMUseVM -VM $vm -NoPark:$NoPark
    $cred=Get-VMUseCredential -VM $running
    $guest=Invoke-VMGuestCommand -VMId $vm.Id -Credential $cred -TimeoutSeconds 120 -Arguments @($driverName) -Script {
        param($DriverName)
        $folder="$env:SystemRoot\System32\HostDriverStore\FileRepository\$DriverName"
        $files=if (Test-Path -LiteralPath $folder) { Get-ChildItem -LiteralPath $folder -Recurse -File | Measure-Object Length -Sum }
        [pscustomobject]@{ Count=[int]$files.Count; Bytes=[long]$files.Sum; Free=(Get-PSDrive C).Free }
    }
    $attached=Test-VMUseGpu $vm
    $driversMatch=$guest.Count -eq $size.Count -and $guest.Bytes -eq $size.Sum

    if (-not $driversMatch) {
        # The packed files and the unpacked ones are in the guest together for a moment.
        $needed=2*$size.Sum+2GB
        if ($guest.Free -lt $needed) { throw ("Drive C: in '{0}' has {1:N1} GB free; the driver files need {2:N1} GB while they are copied." -f $vm.Name,($guest.Free/1GB),($needed/1GB)) }
        if ($attached) {
            # Files in use by the attached GPU cannot be replaced.
            Write-Host 'Drivers:     the guest has another version; detaching the GPU to replace it.'
            Stop-GpuVM
            Get-VMGpuPartitionAdapter -VM $vm | Remove-VMGpuPartitionAdapter
            $attached=$false
            $running=Start-VMUseVM -VM $vm -NoPark:$NoPark
        }
        $work=Join-Path (Get-VMCacheFolder) "gpu-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $work -Force | Out-Null
        # What the guest needs: the driver folder, and the NVIDIA files that
        # programs load from System32 and SysWOW64.
        $packs=@(
            @{ File='driver.tar'; From=(Split-Path -Parent $driverFolder); Names=@($driverName); To='System32\HostDriverStore\FileRepository' }
            @{ File='system32.tar'; From="$env:SystemRoot\System32"; Names=@(); To='System32' }
            @{ File='syswow64.tar'; From="$env:SystemRoot\SysWOW64"; Names=@(); To='SysWOW64' }
        )
        foreach ($pack in $packs[1..2]) {
            $pack.Names=@(Get-ChildItem -LiteralPath $pack.From -File -Filter 'nv*' | Where-Object { $_.VersionInfo.CompanyName -like 'NVIDIA*' -or $_.Name -eq 'nvinfo.pb' } | ForEach-Object Name)
        }
        $packs=@($packs | Where-Object { $_.Names.Count })
        foreach ($pack in $packs) {
            & $tar -cf (Join-Path $work $pack.File) -C $pack.From @($pack.Names)
            if ($LASTEXITCODE) { throw "Packing the driver files of $($pack.From) failed (tar exit code $LASTEXITCODE)." }
        }
        $copyService=Get-VMIntegrationService -VM $running | Where-Object Id -Like '*6C09BB55-D683-4DA0-8931-C9BF705F6480'
        $copyWasOn=$copyService.Enabled
        if (-not $copyWasOn) { Enable-VMIntegrationService -VMIntegrationService $copyService; Start-Sleep -Seconds 10 }
        try {
            foreach ($pack in $packs) {
                Copy-VMFile -VM $running -SourcePath (Join-Path $work $pack.File) -DestinationPath "C:\Temp\vm-gpu\$($pack.File)" -CreateFullPath -FileSource Host -Force
            }
        } finally { if (-not $copyWasOn) { Disable-VMIntegrationService -VMIntegrationService $copyService } }
        Invoke-VMGuestCommand -VMId $vm.Id -Credential $cred -TimeoutSeconds 1200 -Arguments @($driverName,(@($packs | ForEach-Object { "$($_.File)|$($_.To)" }) -join ';')) -Script {
            param($DriverName,$Packs)
            $ErrorActionPreference='Stop'
            try {
                $store="$env:SystemRoot\System32\HostDriverStore\FileRepository"
                New-Item -ItemType Directory -Path $store -Force | Out-Null
                # Versions copied before are of no use to another host driver.
                Get-ChildItem -LiteralPath $store -Directory -Filter 'nv*' | Remove-Item -Recurse -Force
                foreach ($pack in $Packs -split ';') {
                    $file,$to=$pack -split '\|'
                    & "$env:SystemRoot\System32\tar.exe" -xf "C:\Temp\vm-gpu\$file" -C (Join-Path $env:SystemRoot $to)
                    if ($LASTEXITCODE) { throw "Unpacking $file in the guest failed (tar exit code $LASTEXITCODE)." }
                }
            } finally { Remove-Item -LiteralPath 'C:\Temp\vm-gpu' -Recurse -Force -ErrorAction SilentlyContinue }
        }
        Write-Host "Drivers:     the host's version was copied into the guest."
    } else { Write-Host "Drivers:     the guest has the host's version." }

    if (-not $attached) {
        Stop-GpuVM
        Add-VMGpuPartitionAdapter -VM $vm -InstancePath $gpu.Name
        # Address space for the GPU's memory. A VM with a GPU cannot save its
        # state, so it shuts down with the host instead.
        Set-VM -VM $vm -GuestControlledCacheTypes $true -LowMemoryMappedIoSpace 1GB -HighMemoryMappedIoSpace 32GB -AutomaticStopAction ShutDown
        Write-Host 'GPU:         attached.'
        $running=Start-VMUseVM -VM $vm -NoPark:$NoPark
    } else { Write-Host 'GPU:         was attached already.' }

    # The driver comes up shortly after Windows.
    $until=(Get-Date).AddSeconds(120)
    do {
        $check=Invoke-VMGuestCommand -VMId $vm.Id -Credential $cred -TimeoutSeconds 60 -Script {
            $device=Get-PnpDevice -Class Display -PresentOnly -ErrorAction SilentlyContinue | Where-Object FriendlyName -Like '*NVIDIA*' | Select-Object -First 1
            $smi="$env:SystemRoot\System32\nvidia-smi.exe"; $text=''; $code=-1
            if ($device -and (Test-Path -LiteralPath $smi)) { $text=(& $smi '--query-gpu=name,driver_version' '--format=csv,noheader' 2>&1 | Out-String).Trim(); $code=$LASTEXITCODE }
            [pscustomobject]@{ Device=[string]$device.FriendlyName; Status=[string]$device.Status; Smi=$text; Code=$code }
        }
        if ($check.Status -eq 'OK' -and $check.Code -eq 0) { break }
        Start-Sleep -Seconds 5
    } while ((Get-Date) -lt $until)
    if ($check.Status -ne 'OK' -or $check.Code -ne 0) {
        throw "The GPU is attached to '$($vm.Name)', but its driver does not work in the guest: device '$($check.Device)' status '$($check.Status)', nvidia-smi: $(if ($check.Smi) { $check.Smi } else { 'not run' }). Remove=`$true takes the GPU away again."
    }
    $state=Complete-GpuVM
    Write-Host "Guest:       $($check.Smi)"
    Write-Host "GPU READY: '$($vm.Name)' uses $($check.Device). State: $state."
    $exitCode=0
} catch { Write-Host "GPU FAILED: $($_.Exception.Message)" }
finally { if ($work -and (Test-Path -LiteralPath $work)) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue } }
exit $exitCode
