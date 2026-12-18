# Host-only state, scoped to the VM ID. No guest files, credentials or script text.
function Get-VMUseStatePath($VM) {
    Join-Path $VM.ConfigurationLocation ("VMUse-{0}.json" -f ([guid]$VM.Id))
}

function Read-VMUseState($VM) {
    $path=Get-VMUseStatePath $VM
    if (!(Test-Path -LiteralPath $path)) {
        return [pscustomobject]@{
            Id=[string]$VM.Id; Work=''; Mode='Unmanaged'; Reason=''; Until=0L
            LastUse=0L; Due=0L; Delay=10; Shutdown=$false
        }
    }
    $state=[IO.File]::ReadAllText($path) | ConvertFrom-Json
    if ($state.Id -ne [string]$VM.Id -or $state.Mode -notin 'Unmanaged','Auto','Hold','Keep' -or
        $state.Delay -lt 1 -or $state.Delay -gt 1440 -or $null -eq $state.Due -or $null -eq $state.Until) {
        throw "Invalid VM management state at $path. Inspect it before changing this VM."
    }
    $state
}

function Write-VMUseState($VM,$State) {
    # Caller holds the VM lock. Replace atomically so inventory never sees partial JSON.
    $path=Get-VMUseStatePath $VM
    $tmp=$path+'.'+[guid]::NewGuid().ToString('N')
    try {
        [IO.File]::WriteAllText($tmp,($State | ConvertTo-Json -Compress))
        # Windows PowerShell converts $null to an empty (invalid) backup path.
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($tmp,$path,[NullString]::Value) }
        else { [IO.File]::Move($tmp,$path) }
    } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
}

function Assert-VMUseTest($VM) {
    if ($VM.Name -like '*Template*' -or
        @(Get-VMUpdateInstallations -BaseDirectory $VMTemplateBase | Where-Object VMId -EQ $VM.Id).Count) {
        throw "'$($VM.Name)' is a template."
    }
}

function Assert-VMUseOwner($VM,$State) {
    if ($State.Work -and $State.Work -ne $global:VMUseWork) {
        throw "'$($VM.Name)' belongs to work '$($State.Work)'. Only when resuming that task, pass -Work to Invoke-Elevated.ps1. Otherwise ask its owner to release it."
    }
}

function Lock-VMUseTest($VM) {
    Assert-VMUseTest $VM
    if (!(Enter-VMUseLock $VM)) { throw "Another script is using '$($VM.Name)'. Wait for it to finish." }
    Get-VM -Id $VM.Id -ErrorAction Stop
}

function Set-VMUseWork($VM,[switch]$Release) {
    $current=Lock-VMUseTest $VM
    if (!$global:VMUseWork) { throw 'Supply -Work to Invoke-Elevated.ps1.' }
    $state=Read-VMUseState $current
    Assert-VMUseOwner $current $state
    if ($Release) {
        if (!$state.Work) { throw 'This VM is not assigned.' }
        $state.Work=''
    } else { $state.Work=$global:VMUseWork }
    Write-VMUseState $current $state
}

function Get-VMUseLocalTime([long]$Ticks) {
    [datetime]::new($Ticks,[DateTimeKind]::Utc).ToLocalTime()
}

function Get-VMUseSchedule($State,[datetime]$Now,[int]$Delay,[switch]$ReplaceHold) {
    $due=$Now.ToUniversalTime().AddMinutes($Delay).ToLocalTime()
    if (!$ReplaceHold -and $State.Mode -eq 'Hold' -and [long]$State.Until -gt $Now.ToUniversalTime().Ticks) {
        $until=Get-VMUseLocalTime $State.Until
        if ($until -gt $due) { $due=$until }
    } else {
        $State.Mode='Auto'; $State.Reason=''; $State.Until=0L
    }
    $State.Due=$due.ToUniversalTime().Ticks
    $State.Delay=$Delay
    $due
}

function Disable-VMUsePark($VM,[string]$Reason) {
    $current=Lock-VMUseTest $VM
    $state=Read-VMUseState $current
    if ($Reason) { $state.Reason=$Reason }
    elseif ($state.Mode -ne 'Keep') { $state.Reason='Explicit keep-running request' }
    $state.Mode='Keep'; $state.Due=0L; $state.Until=0L
    $state.LastUse=[datetime]::UtcNow.Ticks
    Write-VMUseState $current $state
    Unregister-VMUsePark -VM $current
}

function Get-VMUseParkingStatus($VM) {
    $state=Read-VMUseState $VM
    $name=Get-VMUseParkTaskName $VM
    $task=Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    $info=if ($task) { Get-ScheduledTaskInfo -TaskName $name -ErrorAction Stop }
    $now=Get-Date
    $hold=$state.Mode -eq 'Hold' -and $state.Until -gt $now.ToUniversalTime().Ticks
    $due=$info.NextRunTime
    $problem=$null
    if ($VM.State -in 'Running','Paused' -and $state.Mode -ne 'Keep') {
        if (!$task) { $problem='missing timer' }
        elseif ($task.State -eq 'Disabled') { $problem='disabled timer' }
        elseif ($task.State -ne 'Running') {
            if ($info.LastTaskResult -notin 0,267011,267009 -and $info.LastRunTime.Year -gt 2000 -and
                $info.LastRunTime.ToUniversalTime().Ticks -ge $state.LastUse) {
                $problem="last task failed ($($info.LastTaskResult))"
            } elseif (!$due -or $due -lt $now.AddMinutes(-1)) { $problem='overdue timer' }
        }
    }
    $last=Join-Path $VM.ConfigurationLocation 'Park.log'
    $result=if (Test-Path -LiteralPath $last -PathType Leaf) { Get-Content -LiteralPath $last -Tail 1 }
    [pscustomobject]@{
        State=$state; Next=$due; Problem=$problem; Held=$hold; LastResult=$result
        Repairable=($problem -and !$hold -and $state.Mode -in 'Auto','Hold' -and $state.Due -gt 0 -and
            (!$state.Work -or $state.Work -eq $global:VMUseWork))
    }
}

function Repair-VMUseParking($VM) {
    $current=Lock-VMUseTest $VM
    $status=Get-VMUseParkingStatus $current
    if (!$status.Repairable) { return }
    # Keep any longer deadline the user requested. Never immediately park on repair.
    $remaining=[math]::Ceiling(((Get-VMUseLocalTime $status.State.Due)-(Get-Date)).TotalMinutes)
    $delay=[math]::Max(10,[int]$remaining)
    Register-VMUsePark -VM $current -AfterMinutes $delay -ShutDown:$status.State.Shutdown
}
