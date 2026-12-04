# Creating a test VM

Run `New-TestVM.ps1` through the wrapper. By default it creates a clean
Windows VM, starts it, signs in on the console and arms parking. It selects
`Windows 11 Template` if available, or the only template on the host.
Supply `TemplateName` to choose another. Once the VM is running, the host's
[desktop helpers](desktop.md) can capture and control its basic session.

```powershell
.\.agents\skills\vm-use\scripts\Invoke-Elevated.ps1 -ScriptPath .\.agents\skills\vm-use\scripts\New-TestVM.ps1 -Parameters @{
    Kind         = 'Clean'
    TemplateName = 'Windows Server 2025 Template'
    Ticket       = 'MS-10361'
}
```

- Include `Ticket` for ticket work. The example produces
  `Windows Server 2025 Test MS-10361` and computer name `WS2025-MS10361`.
  The default folder is `A:\VMs\<VM name>`.
- For a requested DVMS copy, `DVMS9` selects the newest `release-v9.*`
  build with an installer and `DVMS10` selects `main`. The build is part
  of the VM name. The initial checkpoint predates installation.
- `Plan=$true` checks inputs and prints the proposed settings. Override
  `Name`, `ComputerName`, `Destination`, `Version`, `Installer` or
  `LicensePath` when needed. `NoSignIn=$true` skips console sign-in.
  `NoStart=$true` leaves a clean copy off or a DVMS copy running, with
  parking unarmed in either case.
- Create one copy at a time from a ready template, between its maintenance
  runs. If the VM already exists, ask whether to use it. The wrapper reports
  other preflight failures such as an existing folder or insufficient space.
- On exit 0, report `TEST VM READY` and the actual state printed by the
  script. For DVMS include installed products, the MAC address and any
  `Services not running` warning reported by the installer. If Windows
  shows a privacy setup page, leave it for the user. See [console sign-in](use.md).
- On exit 1 (`NEW VM FAILED`), report the reason and any files or VM left
  by the creation script. Exit 2 (`VM CREATED, BUT NOT READY`) means the
  copy exists and post-creation setup failed.

## Underlying creation scripts

Read this when `New-TestVM.ps1` does not cover what is wanted, or to understand
a failure of the script it ran. `New-TestVM.ps1` calls these scripts with the
parameters described here.

| Kind | Script | Leaves the VM |
|---|---|---|
| Clean | `VM-NightlyUpdate\Create-VM.ps1` | Off |
| DVMS v9 | `VM-DVMS\New-VM-DVMS.ps1` | Running |
| DVMS v10 | `VM-DVMS-v10\New-VM-DVMS-v10.ps1` | Running |

Run them through `Invoke-Elevated.ps1`, never directly and never through the
`.cmd` launchers: they elevate into a separate window, where their output is
lost and their questions wait for a person. Under the wrapper a question fails
the run, so pass **every** parameter listed as required. The folder READMEs
(`VM-NightlyUpdate\README.txt`, `VM-DVMS\README.txt`, `VM-DVMS-v10\README.txt`)
describe each step and every parameter.

## Parameters all three take

- **`TemplateName`** (required): the exact name of a template from the
  overview that is ready to copy.
- **`Name`** (required): must not be used by another VM. Convention: the
  template name with `Template` replaced by `Test`, then the Jira ticket key
  when the work is for a ticket, then the build for DVMS, for example
  `Windows 11 Test MS-10361 v9.10`.
- **`Destination`** (required): `A:\VMs\<Name>` unless the user names another
  place. An absolute local path that does not exist yet.
- **`ComputerName`** (required): at most 15 letters, digits and hyphens, not
  only digits, no hyphen first or last, and different from VMs that will run
  at the same time. Convention: `Windows 11` becomes `WIN11`,
  `Windows Server 2025` becomes `WS2025`, then the ticket key without its
  hyphen (`WIN11-MS10361`).
- **`CheckpointName`** (optional): the checkpoint copied is the one the
  template's nightly task refreshes, normally `clean`.
- **Free space:** the destination drive needs the template's size from the
  overview, plus for DVMS the installer and 10 GB, and for DVMS v10 about
  15 GB plus twice the product setups (about 6.5 GB). The DVMS scripts check this
  themselves; `Create-VM.ps1` does not.

## Clean VM

```powershell
.\.agents\skills\vm-use\scripts\Invoke-Elevated.ps1 -ScriptPath .\VM-NightlyUpdate\Create-VM.ps1 -Parameters @{
    TemplateName = 'Windows Server 2025 Template'
    Name         = 'Windows Server 2025 Test'
    Destination  = 'A:\VMs\Windows Server 2025 Test'
    ComputerName = 'WS2025-Test'
}
```

Success is exit code 0 and a last line starting `VM created with its own
disks`. A failure prints `COPY FAILED: <reason>` and exits 1.

## DVMS: the build and the license

These checks need no elevation:

