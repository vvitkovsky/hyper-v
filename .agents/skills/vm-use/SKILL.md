---
name: vm-use
description: Use for any work with a Hyper-V test VM - listing VMs and templates, running commands or copying files in a VM, signing in on its console, screenshots, mouse and keyboard, parking and resuming, restoring a checkpoint, deleting a test VM. Entry point for the other vm-* skills, which create VMs and install and use VMS in them.
---

# Hyper-V test VMs

Start here whenever a session involves a Hyper-V test VM. The scripts do the
work; run them rather than writing the steps yourself.

`<skills>` below is the folder that holds this skill's folder. The vm-* skills
are installed side by side and call each other's scripts.

## Which skill

| Task | Skill |
|---|---|
| List VMs, work in a VM, console, screenshots, parking, restore, delete | this one |
| Save or check an account (Windows or VMS) | `vm-secrets` |
| Create a test VM from a template | `vm-create-test` |
| Create a VM from a Windows ISO | `vm-create-new` |
| Create, adopt or unregister a template with nightly updates | `vm-create-template` |
| Bind a VMS license to a VM | `vm-vms-license` |
| Install VMS in a test VM | `vm-vms-install-v9`, `vm-vms-install-v10` |
| Sign in to VMS applications, add a virtual camera | `vm-vms-use-v9`, `vm-vms-use-v10` |
| Record a video of a VM's screen | `vm-recording` |

## Run every VM operation through the wrapper

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<script.ps1>' -Parameters @{ Name='...' }
```

It runs the script elevated in Windows PowerShell 5.1, streams its output and
returns its exit code. Unless the session is already elevated, tell the user
first that Windows will show a UAC prompt.

- Several scripts in one call need one prompt and stop at the first failure:
  `-Steps @(@{ScriptPath='...';Parameters=@{...}}, @{ScriptPath='...'})`.
- The first output line is the log path. Run long work in the background and
  read that log. If the caller times out, check whether the run is still
  active before starting it again.
- Exit code 1223 with `NOT STARTED` means the prompt was declined or timed
  out: ask the user before retrying.
- Scripts ask no questions. Use absolute paths inside `-Parameters`; the
  wrapper checks parameter names before it asks for elevation.

## Look first

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-use\scripts\Show-VMs.ps1'
```

Lists templates and whether each is ready to copy, the other VMs with state
and pending parking, free disk space and memory, the settings and the names
of the saved accounts. Use the VM the user named; when it is unclear, show
the choices and ask.

## Settings

Folders and defaults come from `~\.vm\settings.md`, which the scripts read
themselves and create with defaults on first use: OS images, VM folder,
template folder, default template, VMS builds, VMS license, camera clips and
VM hardware. Do not ask the user for a path that is in it, and change a value
only when they ask.

## Work in a VM

- [Working in a VM](references/use.md): guest commands, file copies, console
  sign-in, parking, shutdown.
- [Desktop helpers](references/desktop.md): screenshots, mouse and keyboard
  of the basic session. `Invoke-VMDesktop.ps1` runs a text file of such
  actions in one call, for one UAC prompt.
- [Resetting and deleting](references/reset-delete.md): each needs the user's
  explicit request for that VM.

## Scope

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
