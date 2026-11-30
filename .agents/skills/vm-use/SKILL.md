---
name: vm-use
description: Use for Hyper-V test VM work in any session, including listing VMs, running guest commands, copying files, using the console, parking or resuming a VM, creating a clean or DVMS test VM, restoring a checkpoint, and deleting a test VM.
---

# Hyper-V test VMs

Use this skill whenever a session involves a Hyper-V test VM. Run the
commands from the root of the `hyper-v` checkout, including when the task
started in another repository.

## Choose the operation

- **Inspect or select a VM.** The read-only overview lists templates, test VMs,
  states, pending parking times and host capacity. For work on an existing VM,
  use the one the user named or already selected. When the target is unclear,
  show the choices and ask which VM to use.

  ```powershell
  .\.agents\skills\vm-use\scripts\Invoke-Elevated.ps1 -ScriptPath .\.agents\skills\vm-use\scripts\Show-VMs.ps1
  ```

- **Work in an existing VM.** Read [Working in a VM](references/use.md) for
  PowerShell Direct commands, file transfers, console sign-in, VMS accounts,
  parking, resuming and shutdown. Honor a request to keep the VM running on
  subsequent calls as well.
- **Use the Windows desktop in a basic session.** By default, creation starts
  Windows and signs in on the VM console using the saved template credential.
  For an existing VM, follow [basic-session sign-in](references/use.md#the-console)
  before sending input to an application. Use [Desktop helpers](references/desktop.md)
  to inspect a PNG, move or click the mouse, drag, scroll or record a demonstration.
- **Create a VM.** Read [Creating a test VM](references/create.md) and use
  `New-TestVM.ps1`. A request for a VM defaults to clean Windows. Create a
  DVMS v9 or v10 copy only when requested. Pass the ticket key when given.
  Report the resulting state and stop after creation.
- **Restore or delete.** Read [Resetting and deleting a VM](references/reset-delete.md).
  Each operation needs the user's explicit request for the selected VM. The
  initial checkpoint of a DVMS copy predates its software installation.

## Run VM operations through the wrapper

```powershell
.\.agents\skills\vm-use\scripts\Invoke-Elevated.ps1 -ScriptPath <script.ps1> -Parameters @{ Name='...' }
```

The wrapper runs the script in Windows PowerShell 5.1. From an elevated
session it reuses the caller's console. Otherwise, tell the user before each
call that Windows will show a UAC prompt. After approval, the elevated
PowerShell console stays hidden. Group the work for one step into one call.

- The first output line gives the log path. The wrapper streams the script's
  output and returns its exit code. Follow that log for long-running work.
  If the caller times out, check whether the run is still active before retrying.
- Exit code 1223 with `NOT STARTED` means the launch failed. Check the reason
  printed by Windows. If consent was declined or timed out, ask the user
  before retrying.
- Scripts run non-interactively. Supply their required inputs and use absolute
  paths inside `-Parameters`. The wrapper checks parameter names before launch.
  If the caller is sandboxed, use its approval mechanism to run the wrapper
  on the host.

## Scope

Creating a VM, installing software in one and running tests in one each need
the user's request for that step. If a task calls for an installation or test
the user hasn't requested, describe the proposed work and wait.

Use templates only as copy sources. Leave other VMs alone. Report script
refusals and partial results. Keep credentials, guest passwords and license
contents out of chat, command lines, logs and repositories.