```powershell
. .\VM-DVMS\DVMS-Build.ps1
. .\VM-DVMS-v10\DVMS-Setups.ps1
$root = '\\rdfileserver\builds\DVMS'
Get-DVMSBuildVersions $root | Sort-Object Updated -Descending       # v9 versions that have an installer
(Get-DVMSInstallers -BuildRoot $root -Version 'release-v9.10').Name # v9 installers, the default choice first
Get-DVMSSetupVersions $root                                         # v10 versions that have all four setups
Get-DVMSSetups -BuildRoot $root -Version main | Select-Object Name,Setup,Bytes  # throws if one is missing
Test-Path .\VM-DVMS\License.lic
```

- **`Version`** (required): for v9 a folder name under the build share, the
  newest `release-v9.*` folder unless the user names one. For v10 `main`
  unless the user names another version that `Get-DVMSSetupVersions` lists:
  a branch folder under each product folder (`VmsMainServer`, `VmsRecorder`,
  `VmsSystemManager`, `VmsSpotter`).
- **`Installer`** (required for v9 only): a file name from
  `Get-DVMSInstallers`. Take the first, the unbranded full installer
  (`<version>_DVMS_x64_Full.exe` or `Mirasys-VMS-Complete-<version>.exe`),
  unless the user asks for a branded or a limited one. v10 has no installer
  choice: it always runs the four product setups.
- A build is published file by file. When a version's files are only minutes
  old and the full installer or one of the v10 setups is missing, wait and
  look again. If it stays missing, tell the user; do not substitute another
  version.
- **`LicensePath`** (required): `VM-DVMS\License.lic` when it exists.
  Otherwise ask the user for the path of a license file and wait; do not
  search for one, and do not create or edit one. The scripts re-sign a copy
  for the new VM; the original is not changed. Never print a license's
  content or copy it into a repository.
- The license keys are read from the legacy repository in Azure DevOps
  (`LegacyRepositoryUrl`, branch `LegacyBranch`, default `main`) with the
  Azure CLI sign-in; no local checkout is used. Before a DVMS creation, check
  the sign-in without printing the token:
  `az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query expiresOn -o tsv`.
  If it fails, ask the user to run `az login`; do not sign in for them.
- Optional: `StorageSizeGB` (default 200, dynamically expanding),
  `InstallTimeoutMinutes`, `InstallerArguments`, `BuildRoot`.

## DVMS v9

```powershell
.\.agents\skills\vm-use\scripts\Invoke-Elevated.ps1 -ScriptPath .\VM-DVMS\New-VM-DVMS.ps1 -Parameters @{
    TemplateName = 'Windows 11 Template'
    Name         = 'Windows 11 Test v9.10'
    Destination  = 'A:\VMs\Windows 11 Test v9.10'
    ComputerName = 'WIN11-Test-v9'
    Version      = 'release-v9.10'
    Installer    = 'Mirasys-VMS-Complete-release-v9.10.exe'
    LicensePath  = 'A:\src\hyper-v\VM-DVMS\License.lic'
}
```

Success is exit code 0 and `DVMS VM ready: <name> (computer name ..., MAC ...)`
followed by the installed products. A failure prints
`DVMS VM SETUP FAILED: <reason>` and exits 1.

## DVMS v10

The same call with `.\VM-DVMS-v10\New-VM-DVMS-v10.ps1` and `Version = 'main'`,
without `Installer` and `InstallerArguments`. It installs the Main Server,
Recorder, System Manager and Spotter Desktop setups in that order, silently
with their defaults; the Recorder records on `D:`. Extra optional parameter:
`RecordingMode` (`continuous`, the default, or `motion`).
`InstallTimeoutMinutes` applies to each setup. The script restarts Windows
when a restart is pending before a setup and runs a setup once more after
1603 or 0x81F40001; a `Running it once more` warning belongs in the report.
A run takes about 15 minutes after the template copy. The Recorder Proxy is never
installed: it is for 9.x recorders and clashes with the V10 Recorder on port
8280.

Do not use `VM-DVMS\New-VM-DVMS.ps1` for a v10 build: v10 is installed with
the product setups, not with the DVMS installer.

Success is exit code 0 and `DVMS v10 VM ready: ...`. Read the lines after it:
`Services not running: ...` is a warning the user must hear about, not a
failure of the run.

## After a run

- Trust the exit code and the final lines, not the absence of errors.
- For DVMS the VM's folder also holds `License.lic` (the copy bound to this
  VM) and `Install logs` (for v10 one log per setup, `MainServer.log`,
  `Recorder.log`, `SystemManager.log` and `Spotter.log`, each with its
  packages' logs beside it, and `<product>-2.log` for a second run).
  After a failed installation it also holds `Install media.vhdx`, the disk
  with the installers, still attached to the VM and mounted as
  `C:\DVMSSetup\Media`.
- **Nothing is deleted when a run fails.** The VM, its folder and the logs
  stay for inspection, and the VM is left as it was (possibly running). Read
  the reason and the logs, and tell the user what is left behind. A second run
  with the same name or folder is rejected, so either use new ones or delete
  the leftover first, with the user's agreement.
- These scripts do not start a clean VM, sign in or arm parking; see
  [use.md](use.md).
