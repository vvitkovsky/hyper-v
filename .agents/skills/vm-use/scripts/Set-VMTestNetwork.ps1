#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory,ParameterSetName='Cut')][Parameter(Mandatory,ParameterSetName='Restore')][string]$Name,
    [Parameter(Mandatory,ParameterSetName='Cut')][ValidateRange(10,3600)][int]$Seconds,
    [Parameter(ParameterSetName='Cut')][string]$AdapterName,
    [Parameter(Mandatory,ParameterSetName='Restore')][switch]$Restore,
    [Parameter(Mandatory,ParameterSetName='Scheduled')][guid]$VMId,
    [Parameter(Mandatory,ParameterSetName='Scheduled')][guid]$Token
)
$ErrorActionPreference='Stop'
$exitCode=1
$mutex=$null
try {
    . (Join-Path $PSScriptRoot 'VM-Use.ps1')
    $scheduled=$PSCmdlet.ParameterSetName -eq 'Scheduled'
    if ($scheduled) {
        if (![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) { throw 'Scheduled recovery runs as SYSTEM.' }
        $vm=Get-VM -Id $VMId -ErrorAction Stop
        Assert-VMUseTest $vm
    } else { $vm=Lock-VMUseTest (Get-VMUseVM $Name) }
    # The timeout must be able to restore a link while a long guest test holds the VM lock.
    $mutex=Enter-VMUpdateMutex -VMId $vm.Id -Network
    if ($scheduled -or $Restore) {
        if ($PSCmdlet.ShouldProcess($vm.Name,'Restore and verify original virtual switches')) {
            Complete-VMUseNetworkCut $vm $(if ($scheduled) { $Token.ToString('D') })
            Write-Host "NETWORK RESTORED: $($vm.Name)"
        }
    } else {
        $plan=@(Get-VMUseNetworkPlan $vm $AdapterName)
        if (!$plan.Count) { throw 'No connected adapter selected.' }
        if ($PSCmdlet.ShouldProcess($vm.Name,"Disconnect $($plan.Count) adapter(s) for $Seconds seconds")) {
            $until=Start-VMUseNetworkCut $vm $plan $Seconds
            Write-Host "NETWORK DISCONNECTED: $Name, automatic recovery due $until"
        }
    }
    $exitCode=0
} catch { Write-Host "NETWORK FAILED: $($_.Exception.Message)" }
finally { if ($mutex) { Exit-VMUpdateMutex $mutex } }
exit $exitCode
