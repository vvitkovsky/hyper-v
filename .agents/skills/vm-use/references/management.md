# Local VM management

Read [vm-use](../SKILL.md) first. Use its wrapper and tell the user about
UAC before running it. The examples use the actual skill folder and the
work key from the current task.

```powershell
$scripts = '<skills>\vm-use\scripts'
$run = "$scripts\Invoke-Elevated.ps1"
$name = 'Windows 11 Test MS-1234'
$work = 'MS-1234'
& $run -ScriptPath "$scripts\Show-VMs.ps1"
```

## Ownership

`-Work` belongs to the wrapper. Use a short ticket key or task name
(1-80 letters, digits, dots, underscores or hyphens, starting with a
letter or digit). It applies to every step, including temporary scripts.
A ticketed copy defaults to its ticket. Other copies and existing VMs can
be assigned explicitly. Use the same key across sessions working on that
task. On request, release with the current key before assigning a new one.

```powershell
& $run -Work $work -ScriptPath "$scripts\Set-VMWork.ps1" -Parameters @{Name=$name}
& $run -Work $work -ScriptPath "$scripts\Set-VMWork.ps1" -Parameters @{Name=$name; Release=$true}
```

A key coordinates work and is visible in inventory. Windows permissions
still control access. Ownership outlives parking and resets. The host
keeps it in `VMUse-<id>.json` beside the VM configuration. The VM mutex
prevents concurrent scripts even with the same key. On contention, wait
for the active operation to finish. Never release someone else's work
or edit the JSON to bypass a refusal.

## Parking

The normal 10-minute countdown runs independently of the session. For a
requested unattended test give a duration of 1-1440 minutes and a short
public reason. A hold schedules parking at expiry. Later use can extend
the deadline, never shorten the hold. A normal timer explicitly requested
through `AfterMinutes` releases either a timed hold or an indefinite
keep-running request. For the latter see [parking](use.md#parking).

```powershell
& $run -Work $work -ScriptPath "$scripts\Park-TestVM.ps1" -Parameters @{
    Name=$name; HoldMinutes=60; Reason='Recorder stability check' }
& $run -Work $work -ScriptPath "$scripts\Show-VMs.ps1" -Parameters @{RepairParking=@($name)}
```

Inventory alone changes nothing. It reports deadlines, remaining holds,
past parking results and task failures. Scheduled failures retry up to
three times. In the final inventory for guest work, name only the VMs
used. Recovery rechecks the lock and timer and gives at least 10 minutes.
It skips untracked timers, other work, active holds and intentional
cancellations. Report any remaining issue. For a VM with a GPU, parking
shuts Windows down.

## Health and capacity

```powershell
& $run -Work $work -ScriptPath "$scripts\Test-VMHealth.ps1" -Parameters @{Name=$name; MinFreeGB=5}
```

Checks state, parking, checkpoint disk chains, heartbeat, enabled
integration services, PowerShell Direct, pending Windows restarts,
guest disk space and IPv4 configuration. For a specific connectivity
check include both `Target` and `Port` for the expected TCP service.
No external probe runs by default. A stopped or saved VM stays that way.
Exit 0 means the checks passed, 1 means failure and 2 means warnings.
Report skips and warnings. Resolve prerequisites before continuing.

Inventory shows assigned and startup RAM, disk space and GPU partitions.
Check the resource estimate before creating or resuming a guest. Free
memory can change, and a saved VM can require more than its startup size.

## Checkpoints

```powershell
& $run -Work $work -ScriptPath "$scripts\Checkpoint-TestVM.ps1" -Parameters @{Name=$name}
& $run -Work $work -ScriptPath "$scripts\Checkpoint-TestVM.ps1" -Parameters @{
    Name=$name; Create='before-fix'; WhatIf=$true }
```

Only create a checkpoint on request. Check the preview and run without
`WhatIf` to create. Names must be unique. The original `clean` is reserved.
The checks reject GPU partitions, unsupported disks and low free space.
Reported sizes cover referenced disk files, which can overlap across
checkpoints. Disk chain validation cannot prove an application will
recover. Follow [restore approval and dry run](reset-delete.md#named-checkpoints)
before restoring. Preserve evidence outside the VM.

## Temporary network interruption

Only on request, choose one guest adapter by its exact unique name or
omit `AdapterName` to isolate all connected adapters on this test VM.
Use PowerShell Direct to observe the test. The host network stays intact.

```powershell
& $run -Work $work -ScriptPath "$scripts\Set-VMTestNetwork.ps1" -Parameters @{
    Name=$name; AdapterName='Network Adapter'; Seconds=60; WhatIf=$true }
```

Review scope, then omit `WhatIf` to disconnect for 10-3600 seconds.
The script saves adapter and switch IDs and schedules a one-time SYSTEM
reconnect before disconnecting anything. Leave this checkout available.
The scheduled task retries failures up to five times. A partial disconnect
attempts immediate recovery. To reconnect early or retry a failed recovery:

```powershell
& $run -Work $work -ScriptPath "$scripts\Set-VMTestNetwork.ps1" -Parameters @{Name=$name; Restore=$true}
```

Check the final inventory for pending recovery and run the health check
with the same TCP target used before the test. Restoring a switch alone
does not verify DHCP or application recovery. A renamed switch is resolved
by ID. A missing adapter or switch, or a manually reassigned adapter,
needs inspection. Keep the saved plan and report the failure.
