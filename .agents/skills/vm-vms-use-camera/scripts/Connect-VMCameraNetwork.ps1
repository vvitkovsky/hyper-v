#Requires -Version 5.1
# Moves a test VM's network adapter to the host's external switch for lab
# cameras (setting "Camera switch"), waits for the guest's new DHCP lease and
# prints its IPv4 address. The Default Switch's NAT lets a VM reach a camera,
# but not the camera reach the VM (UDP video, pushed events), so tests with
# real cameras need the external switch.
#
#   -Name <vm>                          move it to the camera switch
#   -Name <vm> -CameraAddress <ip>      also check that the guest reaches the
#                                       camera (TCP, -CameraPort, default 80)
#   -Name <vm> -SwitchName '<switch>'   another switch, e.g. 'Default Switch'
#                                       to move it back
#   -NoPark                             keep the VM running afterwards
#
# Run through vm-use\scripts\Invoke-Elevated.ps1. The switch itself is never
# created here. Only a guest whose adapter uses DHCP is moved.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [string]$SwitchName,
    [string]$CameraAddress,
    [ValidateRange(1,65535)][int]$CameraPort = 80,
    [ValidateRange(10,600)][int]$TimeoutSeconds = 120,
    [switch]$NoPark
)
$ErrorActionPreference='Stop'
$exitCode=1
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    Assert-VMAdministrator
    $fromSetting=-not $SwitchName
    if ($fromSetting) {
        $SwitchName=Get-VMSetting 'Camera switch' -AllowEmpty
        if (-not $SwitchName) { throw "The setting 'Camera switch' is empty. It names an external virtual switch on the network of the lab cameras; fill it in in $(Get-VMSettingsPath). If the host has no such switch, the user creates it (see the skill); never create one yourself." }
    }
    $switch=@(Get-VMSwitch | Where-Object Name -EQ $SwitchName)
    if (-not $switch.Count) { throw "There is no virtual switch named '$SwitchName'. The host has: $((Get-VMSwitch | ForEach-Object Name) -join ', ')." }
    if ($fromSetting -and [string]$switch[0].SwitchType -ne 'External') { Write-Warning "'$SwitchName' is an $($switch[0].SwitchType) switch, not External: the guest will not reach the cameras' network through it." }
    $vm=Get-VMUseVM $Name
    if ($vm.Name -like '*Template*') { throw "'$($vm.Name)' is a template; templates keep their network." }
    $adapters=@(Get-VMNetworkAdapter -VM $vm)
    if ($adapters.Count -ne 1) { throw "'$($vm.Name)' has $($adapters.Count) network adapters; this script handles a VM with exactly one." }
    $adapter=$adapters[0]
    $previous=[string]$adapter.SwitchName
    $vm=Start-VMUseVM -VM $vm -NoPark:$NoPark
    $cred=Get-VMUseCredential -VM $vm

    # The guest's IPv4 addresses and whether it uses DHCP; with -Since only
    # addresses of leases obtained after that guest time, so a lease left
    # from the old switch never counts as the new one. Windows gives the lease
    # time in whole seconds, so Since is cut to the second as well.
    $readGuest={
        param($Since)
        if ($Since) { $Since=([datetime]$Since).AddTicks(-(([datetime]$Since).Ticks % [TimeSpan]::TicksPerSecond)) }
        $configs=@(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE')
        [pscustomobject]@{
            Now=Get-Date
            Dhcp=@($configs | Where-Object DHCPEnabled).Count -gt 0
            Addresses=@($configs | Where-Object { -not $Since -or ($_.DHCPEnabled -and $_.DHCPLeaseObtained -ge $Since) } |
                ForEach-Object { $_.IPAddress } | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' -and $_ -notlike '169.254.*' })
        }
    }
    $before=Invoke-VMGuestCommand -VMId $vm.Id -Credential $cred -Script $readGuest -Arguments @($null)
    if ($previous -eq $SwitchName) {
        Write-Host "'$($vm.Name)' is already on '$SwitchName'."
        $addresses=@($before.Addresses)
        if (-not $addresses.Count) { throw "'$($vm.Name)' is on '$SwitchName' but has no IPv4 address." }
    } else {
        if (-not $before.Dhcp) { throw "The guest's network adapter does not use DHCP; this script moves only DHCP guests. Nothing was changed." }
        Connect-VMNetworkAdapter -VMNetworkAdapter $adapter -SwitchName $SwitchName
        Write-Host "'$($vm.Name)' moved from '$previous' to '$SwitchName'."
        # Windows asks for a new lease when the link changes. A guest call can
        # fail while the network changes: try again until the deadline.
        $deadline=(Get-Date).AddSeconds($TimeoutSeconds)
        $addresses=@()
        while ($true) {
            try { $addresses=@((Invoke-VMGuestCommand -VMId $vm.Id -Credential $cred -Script $readGuest -Arguments @($before.Now) -TimeoutSeconds 30).Addresses) }
            catch { Write-Host "Guest not answering yet: $($_.Exception.Message)" }
            if ($addresses.Count) { break }
            if ((Get-Date) -ge $deadline) { throw "'$($vm.Name)' is now on '$SwitchName', but the guest got no new DHCP lease within $TimeoutSeconds seconds. Check that the switch's network has DHCP; SwitchName='$previous' moves it back." }
            Start-Sleep -Seconds 5
        }
    }
    Write-Host "Guest IPv4:  $($addresses -join ', ') (before: $(if (@($before.Addresses).Count) { @($before.Addresses) -join ', ' } else { 'none' }))"

    if ($CameraAddress) {
        # A fresh address can still be tentative: try for about 20 seconds.
        $reached=$false
        $until=(Get-Date).AddSeconds(20)
        while (-not $reached -and (Get-Date) -lt $until) {
            try {
                $reached=[bool](Invoke-VMGuestCommand -VMId $vm.Id -Credential $cred -Arguments @($CameraAddress,$CameraPort) -Script {
                    param($Address,$Port)
                    $client=New-Object Net.Sockets.TcpClient
                    try { $client.ConnectAsync($Address,$Port).Wait(5000) -and $client.Connected } catch { $false } finally { $client.Dispose() }
                })
            } catch { $reached=$false }
            if (-not $reached) { Start-Sleep -Seconds 3 }
        }
        if (-not $reached) { throw "'$($vm.Name)' is on '$SwitchName' with address $($addresses[0]), but the guest does not reach ${CameraAddress}:$CameraPort (an HTTPS-only camera needs CameraPort=443)." }
        Write-Host "Camera:      the guest reaches ${CameraAddress}:$CameraPort."
    }
    if ($NoPark) { Write-Host 'Parking:     cancelled; the VM keeps running.' }
    else { Write-Host ("Parking:     at {0:HH:mm} unless the VM is used." -f (Register-VMUsePark -VM $vm)) }
    Write-Host "CAMERA NETWORK READY: '$($vm.Name)' on '$SwitchName', address $($addresses[0])"
    $exitCode=0
} catch { Write-Host "CAMERA NETWORK FAILED: $($_.Exception.Message)" }
exit $exitCode
