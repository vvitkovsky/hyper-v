---
name: vm-use
description: Use for Hyper-V test VM inventory, resources, task ownership, guest health, commands, files, console control, evidence, parking, timed holds, network interruption tests, GPU sharing, named checkpoints, reset and deletion. Entry point for the other vm-* skills.
---

# Hyper-V test VMs

Start here whenever a session involves a Hyper-V test VM. The scripts do the
work; run them rather than writing the steps yourself.

`<skills>` below is the folder that holds this skill's folder. The vm-* skills
are installed side by side and call each other's scripts.

## Which skill

| Task | Skill |
|---|---|
| List VMs, work in a VM, console, screenshots, parking, reset, delete | this one |
| Assign a task, check health, hold, repair parking, checkpoint or disconnect a guest | [Local VM management](references/management.md) |
| Save or check an account (Windows or VMS) | `vm-secrets` |
| Create a test VM from a template | `vm-create-test` |
| Give a test VM the host's GPU | this one, [GPU](references/gpu.md) |
| Create a VM from a Windows ISO | `vm-create-new` |
| Create, adopt or unregister a template with nightly updates | `vm-create-template` |
| Bind a VMS license to a VM | `vm-vms-license` |
| Install VMS in a test VM | `vm-vms-install-v9`, `vm-vms-install-v10` |
| Sign in to VMS applications, add a virtual camera | `vm-vms-use-v9`, `vm-vms-use-v10` |
| Test VMS with a real lab camera (camera network) | `vm-vms-use-camera` |
| Record a video of a VM's screen | `vm-recording` |

## Run every VM operation through the wrapper

For an assigned VM, pass the task's `-Work` to **the wrapper** on every
call, including calls to other skills. One key covers all steps. New ticket
VMs use their ticket key by default. Check the overview first. Only use
the recorded key when resuming that work. If it belongs to another task,
stop and ask its owner. Respect busy refusals even on the same task.
A work key identifies a task. If a parent workflow assigns VM turns,
verify the current operator and turn before each call and after waits.

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<script.ps1>' -Parameters @{ Name='...' }
```

It runs the script elevated in Windows PowerShell 5.1, streams its output and
returns its exit code. Unless the session is already elevated, tell the user
first that Windows will show a UAC prompt; it must be approved as the same
Windows user, because settings and accounts are read from that user's
profile. Work on a VM's desktop costs one prompt per call: before a task with
many desktop steps, tell the user roughly how many to expect.

- Several scripts in one call need one prompt and stop at the first failure:
  `-Steps @(@{ScriptPath='...';Parameters=@{...}}, @{ScriptPath='...'})`.
  Each step starts with a line `=== step N of M, <script> ===`.
- The first line gives this invocation's unique log path. An explicit
  `-LogPath` overwrites that file. Never share it between runs.
  Run long work in the background and
  read that log. A run has ended when the log ends with the script's result
  line (the capitalised line each skill names), with `STOPPED: step N of M
  ...` or with `FAILED: <reason>`; otherwise it is still running, so do not
  start it again.
- Go by the result line. The exit codes the skills name are the script's;
  append `; $LASTEXITCODE` to the call to see it.
- Exit code 1223 with `NOT STARTED` means the prompt was declined or timed
  out: ask the user before retrying.
- Scripts ask no questions. Use absolute paths inside `-Parameters`; the
  wrapper checks parameter names before it asks for elevation.

## Look first

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-use\scripts\Show-VMs.ps1'
```

Put it first in the `-Steps` of your first real call instead of spending a
prompt on it alone, unless you need its answer to choose that call. Lists
templates with their last nightly run and whether each is ready to copy, the
other VMs with state and pending parking, free disk space and memory,
the settings and the names of the saved accounts. Use the VM the user
named. If the choice is unclear, show the options and ask.

## Keep automatic parking armed

- Start guest work with `Start-VMUseVM`. Leave the 10-minute timer armed
  during long runs and between calls. The scheduled task postpones parking
  while the script holds the VM lock.
- Prefer a [timed hold](references/management.md#parking) for an unattended
  run with a known duration. Use `-NoPark`, `NoPark=$true` or `Park-TestVM.ps1 -Cancel` only when the
  user explicitly asks to keep that VM running. This applies to every
  companion skill and temporary script. Cancellation lasts beyond the session.
- Before finishing, check the final `Show-VMs.ps1` overview. For guest work,
  pass `RepairParking=@($name)` for the VMs used in this task to recover
  failed, overdue or missing managed timers automatically. Omit it for
  read-only inventory. Append the overview to the last `-Steps` call when
  possible. If a failure skipped the overview, run it separately.
- Report each running test VM without a parking time. If your work left
  a timer disabled by mistake, [rearm it](references/use.md#parking) for
  10 minutes and verify the deadline. Leave unrelated VMs untouched and
  respect explicit requests to keep a VM running.

## Settings

Folders and defaults come from `~\.vm\settings.md`, which the scripts read
themselves and create with defaults on first use: OS images, VM folder,
template folder, default template, VMS builds, VMS license, camera clips, the
camera switch and VM hardware. Do not ask the user for a path that is in it, and change a value
only when they ask.

## Work in a VM

- [Working in a VM](references/use.md): guest commands, file copies, console
  sign-in, parking, shutdown.
- [Desktop helpers](references/desktop.md): screenshots, mouse and keyboard
  of the basic session. `Invoke-VMDesktop.ps1` runs a text file of such
  actions in one call, for one UAC prompt.
- [The host's GPU in a VM](references/gpu.md): `Set-VMGpu.ps1` adds or removes
  it; what it rules out (saved-state parking, checkpoints).
- [Resetting and deleting](references/reset-delete.md): `Reset-TestVM.ps1`
  and `Remove-TestVM.ps1`; each needs the user's explicit request for that VM.

## Scope

- Assigning or releasing existing VMs, creating or restoring a checkpoint
  and interrupting a guest network each require the user's request for
  that VM. A health check never authorizes a restart or repair.

- Creating a VM, installing software in one, running tests in one, restoring
  a checkpoint and deleting one each need the user's request for that step.
  When a task calls for one the user has not asked for, say what you propose
  and wait.
- Templates are copy sources. Never start, change or restore one; they are
  created, registered and unregistered only through `vm-create-template` on
  the user's request. Leave VMs the task is not about alone.
- Never ask for a password in chat, and keep credentials, guest passwords and
  license contents out of chat, command lines, logs and repositories.
- Report script refusals and partial results as they are; do not work around
  a refusal with raw Hyper-V commands.
