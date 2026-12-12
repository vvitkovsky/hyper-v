---
name: vm-secrets
description: Save, list, check, import or remove the named accounts (user name and password) that the vm-* skills use - the Windows administrator of test VMs, the VMS application login and others. Use when a script reports that an account is not saved or does not work, or when the user wants to set or change one. The password is typed by the user into a Windows dialog and never reaches the agent.
---

# Accounts for the vm-* skills

Accounts live in `~\.vm\secrets.json`, encrypted for the Windows user on this
computer. Only that user can read them, on this computer. Scripts read them by
name; you never see a password and never ask for one in chat.

`<skills>` is the folder that holds this skill's folder. None of these scripts
needs an administrator.

| Name | Account |
|---|---|
| `vm-default` | Windows administrator created in every VM that `vm-create-new` makes, and the fallback for any VM |
| `vm:<VM name>` | Windows administrator of that VM or template, when it differs |
| `vms-default` | VMS application account (Spotter, System Manager): the VMS installer's default administrator, which the user knows |
| any other name | whatever a task needs; say what it is for with `-Purpose` |

## List or check

```powershell
& '<skills>\vm-secrets\scripts\Show-VMSecrets.ps1'                    # names and user names
& '<skills>\vm-secrets\scripts\Show-VMSecrets.ps1' -Name vm-default   # OK: exit 0, MISSING: exit 3, SECRETS NOT READ: exit 1
```

## Save or change

Tell the user that a Windows credential dialog will open on the host's screen
and what the account is for, then run:

```powershell
& '<skills>\vm-secrets\scripts\Set-VMSecret.ps1' -Name vm-default -Purpose 'Windows administrator for new test VMs'
```

`-UserName` fills in the user name. The command waits until the user closes
the dialog, however long that takes; if your call times out meanwhile, check
afterwards with `Show-VMSecrets.ps1 -Name <name>`. Results:

- exit 0, `Saved '<name>' (user ...)`;
- exit 2, `NOT SAVED: the dialog ... was closed without an account`: ask
  before trying again;
- exit 1, `NOT SAVED: saving ... failed in the dialog window`, or
  `SECRET NOT SAVED: <reason>` before the dialog opened.

The dialog needs the user's own desktop: from a sandbox or a remote session
without one, give the user the command to run instead. Passwords must be
printable ASCII: they are typed on the VM's virtual keyboard.

For `vm-default`, tell the user the Windows Server rule before the dialog
opens: 8 or more characters, from three of lower case, upper case, digits and
symbols, and not containing the user name in any letter case (for user
`admin`, `Admin-2026!` is refused).
`New-VM.ps1` refuses a password that breaks it; then the user enters another.

## Import or remove

```powershell
& '<skills>\vm-secrets\scripts\Import-VMSecret.ps1' -Name 'vm:Windows 11 Test' -Path "$HOME\vm-win11.cred.xml"   # an Export-Clixml credential file
& '<skills>\vm-secrets\scripts\Set-VMSecret.ps1' -Name 'vm:Old VM' -Remove
```

A `.json` file with a machine-encrypted password (a template's
`guest-credential.json`) is imported the same way, through
`Invoke-Elevated.ps1` because those folders are for administrators only.
Import and remove only when the user asks. Import prints `Saved '<name>'
(user ...) from <file>` (exit 0) or `SECRET NOT IMPORTED: <reason>` (exit 1);
remove prints `Removed '<name>'` or `There is no entry named '<name>'` (both
exit 0). An entry is replaced without a question when the name is taken.

## In a script

After loading `<skills>\vm-use\scripts\VM-Use.ps1`:

```powershell
$cred = Get-VMUseCredential -VM $vm            # the Windows account that works for this running VM
$app  = Get-VMUseAppCredential                 # vms-default
$any  = Get-VMSecret -Name 'my-entry' -Required
```

Use `.UserName` and `.GetNetworkCredential().Password` inside the script only.
Never print them, pass them on a command line, log them or write them to a
file. A template's nightly task runs as SYSTEM and cannot read this file;
`vm-create-template` gives it its own machine-encrypted copy.
