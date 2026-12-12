---
name: vm-vms-install-v10
description: Install Mirasys VMS v10 (Main Server, Recorder, System Manager, Spotter Desktop) silently with a license in an existing Hyper-V test VM, from the build share. Use when the user asks for a test VM with VMS v10, the main build or a v10 branch build installed.
---

# Install VMS v10 in a test VM

`Install-VMS10.ps1` installs a v10 build in a test VM that already exists and
has its license: it adds the recording disk `D:` (`Storage.vhdx`, dynamically
expanding), carries the four product setups into the VM on a temporary disk,
runs them in order (Main Server, Recorder, System Manager, Spotter Desktop),
restarts Windows where a setup needs it, checks the products and services,
signs in on the console and arms parking. Install only when the user asks.

`<skills>` is the folder that holds this skill's folder. Read `vm-use` first:
its wrapper, log and scope rules apply here.

## Steps

1. A test VM: an existing one the user named, or a new one (`vm-create-test`;
   see step 3 for doing it in the same call). If the applications will be
   used afterwards, check now that the VMS account is saved:
   `<skills>\vm-secrets\scripts\Show-VMSecrets.ps1 -Name vms-default`
   (no administrator; exit 3 means it is missing, see `vm-secrets`).
2. Which build: `main` unless the user names a branch. No administrator
   needed:

   ```powershell
   & '<skills>\vm-vms-install-v10\scripts\Show-VMSBuilds.ps1'                 # versions that have all four setups
   & '<skills>\vm-vms-install-v10\scripts\Show-VMSBuilds.ps1' -Version main   # its setups, dates and sizes
   ```

   A build is published file by file. When a version is minutes old and
   incomplete, wait and look again; do not substitute another version.
3. License and install in one call, one UAC prompt, in the background (about
   15-25 minutes, longer the first time a build is copied to the cache):

   ```powershell
   $name = 'Windows 11 Test MS-10361'
   & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -Steps @(
       @{ ScriptPath='<skills>\vm-vms-license\scripts\Set-VMSLicense.ps1';    Parameters=@{ Name=$name; Product='v10' } },
       @{ ScriptPath='<skills>\vm-vms-install-v10\scripts\Install-VMS10.ps1'; Parameters=@{ Name=$name; Version='main' } }
   )
   ```

   See `vm-vms-license` for what the first step needs (Azure CLI sign-in, the
   license template). For a new VM, put `New-TestVM.ps1` (`vm-create-test`)
   first in the same `-Steps`, with `Name=$name`, the template or ticket and
   `NoSignIn=$true`: the license step restarts a new copy anyway, so one call
   and one prompt do all three. To add the recorder, a camera and live video
   too, append the steps of `vm-vms-use-v10` ("Recorder, camera and live
   video in one call"): the whole task is then one prompt, about 20 minutes.

| Parameter | Meaning |
|---|---|
| `Name` | the test VM |
| `Version` | default `main`; a branch folder under each product folder of the build share |
| `RecordingMode` | `continuous` (default) or `motion` |
| `StorageSizeGB` | default: the `VMS storage GB` setting |
| `InstallTimeoutMinutes` | for each setup; default 120 |
| `NoSignIn` | do not sign in on the console afterwards |
| `Plan` | print the VM, setups and sizes; installs nothing |

## Results

- Exit 0, `VMS V10 INSTALLED`: report the installed products, the services
  line and the parking time. If the `Console:` line says `NOT signed in`,
  sign in with `Connect-VMUseConsole` (vm-use) before desktop work. A `Services not running: ...` warning is not a
  failure, but the user must hear it. A `Running it once more` warning (a
  setup failed with 1603 and passed on the second run) belongs in the report
  too.
- Exit 1, `VMS V10 INSTALLATION FAILED: <reason>`. Nothing is rolled back: the
  VM stays running, `Install media.vhdx` stays attached (mounted in the VM as
  `C:\DVMSSetup\Media`) and the next run removes it. Logs are in
  `Install logs` in the VM's own folder (`<VM folder setting>\<VM name>` for a VM made by `vm-create-test`): `MainServer.log`, `Recorder.log`,
  `SystemManager.log`, `Spotter.log`, each with its packages' logs beside it,
  and `<product>-2.log` for a second run.
- `has no license at ...`: run the license step first.
- `VMS is already installed`: the script does not upgrade or reinstall. A
  fresh installation needs the `clean` checkpoint restored (vm-use,
  reset-delete), which the user must ask for.

## Facts

- Products go to `C:\Program Files\Mirasys VMS`; the Recorder records on `D:`.
- The Recorder Proxy is not installed: it is for v9 recorders and clashes
  with the v10 Recorder on port 8280.
- The `clean` checkpoint still predates the installation. Make another
  checkpoint only when the user asks.
- The setups are cached on the host under `.cache\vms\setups` of the cache
  folder and refreshed when the share's files change.
- Next: `vm-vms-use-v10` for signing in and adding a camera.
