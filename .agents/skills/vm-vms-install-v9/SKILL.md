---
name: vm-vms-install-v9
description: Install Mirasys VMS v9 (DVMS 9.x) silently with a license in an existing Hyper-V test VM, from the build share's full installer. Use when the user asks for a test VM with VMS v9, DVMS 9.x or a release-v9 build installed.
---

# Install VMS v9 in a test VM

`Install-VMS9.ps1` installs a v9 build in a test VM that already exists and
has its license: it adds the recording disk `D:` (`Storage.vhdx`, dynamically
expanding), carries the installer into the VM on a temporary disk, runs it
silently, restarts Windows when the installer asks, checks the result, signs
in on the console and arms parking. Install only when the user asks.

`<skills>` is the folder that holds this skill's folder. Read `vm-use` first:
its wrapper, log and scope rules apply here.

## Steps

1. A test VM: an existing one the user named, or a new one (`vm-create-test`;
   see step 3 for doing it in the same call). If the applications will be
   used afterwards, check now that the VMS account is saved:
   `<skills>\vm-secrets\scripts\Show-VMSecrets.ps1 -Name vms-default`
   (no administrator; exit 3 means it is missing, see `vm-secrets`).
2. Which build: the most recently built `release-v9.*` (not the highest
   number) unless the user names one; leave `Version` out to get it. No
   administrator needed:

   ```powershell
   & '<skills>\vm-vms-install-v9\scripts\Show-VMSBuilds.ps1'                          # builds with an installer, newest first
   & '<skills>\vm-vms-install-v9\scripts\Show-VMSBuilds.ps1' -Version release-v9.10   # its installers, the default first
   ```

   A build is published file by file. When a version is minutes old and its
   full installer is missing, wait and look again; do not substitute another.
3. License and install in one call, one UAC prompt, in the background (about
   15-20 minutes, longer the first time a build is copied to the cache; the
   installer itself took 9 minutes for 9.10.2):

   ```powershell
   $name = 'Windows 11 Test MS-10361'
   & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -Steps @(
       @{ ScriptPath='<skills>\vm-vms-license\scripts\Set-VMSLicense.ps1';  Parameters=@{ Name=$name; Product='v9' } },
       @{ ScriptPath='<skills>\vm-vms-install-v9\scripts\Install-VMS9.ps1'; Parameters=@{ Name=$name } }
   )
   ```

   See `vm-vms-license` for what the first step needs (Azure CLI sign-in, the
   license template). For a new VM, put `New-TestVM.ps1` (`vm-create-test`)
   first in the same `-Steps`, with `Name=$name`, the template or ticket and
   `NoSignIn=$true`: the license step restarts a new copy anyway, so one call
   and one prompt do all three. To add a camera and live video too, append
   the steps of `vm-vms-use-v9` ("Camera and live video in one call"): the
   whole task is then one prompt.

| Parameter | Meaning |
|---|---|
| `Name` | the test VM |
| `Version` | a folder of the build share; default the newest `release-v9.*` with an installer |
| `Installer` | a file name from `Show-VMSBuilds.ps1 -Version`; default the unbranded full installer (`<version>_DVMS_x64_Full.exe` or `Mirasys-VMS-Complete-<version>.exe`). Pick a branded or limited one only when the user asks |
| `InstallerArguments` | default `/i /q /norestart` |
| `StorageSizeGB` | default: the `VMS storage GB` setting |
| `InstallTimeoutMinutes` | default 120 |
| `NoSignIn` | do not sign in on the console afterwards |
| `Plan` | print the VM, installer and sizes; installs nothing |

## Results

- Exit 0, `VMS V9 INSTALLED`: report the installed products and the parking
  time. If the `Console:` line says `NOT signed in`, sign in with
  `Connect-VMUseConsole` (vm-use) before desktop work.
- Exit 1, `VMS V9 INSTALLATION FAILED: <reason>`. Nothing is rolled back: the
  VM stays running, `Install media.vhdx` stays attached (mounted in the VM as
  `C:\DVMSSetup\Media`) and the next run removes it. The installer's log is in
  `Install logs` in the VM's own folder (`<VM folder setting>\<VM name>` for a VM made by `vm-create-test`).
- `has no license at ...`: run the license step first.
- `VMS is already installed`: the script does not upgrade or reinstall. A
  fresh installation needs the `clean` checkpoint restored (vm-use,
  reset-delete), which the user must ask for.

## Facts

- v9 goes to `C:\Program Files\DVMS`; the recorder stores video on `D:`.
- Do not use this script for a v10 build (`main`): v10 is installed with its
  product setups by `vm-vms-install-v10`.
- The `clean` checkpoint still predates the installation. Make another
  checkpoint only when the user asks.
- The installer is cached on the host under `.cache\vms\<version>` of the
  cache folder and refreshed when the share's file changes.
- Next: `vm-vms-use-v9` for signing in and adding a camera.
