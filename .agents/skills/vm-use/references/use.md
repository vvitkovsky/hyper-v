# Working in a VM

Work inside a VM goes through PowerShell Direct, which needs no network. Write
a script outside the repositories that loads the helpers, save it as ASCII
(Windows PowerShell 5.1 reads a file without a byte order mark as ANSI), and
run it through `Invoke-Elevated.ps1`:

```powershell
$ErrorActionPreference = 'Stop'
. '<skills>\vm-use\scripts\VM-Use.ps1'
$vm = Get-VMUseVM 'Windows 11 Test'                 # exactly one VM with this name
$vm = Start-VMUseVM -VM $vm                         # starts or resumes it, arms parking
$cred = Get-VMUseCredential -VM $vm                 # the saved Windows administrator

Invoke-Command -VMId $vm.Id -Credential $cred -ScriptBlock { Get-Service 'VMS*' }

$session = New-PSSession -VMId $vm.Id -Credential $cred
Copy-Item -ToSession $session -Path 'C:\Temp\build\*' -Destination 'C:\Temp\' -Recurse
Copy-Item -FromSession $session -Path 'C:\ProgramData\<app>\Logs\*' -Destination 'C:\Temp\vm-logs' -Recurse
Remove-PSSession $session
```

- Begin guest work with `Start-VMUseVM`, whatever state the VM is in. It
  starts the VM from Off, resumes it when parked or paused, marks it as in use
  while the script runs and arms the parking countdown. Follow the
  [parking rules](../SKILL.md#keep-automatic-parking-armed) in custom scripts too.
- Address the VM by `$vm.Id` after resolving it, never by name again.
- `VM-Use.ps1` also loads `Get-VMSetting`, `Get-VMSecret` and:
  - `Invoke-VMGuestCommand -VMId $vm.Id -Credential $cred -Script { ... }
    [-Arguments @(...)] [-TimeoutSeconds 60]`: a guest command with a
    timeout (not `-ScriptBlock` and `-ArgumentList` as for `Invoke-Command`);
  - `Wait-VMGuest -VMId $vm.Id -Credential $cred -Deadline <datetime>
    [-PreviousBoot <boot time>]`: waits for Windows, after a restart for a
    new boot;
  - `Send-VMUseKey -VM $vm -KeyCode 0x52 -Hold 0x5B` (Win+R) and
    `Send-VMUseText -VM $vm -Text '...'` (printable ASCII only).
- `Get-VMUseCredential` tries the accounts of the secrets file in this order:
  `vm:<VM name>`, `vm:<template it was copied from>`, `vm-default`, then the
  other `vm:*` entries and the accounts saved for the templates' nightly
  updates. `-SecretName` uses one entry only. When it reports that no saved
  account works, tell the user and stop: the `vm-secrets` skill saves one. Do
  not guess accounts and never print a credential.
- Do not assume the VM can reach network shares; copy what it needs from the
  host. For large files, `Copy-VMFile -VM $vm -SourcePath <host file>
  -DestinationPath <guest path> -CreateFullPath -FileSource Host` is faster
  than a session copy.
- Shut down with `Stop-VMUseGuest -VM $vm -Credential $cred`. Never turn a VM
  off forcibly.
- Bring logs and results back to the host, outside the repositories, before a
  restore or a delete.

## The console

PowerShell Direct does not sign anybody in on the VM's screen. For work that
needs the desktop (a program with a window, a screenshot, a recording, or
someone watching in Hyper-V's basic session), sign in on the console first:

```powershell
$user = Connect-VMUseConsole -VM $vm -Credential $cred
```

`New-TestVM.ps1` and the VMS install scripts already do this unless told
`NoSignIn`. The helper returns the console user; when Windows already reports
one it returns at once, also when the desktop is locked. Before sending input,
check the account, that the desktop is unlocked and which window has the
focus. Use [Desktop helpers](desktop.md) for screenshots, the mouse and
video, `Send-VMUseKey` for shortcuts and `Send-VMUseText` for text.

If Windows shows its privacy settings page at the first console sign-in of an
old template's account, leave it for the user and tell them; VMs made by
`vm-create-new` do not show it.

## Application accounts

Applications in a VM have their own accounts, separate from Windows. They are
saved by name with `vm-secrets` and read inside a script only:

```powershell
$app = Get-VMUseAppCredential          # entry vms-default; -SecretName for another
```

Type them on the console with `Send-VMUseText -VM $vm -Text $app.UserName` and
`$app.GetNetworkCredential().Password`. Never print them, put them in a
command line or a log, or write them to a file. The VMS sign-in steps are in
`vm-vms-use-v9` and `vm-vms-use-v10`.

## Network for lab cameras

A test with a real lab camera needs the VM on the host's external switch
(setting `Camera switch`): see `vm-vms-use-camera`.

## Parking

A running VM holds host memory. A test VM that nobody uses is **parked**: its
state is saved to disk, the memory is freed, and the next `Start-VMUseVM`
resumes it where it was, programs still running. A one-time scheduled task per
VM (`VMUsePark-<VM ID>`, running as SYSTEM) does it, so no agent session has
to be open.

- `Start-VMUseVM` arms the countdown: 10 minutes (`-ParkAfterMinutes`). While
  a script that called it is still running at that time, parking is postponed
  by the same interval, so long work is not interrupted.
- Finish a script with `Register-VMUsePark -VM $vm` to restart the countdown
  from the end of your work.
- `Park-TestVM.ps1` parks a VM at once, schedules parking (`AfterMinutes`) or
  cancels it (`Cancel=$true`); `ShutDown=$true` shuts Windows down instead of
  saving the state:

  ```powershell
  & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-use\scripts\Park-TestVM.ps1' -Parameters @{ Name='Windows 11 Test'; AfterMinutes=10 }
  ```

  Exit 0 with one sentence saying what happened (parked, will be parked at,
  cancelled, nothing to park, no parking was pending); exit 1 and
  `PARK FAILED: <reason>`, for example when another script is using the VM.

- For a bounded test use a [timed hold](management.md#parking). Only
  disable parking when the user explicitly asks to keep this VM
  running. For a running VM, use `Park-TestVM.ps1` with `Cancel=$true`.
  For a saved or stopped VM, use `Start-VMUseVM -VM $vm -NoPark`.
  Then check that the overview shows it Running with no parking time, and
  say so. Pass `NoPark=$true` to later calls that support it while the
  request applies. A normal start refuses to override an indefinite hold.
  For scripts without `NoPark`, agree on a timed hold or release first.
- When the user releases a running VM, rearm parking with `AfterMinutes=10` as
  shown above. Closing the session never restores a cancelled timer.
- Report the final state and parking time, or that parking was cancelled. The
  overview shows `Saved (parked)` and pending parking times; a scheduled
  parking writes a line to `Park.log` in the VM's folder.
- A VM with the host's GPU ([gpu.md](gpu.md)) is shut down when it is parked,
  because Hyper-V cannot save its state.
- A parked VM has a saved state. Restoring a checkpoint and deleting the VM
  both discard it. Templates are never parked.
