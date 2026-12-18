# Resetting and deleting a VM

Both throw work away and neither can be undone. Each needs the user's explicit
go for that VM.

## Named checkpoints

Use [Checkpoint-TestVM.ps1](management.md#checkpoints) for listing and creation.
To restore a named checkpoint, pass `CheckpointName` in both calls below.
Verify the selected name, timestamp and disk chains. The restore can roll
back all included disks and the VM may come back running. Parking is
armed for a running restore unless the user requested indefinite use.

## Reset to the clean checkpoint

Restoring throws away everything done in the VM since the checkpoint. **For a
VM with VMS that includes VMS itself** and the license file inside the VM: the
`clean` checkpoint predates the installation. The license copy in the VM's
folder on the host stays valid, because the MAC address is static, and the
`Storage.vhdx` disk keeps its recordings; the install script attaches it
again. A share of the host's GPU is gone too ([gpu.md](gpu.md) adds it again).

Restore only when the user asks for a clean machine. When a task needs one and
the user has not asked, say what the restore will discard and wait. Bring logs
and results back to the host first.

1. Dry run, which changes nothing and prints what would be discarded:

   ```powershell
   & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-use\scripts\Reset-TestVM.ps1' -Parameters @{ Name='Windows 11 Test MS-10361'; WhatIf=$true }
   ```

2. Show the user that output and ask whether to reset. After a clear yes,
   run the same command without `WhatIf`. When the user's request already
   named this VM and asked for the reset, that is the yes: run the dry run
   and the reset as two steps of one `-Steps` call. Add `Start=$true` when
   the VM is to be used again right away (it is started, signed in on the
   console and parking is armed). Without it the VM stays as the checkpoint
   has it, Off for a copy of a template, with no parking pending: right for
   "I'm done with it".
3. Exit 0 and `VM RESET: ... State: ...`; exit 1 and `RESET FAILED: <reason>`.
   The script refuses templates and a VM without exactly one checkpoint of
   that name. Run `vm-vms-license` and the install skill again to have VMS
   back.

Never delete, rename or replace a VM's checkpoint. Create another checkpoint,
for example one with VMS installed, only when the user asks for it.

## Delete a VM

Deleting removes the VM, its checkpoints, any saved state and its whole
folder, with the license copy, the storage disk and the install logs.

1. Dry run, which changes nothing and prints the VM, its folder and size:

   ```powershell
   & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-use\scripts\Remove-TestVM.ps1' -Parameters @{ Name='Windows 11 Test'; WhatIf=$true }
   ```

2. Show the user that output and ask whether to delete. A request to delete
   "the test VM" names one VM; it is not permission to delete others.
3. After a clear yes, run the same command without `WhatIf`. When the user's
   request already named this VM and asked for its deletion, that is the
   yes: run the dry run and the deletion as two steps of one `-Steps` call.
   Success is exit code 0 and `Deleted VM ...`; a failure prints
   `DELETE FAILED: <reason>`.

The script refuses templates, a VM whose folder is not laid out as these
scripts make it, and a folder that another VM also uses. Do not work around a
refusal with `Remove-VM` or `Remove-Item`; tell the user what it said.
Deleting a template is described in `vm-create-template`.
