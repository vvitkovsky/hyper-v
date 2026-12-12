---
name: vm-vms-license
description: Make a Mirasys VMS license for a Hyper-V test VM from the license template file - bind it to the VM's MAC address, make that address static, and place it in the VM where VMS v9 or v10 reads it. Use before installing VMS in a test VM, or when a VM's VMS reports an invalid or missing license.
---

# VMS license for a test VM

A VMS license is bound to a MAC address. `Set-VMSLicense.ps1` takes the
license template (setting `VMS license`, default `~\.vm\License.lic`), puts
the VM's MAC address into it, signs it again, and writes it

- to `License.lic` in the VM's folder on the host, and
- into the VM: `C:\Program Files\DVMS\Licenses\License.lic` for v9,
  `C:\Program Files\Mirasys VMS\Licenses\License.lic` for v10.

It runs before the installation; the folder is created when VMS is not there
yet. `<skills>` is the folder that holds this skill's folder. Read `vm-use`
first: its wrapper, log and scope rules apply here.

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-vms-license\scripts\Set-VMSLicense.ps1' -Parameters @{ Name='Windows 11 Test MS-10361'; Product='v10' }
```

Usually run as the first step of one wrapper call with the install script
(`-Steps`, see `vm-vms-install-v9` and `vm-vms-install-v10`).

- **Static MAC.** A dynamic address can change and would invalidate the
  license, so the script makes the current one static. Hyper-V allows that
  only while the VM is Off: a running VM with a dynamic address is shut down
  and started again, and the script says so; that signs the console out. A
  new copy gets its address at its first start, which `New-TestVM.ps1` has
  already done.
- **Signing keys** are read from the legacy repository in Azure DevOps with
  the user's Azure CLI sign-in. Check it beforehand without printing a token:
  `az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query expiresOn -o tsv`.
  If that fails, ask the user to run `az login`; do not sign in for them.
- **No template file:** `VMS LICENSE FAILED: License template not found`. Ask
  the user for a license file and put its path in the `VMS license` setting or
  pass `LicensePath`. Do not search for one, and never create or edit one.
- `HostOnly=$true` makes the host copy without starting the VM.
- Exit 0 and `VMS LICENSE READY` with the MAC address and both paths; exit 1
  and `VMS LICENSE FAILED: <reason>`.
- After the `clean` checkpoint is restored the license inside the VM is gone;
  run this again. The same MAC gives the same license.

Never print a license's content or copy one into a repository. Templates are
refused: licenses are for test VMs.
