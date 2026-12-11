#Requires -Version 5.1
#Requires -PSEdition Desktop
# Licenses a test VM for VMS: re-signs the license template for the VM's MAC
# address, makes that address static so the license stays valid, keeps a copy
# as License.lic in the VM's folder on the host and writes it into the VM,
# where the product reads it:
#   v9   C:\Program Files\DVMS\Licenses\License.lic
#   v10  C:\Program Files\Mirasys VMS\Licenses\License.lic
# The folder is created when VMS is not installed yet, so this runs before the
# installation.
#
#   -Name <vm> -Product v9|v10
#   -LicensePath <file>   default: the "VMS license" setting
#   -HostOnly             make the host copy only; the VM is not started
#
# A dynamic MAC address can only be made static while the VM is Off. A VM that
# is running with a dynamic address is shut down for that and started again;
# the script says so. Run through vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [Parameter(Mandatory=$true)][ValidateSet('v9','v10')][string]$Product,
    [string]$LicensePath,
    # The signing keys are read from this repository in Azure DevOps.
    [string]$LegacyRepositoryUrl = 'https://mirasys.visualstudio.com/ADV/_git/legacy',
    [string]$LegacyBranch = 'main',
    [switch]$HostOnly
)
$ErrorActionPreference='Stop'
$exitCode=1
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    . (Join-Path $PSScriptRoot 'VMS-License.ps1')
    Assert-VMAdministrator
    $guestLicense=if ($Product -eq 'v9') { 'C:\Program Files\DVMS\Licenses\License.lic' } else { 'C:\Program Files\Mirasys VMS\Licenses\License.lic' }

    $vm=Get-VMUseVM $Name
    if ($vm.Name -like '*Template*' -or @(Get-VMUpdateInstallations -BaseDirectory $VMTemplateBase | Where-Object VMId -EQ $vm.Id).Count) { throw "'$Name' is a template; licenses are made for test VMs only." }
    if (-not $LicensePath) { $LicensePath=Get-VMSetting 'VMS license' }
    if (-not (Test-Path -LiteralPath $LicensePath -PathType Leaf)) { throw "License template not found: $LicensePath. Ask the user for a license file, then put its path in the ""VMS license"" setting ($(Get-VMSettingsPath)) or pass -LicensePath." }
    $LicensePath=(Resolve-Path -LiteralPath $LicensePath).ProviderPath
    $keys=Get-VMSLicenseKeys -RepositoryUrl $LegacyRepositoryUrl -Branch $LegacyBranch
    Write-Host "License keys read from $($keys.Source)."
    $license=Read-VMSLicense -Path $LicensePath -PublicKey $keys.PublicKey
    if (-not $license.Macs.Count) { throw 'The license template has no MAC protection entry to bind to the VM.' }

    $adapters=@(Get-VMNetworkAdapter -VM $vm)
    if (-not $adapters.Count) { throw 'The VM has no network adapter, so the license cannot be bound to a MAC address.' }
    if ($adapters.Count -gt 1) { Write-Warning "The VM has $($adapters.Count) network adapters; the license uses '$($adapters[0].Name)'." }
    if ($adapters[0].MacAddress -match '^0+$') { throw "Hyper-V has not given '$Name' a MAC address yet. Start the VM once, then run this again." }
    $mac=ConvertTo-LicenseMac $adapters[0].MacAddress
    if ($adapters[0].DynamicMacAddressEnabled) {
        # A dynamic address can change when the VM is moved or imported, which
        # would invalidate the license. Keep the assigned address fixed instead.
        $state=[string](Get-VM -Id $vm.Id).State
        if ($state -ne 'Off') {
            Write-Host "'$Name' is $state with a dynamic MAC address; shutting Windows down to make the address static..."
            $vm=Start-VMUseVM -VM $vm
            Stop-VMUseGuest -VM $vm -Credential (Get-VMUseCredential -VM $vm)
        }
        Set-VMNetworkAdapter -VMNetworkAdapter (Get-VMNetworkAdapter -VM (Get-VM -Id $vm.Id))[0] -StaticMacAddress ($mac -replace '-','')
        Write-Host "MAC address $mac is now static."
    }
    $signed=Set-VMSLicenseMac -Xml $license.Xml -MacAddress $mac -PrivateKey $keys.PrivateKey -PublicKey $keys.PublicKey
    $vm=Get-VM -Id $vm.Id
    $hostLicense=Join-Path $vm.ConfigurationLocation 'License.lic'
    [IO.File]::WriteAllText($hostLicense,$signed.Code,(New-Object Text.UTF8Encoding($false)))
    Write-Host "License bound to MAC $mac and verified: $hostLicense"

    $inGuest='not written (-HostOnly)'
    if (-not $HostOnly) {
        $vm=Start-VMUseVM -VM $vm
        $credential=Get-VMUseCredential -VM $vm
        Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Arguments @($signed.Code,$guestLicense) -Script {
            param($Code,$Path)
            New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
            [IO.File]::WriteAllText($Path,$Code,(New-Object Text.UTF8Encoding($false)))
        } | Out-Null
        $inGuest=$guestLicense
    }
    Write-Host ''
    Write-Host "VMS LICENSE READY: $Name ($Product)"
    Write-Host "  MAC:       $mac (static)"
    Write-Host "  Template:  $LicensePath"
    Write-Host "  Host copy: $hostLicense"
    Write-Host "  In the VM: $inGuest"
    Write-Host "  VM state:  $((Get-VM -Id $vm.Id).State)"
    $exitCode=0
} catch { Write-Host "VMS LICENSE FAILED: $($_.Exception.Message)" }
exit $exitCode
