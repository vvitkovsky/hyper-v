function Get-VMUseFreeBytes([string]$Root) {
    [IO.DriveInfo]::new($Root).AvailableFreeSpace
}

# Capacity estimates are advisory. A saved VM can need more than startup RAM.
function Show-VMUseCapacity($VM,[string]$Destination,[double]$DiskGB=0) {
    $os=Get-CimInstance Win32_OperatingSystem
    $free=[math]::Round($os.FreePhysicalMemory/1MB,1)
    $need=[math]::Round([math]::Max([long]$VM.MemoryStartup,[long]$VM.MemoryAssigned)/1GB,1)
    $root=[IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Destination))
    $disk=[math]::Round((Get-VMUseFreeBytes $root)/1GB,1)
    Write-Host "Capacity: estimated $need GB RAM ($free GB free), additional disk estimate $DiskGB GB ($disk GB free on $root)."
    if ($free -lt $need) { Write-Warning 'Insufficient free RAM for the estimated startup size.' }
    if ($disk-$DiskGB -lt 30) { Write-Warning 'Estimated free VM drive space below 30 GB.' }
}

function Get-VMUseCheckpointInfo($VM) {
    foreach ($snap in Get-VMSnapshot -VM $VM) {
        $size=0L
        $drives=@(Get-VMHardDiskDrive -VMSnapshot $snap)
        $valid=$drives.Count -gt 0
        foreach ($drive in $drives) {
            if (!$drive.Path) { $valid=$false; continue }
            try {
                $disk=Get-VHD -Path $drive.Path -ErrorAction Stop
                $size+=$disk.FileSize
                if (!(Test-VHD -Path $drive.Path -ErrorAction Stop)) { $valid=$false }
            } catch { $valid=$false }
        }
        [pscustomobject]@{Name=$snap.Name; Created=$snap.CreationTime; Id=$snap.Id
            DiskGB=[math]::Round($size/1GB,2); ChainVerified=$valid}
    }
}

function Get-VMUseGuestChecks {
    # Runs via PowerShell Direct in the guest. No changes or restarts.
    param([string]$Target,[int]$Port)
    $ErrorActionPreference='Stop'
    $pending=(Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
    $disks=@(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
        [pscustomobject]@{Drive=$_.DeviceID; FreeGB=[math]::Round($_.FreeSpace/1GB,1)}
    })
    $addresses=@(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.AddressState -eq 'Preferred' -and $_.IPAddress -notmatch '^(127\.|169\.254\.|0\.)'
    })
    $reachable=if ($Target) {
        $socket=[Net.Sockets.TcpClient]::new()
        try {
            $attempt=$socket.ConnectAsync($Target,$Port)
            $attempt.Wait(5000) -and $socket.Connected
        } catch { $false } finally { $socket.Dispose() }
    }
    [pscustomobject]@{Pending=$pending; Disks=$disks; HasAddress=($addresses.Count -gt 0); Reachable=$reachable}
}

function Get-VMUseGuestStatus($VM,[string]$Target,[int]$Port) {
    $cred=Get-VMUseCredential -VM $VM -TimeoutMinutes 1
    Invoke-VMGuestCommand -VMId $VM.Id -Credential $cred -TimeoutSeconds 45 -Script ${function:Get-VMUseGuestChecks} -Arguments @($Target,$Port)
}

function Write-VMUseCheck([bool]$Ok,[string]$Message,[switch]$Advisory) {
    $status=if ($Ok) { 'PASS' } elseif ($Advisory) { 'WARN' } else { 'FAIL' }
    Write-Host ("{0,-5} {1}" -f $status,$Message)
    $status
}

function Test-VMUseHealth($VM,[string]$Target,[int]$Port,[double]$MinFreeGB) {
    $running=$VM.State -eq 'Running'
    Write-VMUseCheck $running "VM state: $($VM.State)"
    $parking=Get-VMUseParkingStatus $VM
    if ($running) {
        Write-VMUseCheck (!$parking.Problem) "Parking: $($parking.State.Mode) $($parking.Next) $($parking.Problem)" -Advisory
    }
    $checks=@(Get-VMUseCheckpointInfo $VM)
    if (!$checks.Count) { Write-Host 'SKIP  No checkpoints' }
    foreach ($entry in $checks) { Write-VMUseCheck $entry.ChainVerified "Checkpoint disk chain: $($entry.Name)" -Advisory }
    if (!$running) { Write-Host 'SKIP  Guest checks require a running VM'; return }
    Write-VMUseCheck ($VM.Heartbeat -like 'Ok*') "Heartbeat: $($VM.Heartbeat)"
    $services=@(Get-VMIntegrationService -VM $VM | Where-Object Enabled)
    if (!$services.Count) { Write-VMUseCheck $false 'No enabled integration services' -Advisory }
    foreach ($svc in $services) {
        Write-VMUseCheck ($svc.PrimaryOperationalStatus -eq 'Ok') "Integration: $($svc.Name) $($svc.PrimaryStatusDescription)" -Advisory
    }
    try {
        $guest=Get-VMUseGuestStatus $VM $Target $Port
        if (!$guest) { throw 'No guest response' }
    } catch { Write-VMUseCheck $false "PowerShell Direct: $($_.Exception.Message)"; return }
    Write-VMUseCheck $true 'PowerShell Direct'
    Write-VMUseCheck (!$guest.Pending) "Pending Windows restart: $($guest.Pending)" -Advisory
    if (!$guest.Disks.Count) { Write-VMUseCheck $false 'Guest disks unavailable' }
    foreach ($disk in $guest.Disks) {
        Write-VMUseCheck ($disk.FreeGB -ge $MinFreeGB) "Guest $($disk.Drive) $($disk.FreeGB) GB free" -Advisory
    }
    Write-VMUseCheck $guest.HasAddress 'Guest has a usable IPv4 address' -Advisory
    if ($Target) { Write-VMUseCheck $guest.Reachable "Guest TCP connection to ${Target}:$Port" }
    else { Write-Host 'SKIP  Guest TCP reachability (no target specified)' }
}
