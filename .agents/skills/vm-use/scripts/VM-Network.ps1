# Preserve adapter identity and original switch IDs across a bounded network cut.
function Get-VMUseNetworkPath($VM) {
    Join-Path $VM.ConfigurationLocation ("VMNetwork-{0}.json" -f ([guid]$VM.Id))
}

function Assert-VMUseNetworkRestored($VM) {
    if (Test-Path -LiteralPath (Get-VMUseNetworkPath $VM)) {
        throw 'Restore the temporary network cut before changing the VM configuration.'
    }
}

function Get-VMUseNetworkPlan($VM,[string]$AdapterName) {
    $adapters=@(Get-VMNetworkAdapter -VM $VM)
    if ($AdapterName) {
        $adapters=@($adapters | Where-Object Name -EQ $AdapterName)
        if ($adapters.Count -ne 1) { throw 'Expected exactly one adapter with that name.' }
    }
    foreach ($nic in $adapters) {
        if (!$nic.SwitchName) { continue }
        if (!$nic.Id -or !$nic.SwitchId -or [guid]$nic.SwitchId -eq [guid]::Empty) { throw 'Adapter or switch ID missing.' }
        $switch=Get-VMSwitch -Id $nic.SwitchId -ErrorAction Stop
        [pscustomobject]@{Adapter=[string]$nic.Id; Switch=[string]$switch.Id}
    }
}

function Get-VMUseAdapter($VM,$Entry) {
    $matchesFound=@(Get-VMNetworkAdapter -VM $VM | Where-Object Id -EQ $Entry.Adapter)
    if ($matchesFound.Count -ne 1) { throw 'Adapter identity changed. Inspect the VM before recovery.' }
    $matchesFound[0]
}

function Restore-VMUseNetwork($VM,$Plan) {
    $errors=@()
    foreach ($entry in $Plan) {
        try {
            $nic=Get-VMUseAdapter $VM $entry
            if ($nic.SwitchName -and $nic.SwitchId -ne $entry.Switch) {
                throw 'Adapter was connected to another switch. Leaving it unchanged.'
            }
            if (!$nic.SwitchName) {
                $switch=Get-VMSwitch -Id ([guid]$entry.Switch) -ErrorAction Stop
                Connect-VMNetworkAdapter -VMNetworkAdapter $nic -VMSwitch $switch -ErrorAction Stop
            }
            $after=Get-VMUseAdapter $VM $entry
            if (!$after.SwitchName -or $after.SwitchId -ne $entry.Switch) { throw 'Original switch connection could not be verified.' }
        } catch { $errors+=$_.Exception.Message }
    }
    if ($errors.Count) { throw ($errors -join ' ') }
}

function Start-VMUseNetworkCut($VM,$Plan,[int]$Seconds) {
    $path=Get-VMUseNetworkPath $VM
    Assert-VMUseNetworkRestored $VM
    if (!$Plan.Count) { throw 'No connected adapter to disconnect.' }
    if ($VM.State -ne 'Running') { throw 'Network tests require a running VM.' }
    $token=[guid]::NewGuid().ToString('D')
    $until=(Get-Date).AddSeconds($Seconds)
    $state=[pscustomobject]@{VMId=[string]$VM.Id; Token=$token; Entries=@($Plan); Until=$until.ToUniversalTime().Ticks}
    $name="VMUseReconnect-$($VM.Id)"
    $action=New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument (
        '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}\Set-VMTestNetwork.ps1" -VMId {1} -Token {2}' -f $VMUseScripts,$VM.Id,$token)
    $trigger=New-ScheduledTaskTrigger -Once -At $until
    $principal=New-ScheduledTaskPrincipal -UserId SYSTEM -LogonType ServiceAccount -RunLevel Highest
    $settings=New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1)
    # Both the plan and the recovery task must exist before the first disconnect.
    [IO.File]::WriteAllText($path,($state | ConvertTo-Json -Depth 4))
    try {
        Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
    } catch { [IO.File]::Delete($path); throw }
    try {
        $task=Get-ScheduledTask -TaskName $name -ErrorAction Stop
        $next=(Get-ScheduledTaskInfo -TaskName $name -ErrorAction Stop).NextRunTime
        if ($task.State -ne 'Ready' -or !$next -or [math]::Abs(($next-$until).TotalSeconds) -gt 2) {
            throw 'Automatic reconnect timer could not be verified.'
        }
        foreach ($entry in $Plan) {
            $nic=Get-VMUseAdapter $VM $entry
            if ($nic.SwitchId -ne $entry.Switch -or (Get-Date) -ge $until) { throw 'Switch changed or test window expired.' }
            Disconnect-VMNetworkAdapter -VMNetworkAdapter $nic -ErrorAction Stop
            if ((Get-VMUseAdapter $VM $entry).SwitchName) { throw 'Adapter still connected.' }
        }
    } catch {
        $failure=$_.Exception.Message
        Complete-VMUseNetworkCut $VM $token
        throw "Disconnect failed. Original connections restored. $failure"
    }
    $until
}

function Complete-VMUseNetworkCut($VM,[string]$Token) {
    $path=Get-VMUseNetworkPath $VM
    if (!(Test-Path -LiteralPath $path)) {
        if ($Token) { return }
        throw 'No saved network plan. No switch was changed.'
    }
    $state=[IO.File]::ReadAllText($path) | ConvertFrom-Json
    if ($state.VMId -ne [string]$VM.Id -or !$state.Entries.Count) { throw 'Invalid recovery plan.' }
    if ($Token -and $state.Token -ne $Token) { return }
    Restore-VMUseNetwork $VM $state.Entries
    [IO.File]::Delete($path)
    Unregister-ScheduledTask -TaskName "VMUseReconnect-$($VM.Id)" -Confirm:$false -ErrorAction SilentlyContinue
}
