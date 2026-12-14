---
name: vm-create-template
description: Create a Hyper-V template VM from a Windows ISO and register a nightly Windows scheduled task that installs Windows updates and refreshes its "clean" checkpoint; also adopt an existing VM as a template, change its update time, compact its disk, or unregister it. Use when the user asks for a new template, for nightly updates of a template, for a smaller template, or when a template is reported as not registered. Test VMs are copied from templates with vm-create-test.
---

# Templates with nightly updates

A template is a VM that stays Off, has one checkpoint `clean` and is brought
up to date every night by a scheduled task (`HyperVNightlyUpdate-<VM ID>`,
running as SYSTEM): start, install every offered Windows update, restart as
needed, clean up, shut down, replace the checkpoint. Test VMs are copies of
that checkpoint.

`<skills>` is the folder that holds this skill's folder. Create, register or
unregister a template only when the user asks; never start, change or restore
one yourself. Read `vm-use` first: its wrapper, log and scope rules apply
here.

## Create a template

The user says which Windows; the place and time have defaults in the settings
file (`Template folder`, `Nightly update time`). Use what the user stated,
defaults for the rest, and show the plan:

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-create-template\scripts\New-Template.ps1' -Parameters @{
    Name          = 'Windows Server 2022 Template'
    OS            = 'Windows Server 2022'
    ScheduledTime = '01:00'
    Plan          = $true
}
```

- The name must contain `Template`: that word is what stops the other scripts
  from starting, parking or deleting it. Convention: `<Windows name> Template`.
- The plan prints the ISO, the edition, the folder, the hardware, the update
  time and other templates updated at the same time. After the user agrees,
  run it without `Plan` in the background; it takes one to three hours. Tell
  the user a UAC prompt will appear.
- `OS`, `Image`, `Edition`, `Folder`, `ComputerName`, `SecretName`,
  `CheckpointName` and the hardware parameters are those of `New-VM.ps1`
  (`vm-create-new`), which does the creation. Use that skill's
  `Find-OSImage.ps1` to see which ISOs there are.
- Exit 0 and `TEMPLATE READY`: report the name, folder and update time.
  If the plan's `Administrator:` line says the secret is NOT saved yet, have
  the user save `vm-default` with `vm-secrets` before the real run.
  Exit 3, `NEEDS ACCOUNT`: the same, found by the real run; save it, then run
  again. Exit 1, `TEMPLATE NOT CREATED`: the reason is in the
  `VM NOT READY` line above it (see `vm-create-new`, Results).
  `TEMPLATE CREATED BUT NOT REGISTERED` (exit 1): the VM is fine; run
  `Register-Template.ps1` with `VMName` and the same `ScheduledTime`
  (without it the template gets the `Nightly update time` setting).

## Register, adopt or change

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-create-template\scripts\Register-Template.ps1' -Parameters @{ VMName='Windows 11 Template'; ScheduledTime='02:00' }
```

Registers an existing VM, or changes a registered one. It does not start or
change the VM. Without `ScheduledTime` or `CheckpointName` it keeps the
current ones. A template whose task still runs from another folder (an older
checkout) is adopted: time, checkpoint and saved account are taken over. The
Windows administrator the task uses: `SecretName` if given (it replaces an
account already saved for the VM), else the account already saved for it,
else the secret `vm:<VM name>`, else `vm-default`.

Exit 0 and `TEMPLATE REGISTERED`; exit 1 and `TEMPLATE NOT REGISTERED:
<reason>`. `TEMPLATE REGISTERED, BUT ITS UPDATE SCRIPT DOES NOT START` means
the task exists but would fail at night: report it with the log folder it
names.

The task runs the scripts from this checkout, so the checkout must stay where
it is; after moving it, register each template again.

## Check a template

`Show-VMs.ps1` (vm-use) lists each template with its update time, its last
nightly run and whether it is ready to copy. A night when the host is off or
asleep without wake timers is skipped, not caught up in the daytime, so a
template can be several days behind; that is expected, not a fault. A run's log is in
`<skills>\vm-create-template\.state\<VM ID>\Logs` (administrators only):
`latest.json` has the state and message of the last run. A template that is
Running at night is being updated; leave it. A log line `Windows refused the
update commit (0x80070005); restarting to finish the updates` is handled, not
a fault; `... failed (0x80070005) again after a restart` fails the run and
keeps the old checkpoint: report it.

## Make a template smaller

A template's disk file only grows: space Windows frees inside it stays in the
file, and every nightly update is merged into it. Compact it when the user
asks, at a time no nightly update runs:

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-create-template\scripts\Optimize-Template.ps1' -Parameters @{ VMName='Windows 11 Template'; WhatIf=$true }
```

The `WhatIf` run prints the disks, the changes after the checkpoint and the
free space needed. Without `WhatIf` it puts the template back to its
checkpoint, merges the checkpoint into the disk, compacts the disk and takes
`clean` again; what is on the disk does not change. About a minute per
template. Several templates can be steps of one call. How much it frees
varies: a Windows Server 2025 disk went from 38.1 to 27.5 GB, a Windows 11
disk did not get smaller.

- Changes after the checkpoint, left by an update run that did not finish,
  make it stop. Show the user their size; after a clear yes, run it with
  `DiscardChanges=$true`. The next nightly update installs again what they
  held.
- Exit 0 and `TEMPLATE COMPACTED: <name>, disk files <before> GB -> <after>
  GB`. Exit 1 and `TEMPLATE NOT COMPACTED: <reason>`; when it says the
  checkpoint was already merged, a copy of the disk as it was is kept beside
  it (`.before-compact`): report both lines and leave the template alone.

## Unregister or delete

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-create-template\scripts\Unregister-Template.ps1' -Parameters @{ VMName='Windows Server 2022 Template'; WhatIf=$true }
```

Removes the task and the template's state folder; the VM and its checkpoint
stay. Show the `WhatIf` output, and run it for real after the user agrees:
`Unregistered '<name>'` (exit 0; `No template registration was found` is
exit 0 too), or `TEMPLATE NOT UNREGISTERED: <reason>` (exit 1). To
delete the VM as well, after a separate clear yes, run vm-use's
`Remove-TestVM.ps1` with `Name` and `FormerTemplate=$true`; it refuses a
template that is still registered.
