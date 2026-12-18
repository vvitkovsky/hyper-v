#Requires -Version 5.1
# Read-only overview for planning a new VM: the templates that can be copied,
# every other VM on this host and the free space. Only -RepairParking makes changes.
# Run through Invoke-Elevated.ps1.
[CmdletBinding()]
param([string[]]$RepairParking=@())
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'VM-Use.ps1')

$templates=@(Get-VMUseTemplates)
Write-Host 'TEMPLATES (VMs with "Template" in the name, or with nightly updates; pass the name as -TemplateName)'
if (-not $templates.Count) { Write-Host '  none: create one with the vm-create-template skill first.' }
foreach ($template in $templates) {
    $nightly=if ($template.Installed) { "nightly update $($template.NightlyUpdate)" } else { 'no nightly update' }
    Write-Host ("  {0}" -f $template.Name)
    Write-Host ("      state {0}, checkpoint '{1}', {2}, {3} GB on disk" -f $template.State,$template.Checkpoint,$nightly,$template.SizeGB)
    if ($template.Installed) {
        $last=$template.LastRun
        $line=if (-not $last) { 'no nightly run yet' }
            elseif ($last.State -eq 'Checked') { "no nightly run yet (registered {0:yyyy-MM-dd HH:mm}, start-up check passed)" -f $last.Started }
            else { "last nightly run {0:yyyy-MM-dd HH:mm}: {1}{2}" -f $last.Started,$last.State,$(if ($last.State -ne 'Succeeded' -and $last.Message) { " - $($last.Message)" }) }
        Write-Host "      $line"
    }
    if ($template.Ready) { Write-Host '      ready to copy' }
    else { Write-Host "      NOT READY: $($template.Problems)" }
}

Write-Host ''
Write-Host 'OTHER VMS'
$others=@(Get-VM | Where-Object { $_.Id -notin @($templates | ForEach-Object Id) } | Sort-Object Name)
if (-not $others.Count) { Write-Host '  none' }
$gpuCount=0
$repairFailed=$false
foreach ($requested in $RepairParking) {
    if (@($others | Where-Object Name -EQ $requested).Count -ne 1) { throw "Expected one test VM named '$requested'." }
}
foreach ($vm in $others) {
    $checkpoints=(@(Get-VMSnapshot -VM $vm | ForEach-Object Name) -join ', ')
    $macs=(@(Get-VMNetworkAdapter -VM $vm | ForEach-Object { "$($_.MacAddress)$(if (-not $_.DynamicMacAddressEnabled) { ' static' })" }) -join ', ')
    $state=[string]$vm.State
    if ($state -eq 'Saved') { $state='Saved (parked)' }
    Write-Host ("  {0}" -f $vm.Name)
    try {
        $status=Get-VMUseParkingStatus $vm
        if ($vm.Name -in $RepairParking -and $status.Problem) {
            $repaired=Repair-VMUseParking $vm
            if ($repaired) { Write-Host "      repaired $($status.Problem), next run $repaired" }
            $status=Get-VMUseParkingStatus $vm
            if ($status.Problem) { $repairFailed=$true }
        }
        if ($status.Next) { $state+=", parks at $($status.Next.ToString('HH:mm')) unless used" }
        $policy=$status.State
        if ($policy.Work) { Write-Host "      work $($policy.Work)" }
        if ($policy.LastUse) { Write-Host "      last use $(Get-VMUseLocalTime $policy.LastUse)" }
        if ($status.Held) {
            $until=Get-VMUseLocalTime $policy.Until
            Write-Host "      hold until $until ($([math]::Ceiling(($until-(Get-Date)).TotalMinutes)) min): $($policy.Reason)"
        }
        if ($policy.Mode -eq 'Keep') { Write-Host "      intentionally unarmed: $($policy.Reason)" }
        if ($status.Problem) { Write-Warning "$($vm.Name): $($status.Problem)" }
        if ($status.LastResult) { Write-Host "      last parking log: $($status.LastResult)" }
    } catch {
        Write-Warning "Parking status for '$($vm.Name)': $($_.Exception.Message)"
        if ($vm.Name -in $RepairParking) { $repairFailed=$true }
    }
    Write-Host ("      RAM {0:N1} GB assigned, {1:N1} GB startup" -f ($vm.MemoryAssigned/1GB),($vm.MemoryStartup/1GB))
    Write-Host ("      state {0}, checkpoints: {1}, {2} GB on disk, MAC {3}" -f $state,$(if ($checkpoints) { $checkpoints } else { 'none' }),[math]::Round((Get-VMUseDiskBytes $vm)/1GB,1),$macs)
    if (Test-VMUseGpu $vm) { $gpuCount++; Write-Host "      has a share of the host's GPU: parking shuts it down, no checkpoints" }
    if (Test-Path -LiteralPath (Get-VMUseNetworkPath $vm)) { Write-Warning 'Network recovery pending. Check Set-VMTestNetwork.ps1 -Restore.' }
    Write-Host ("      folder {0}, id {1}" -f $vm.ConfigurationLocation,$vm.Id)
}

Write-Host ''
Write-Host 'FREE SPACE'
foreach ($drive in [IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady }) {
    Write-Host ("  {0} {1:N1} GB free of {2:N1} GB" -f $drive.Name,($drive.AvailableFreeSpace/1GB),($drive.TotalSize/1GB))
}
$memory=Get-CimInstance Win32_OperatingSystem
Write-Host "  Test VMs with a GPU partition: $gpuCount"
Write-Host ("  Host memory: {0:N1} GB free of {1:N1} GB" -f ($memory.FreePhysicalMemory/1MB),($memory.TotalVisibleMemorySize/1MB))

Write-Host ''
Write-Host "SETTINGS ($(Get-VMSettingsPath))"
foreach ($name in 'VM folder','Template folder','Default template','OS images','VMS builds','VMS license','Camera clips','Camera switch') {
    Write-Host ("  {0,-17} {1}" -f $name,(Get-VMSetting $name -AllowEmpty))
}
Write-Host ''
Write-Host 'SAVED ACCOUNTS (vm-secrets; names and user names, no passwords)'
$secrets=@(Get-VMSecretList)
if (-not $secrets.Count) { Write-Host '  none: have the user save vm-default with vm-secrets\scripts\Set-VMSecret.ps1' }
foreach ($secret in $secrets) { Write-Host ("  {0,-34} user {1}" -f $secret.Name,$secret.UserName) }
if ($repairFailed) { Write-Host 'PARKING REPAIR INCOMPLETE'; exit 1 }
exit 0
