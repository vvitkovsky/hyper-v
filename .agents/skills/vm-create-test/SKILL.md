---
name: vm-create-test
description: Create a Hyper-V test VM as a copy of a template VM - a clean Windows machine for testing, named for a ticket, started, signed in and ready to use, on request with the host's GPU. Use when the user asks for a test VM, a clean VM, or a VM for a ticket. VMS is installed afterwards with vm-vms-license and vm-vms-install-v9 or v10.
---

# Create a test VM from a template

One script copies a template's `clean` checkpoint to a VM of its own, gives
Windows a computer name, starts it, signs in on the console and arms parking.
Create a VM only when the user asks for one.

`<skills>` is the folder that holds this skill's folder. Read `vm-use` first:
its wrapper, log and scope rules apply here.

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-create-test\scripts\New-TestVM.ps1' -Parameters @{
    TemplateName = 'Windows Server 2025 Template'
    Ticket       = 'MS-10361'
}
```

Tell the user a UAC prompt will appear. A copy takes a few minutes.

The plan reports estimated startup RAM and disk needs, including the
temporary boot to rename Windows. Report capacity warnings before creating.
`Ticket` assigns the copy to that work unless the wrapper has an explicit
`-Work` key. For all later calls, pass the same key to `Invoke-Elevated.ps1`
as described in [vm-use](../vm-use/references/management.md#ownership).
Without either key the VM starts unassigned.

| Parameter | Meaning |
|---|---|
| `TemplateName` | default: the `Default template` setting. `Show-VMs.ps1` (vm-use) lists the templates and whether each is ready |
| `Ticket` | Jira key; the VM becomes `<template name with Test for Template> <key>`, computer name like `WS2025-MS10361` |
| `Label` | extra word in the name, for example a build |
| `Name`, `ComputerName` | override the generated ones; a name must not contain `Template`. A long `Name` gives the computer name of the template's short form and the name's last word (`WS2025-E2E`) |
| `Destination` | the VM's own folder; default `<VM folder setting>\<name>` |
| `NoStart` | leave the copy Off |
| `NoSignIn` | start it without signing in on the console |
| `Plan` | print the chosen names, folder and free space and change nothing |

- Exit 0 and `TEST VM READY`: report the name, state and parking time it
  printed.
- Exit 1, `NEW VM FAILED`: no ready VM; report the reason. When it says the
  VM was created, the copy was left for inspection: delete it with vm-use
  (`Remove-TestVM.ps1`) only after the user agrees. A template that is
  running its nightly update or is not ready cannot be copied; wait or pick
  another.
- Exit 2, `VM CREATED, BUT NOT READY`: the copy exists but a later step
  failed; report what it said.
- If a VM with that name exists, ask whether to use it instead.
- No template yet for the Windows wanted: ask the user whether to make a
  template (`vm-create-template`, reusable, updated nightly) or a single VM
  from the ISO (`vm-create-new`). Both take one to three hours.

The Windows account of the copy is its template's; `Get-VMUseCredential`
finds it. Continue with `vm-use` to work in the VM.

When the user wants the host's GPU in the VM, add `Set-VMGpu.ps1` as a second
step of the same call: vm-use `references/gpu.md` has the command and what a
GPU rules out. A GPU is added to the test VM, never to its template.
