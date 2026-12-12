---
name: vm-create-new
description: Create a Hyper-V VM with a fresh Windows installed from an ISO - any Windows 10/11 or Windows Server 2016+ version and edition the user names, found in the OS images folder - with the default administrator account, all Windows updates and a "clean" checkpoint. Use when the user wants a VM with an OS for which no template exists, or a VM built from scratch rather than copied.
---

# Create a VM from a Windows ISO

`New-VM.ps1` finds the ISO for the OS the user named, applies the chosen
edition to a new disk, lets Windows set itself up with an answer file (no
first-run questions), creates the administrator from the secret `vm-default`,
installs every offered Windows update and leaves the VM Off with a checkpoint
`clean`. For a test VM where a template exists, `vm-create-test` is much
faster; for a template with nightly updates use `vm-create-template`, which
calls this script.

`<skills>` is the folder that holds this skill's folder. Create a VM only when
the user asks for one. Read `vm-use` first: its wrapper, log and scope rules
apply here.

## 1. Find the image (no administrator)

```powershell
& '<skills>\vm-create-new\scripts\Find-OSImage.ps1'                           # every ISO in the OS images folder
& '<skills>\vm-create-new\scripts\Find-OSImage.ps1' -OS 'Windows Server 2022'  # the one these words select
```

Every word of `-OS` must occur in the ISO's folder or file name. When several
match, add words (`Windows 11 IoT LTSC`) or give the file to `New-VM.ps1` as `Image`.

## 2. Plan, then create

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-create-new\scripts\New-VM.ps1' -Parameters @{
    Name = 'Windows Server 2022 Test'
    OS   = 'Windows Server 2022'
    Plan = $true
}
```

The plan prints the ISO, the edition it would install and the other editions
in the image, the computer name, folder, free space, hardware and whether the
account is saved. Show it to the user when the edition or place was not
stated, then run the same call without `Plan` in the background: Windows
setup takes 10-20 minutes and the updates one to three hours. Tell the user a
UAC prompt will appear.

| Parameter | Meaning |
|---|---|
| `Name` | the VM's name; its folder is `<Folder>\<Name>` |
| `OS` or `Image` | the OS in words, or the ISO (full path or path below the OS images folder) |
| `Edition` | words of the edition name, for example `Datacenter` or `Enterprise`; default Standard (Desktop Experience) on servers and Pro on client Windows; add `core` for a server without the desktop |
| `Folder` | default: the `VM folder` setting |
| `ComputerName` | default: made from the name |
| `SecretName` | the administrator to create; default `vm-default` |
| `CheckpointName` | default `clean` |
| `NoUpdates` | skip Windows Update (minutes instead of hours) |
| `Processors`, `MemoryGB`, `DiskGB`, `SwitchName` | default: the settings file |
| `Language`, `TimeZone` | default `en-US` and the host's time zone; the language must be one the ISO has |

## Results

- Exit 0, `VM READY`: report Windows version, computer name, folder and state.
  The VM is Off; work in it with `vm-use`.
- Exit 3, `NEEDS ACCOUNT`: `vm-default` is not saved. Use `vm-secrets` to have
  the user enter it (never in chat), then run again.
- Exit 1, `VM NOT READY: The password of secret ... does not meet the Windows
  Server rule`: nothing was created. The rule is in the message; have the
  user enter another password with `vm-secrets`, then run again.
- Exit 1, `VM NOT READY`: report the reason. When it says the VM exists, it
  was left for inspection; delete it with `vm-use` (`Remove-TestVM.ps1`) only
  after the user agrees. The run's update logs are in `Setup\Logs` in the VM's own folder (`<Folder>\<Name>`).

## Limits

- Windows 10 / Server 2016 or later, 64-bit. Older Windows and Linux are
  refused: every script here needs PowerShell Direct.
- Windows is not activated. Do not look for or enter product keys.
- When the host's `bcdboot` cannot prepare the image (a newer host with an
  older image), the script says so and writes the boot files and boot store
  itself. Nothing to do; the line is not an error.
- The ISO is copied once to the cache folder (`.cache\iso` in the VM folder
  unless the `Cache folder` setting says otherwise) and reused.
- On Windows Server the built-in Administrator gets the same password as the
  created account; on client Windows it stays disabled.
