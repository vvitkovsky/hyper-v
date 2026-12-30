# hyper-v

Agent skills, with the PowerShell scripts behind them, for Hyper-V test VMs:
template VMs that are updated every night, test VMs copied from them, and
Mirasys VMS v9 or v10 installed, licensed and used inside them. The skills
work in Claude Code and in Codex.

## Set up

1. Clone the repository to a place where it can stay: the templates' nightly
   tasks run its scripts.
2. Link the skills into your user profile, so every session finds them:

   ```powershell
   .\scripts\install\register-skills.cmd
   ```

   It makes one directory junction per skill in `~\.claude\skills` and
   `~\.agents\skills`. No administrator needed. Run it again after pulling a
   new skill. `.\scripts\install\unregister-skills.cmd` removes the links
   again and nothing else: settings, saved accounts, VMs, templates and their
   nightly tasks stay.
3. Ask the agent for what you need ("create a Windows Server 2025 test VM for
   MS-1234 with VMS v10"). The first use creates `~\.vm\settings.md` with
   default folders; edit its Value column for your machine.

## Skills

| Skill | What it does |
|---|---|
| [`vm-use`](.agents/skills/vm-use/SKILL.md) | Entry point. Inventory, task ownership, health, guest commands, files, console, parking, GPU, checkpoints, network tests and deletion |
| [`vm-recording`](.agents/skills/vm-recording/SKILL.md) | Record a test VM to MP4 with optional GIF, WebP and timestamped test reports |
| [`vm-secrets`](.agents/skills/vm-secrets/SKILL.md) | Named accounts in `~\.vm\secrets.json`, encrypted for the Windows user; passwords are typed into a Windows dialog and never reach the agent |
| [`vm-create-test`](.agents/skills/vm-create-test/SKILL.md) | A test VM copied from a template: own disks and computer name, started, signed in |
| [`vm-create-new`](.agents/skills/vm-create-new/SKILL.md) | A VM with fresh Windows from an ISO: default administrator, all updates, checkpoint `clean` |
| [`vm-create-template`](.agents/skills/vm-create-template/SKILL.md) | A template from an ISO or an existing VM, with a nightly task that installs Windows updates and refreshes `clean`; compacting its disk |
| [`vm-vms-license`](.agents/skills/vm-vms-license/SKILL.md) | A VMS license bound to the VM's MAC address, placed where v9 or v10 reads it |
| [`vm-vms-install-v9`](.agents/skills/vm-vms-install-v9/SKILL.md) | VMS v9 installed silently in a test VM |
| [`vm-vms-install-v10`](.agents/skills/vm-vms-install-v10/SKILL.md) | VMS v10 installed with its four product setups in a test VM |
| [`vm-vms-use-v9`](.agents/skills/vm-vms-use-v9/SKILL.md) | Using VMS v9 in a VM: applications, sign-in, a virtual camera |
| [`vm-vms-use-v10`](.agents/skills/vm-vms-use-v10/SKILL.md) | The same for VMS v10 |
| [`vm-vms-use-camera`](.agents/skills/vm-vms-use-camera/SKILL.md) | A real lab camera in a VMS test VM: the VM on the host's external switch for the cameras' network, the recorder's new address, the camera added |

Each skill is a folder under `.agents/skills` with a `SKILL.md`, an
`agents/openai.yaml` and its `scripts`. The scripts do the work; the skill
text says which to run and how to read the result. The skills call each
other's scripts, so they are installed as a set.

## How it fits together

```text
 OS images folder (ISO) --vm-create-new--> VM: fresh Windows, updates, checkpoint "clean"
                                              |
                               vm-create-template: + nightly task (updates, new "clean")
                                              v
                                        template VM (Off)
                                              |
                                       vm-create-test (copy)
                                              v
                                    test VM (running, parked when unused)
                                              |
                       vm-vms-license -> vm-vms-install-v9 / v10 -> vm-vms-use-v9 / v10
```

- **Settings**, one file per user: `~\.vm\settings.md`, a table with the OS
  images folder, the VM and template folders, the default template, the VMS
  build share, the license file, the camera clips folder, the switch for lab
  cameras and VM hardware. The
  scripts read it themselves; the template is
  [`settings.template.md`](.agents/skills/vm-use/settings.template.md).
- **Accounts**, one file per user: `~\.vm\secrets.json`. `vm-default` is the
  Windows administrator of every VM created from an ISO, `vm:<VM name>` an
  account of one VM, `vms-default` the VMS application account.
- **A template** is a VM with `Template` in its name that stays Off. Its task
  `HyperVNightlyUpdate-<VM ID>` runs as SYSTEM, so its account is also kept
  machine-encrypted in `.agents/skills/vm-create-template/.state/<VM ID>`,
  with the run logs. Nothing else starts, changes or deletes a template.
  Its disk file only grows; `Optimize-Template.ps1` compacts it on the
  user's request. A copy starts from the template's `clean` checkpoint, also
  when an update run that did not finish left changes after it.
- **A test VM** is an independent copy in its own folder with its own
  computer name and a `clean` checkpoint. A one-time task `VMUsePark-<VM ID>`
  parks it after 10 minutes (state saved, memory freed). The timer postpones
  while a script holds the VM lock. The VM resumes at the next use.
  [vm-use](.agents/skills/vm-use/SKILL.md#keep-automatic-parking-armed)
  cancels parking only on explicit request and checks for running test VMs
  without a timer before finishing. `Reset-TestVM.ps1` restores `clean` or
  a selected checkpoint and `Remove-TestVM.ps1` deletes the VM. Each
  requires the user's request for that VM.
- **The host's GPU.** `Set-VMGpu.ps1` gives one test VM a share of the host's
  NVIDIA or Intel GPU and copies the host's driver files into it; run it
  again after a host driver update. Hyper-V cannot save the state of such a VM
  or make checkpoints of it, so parking shuts it down, and templates never get
  one.
- **The nightly run** is skipped when the host is off or asleep without wake
  timers, and is not caught up in the daytime. `Show-VMs.ps1` shows each
  template's last run. When Windows refuses to commit installed updates
  before the restart (access denied), the run restarts Windows anyway, which
  finishes them; refused again after that restart, the run fails and keeps
  the old checkpoint.
- **VMS** needs a license bound to the VM's MAC address, which is made static,
  and a second disk `D:` for recordings. The installers reach the VM on a
  temporary disk, because a VM is not assumed to reach the build share.
- **Elevation.** Hyper-V needs an administrator. Every script runs through
  `vm-use/scripts/Invoke-Elevated.ps1`, which shows one UAC prompt, hides the
  elevated console and streams the output back. Several scripts can run as
  steps of one call, so a whole task costs few prompts.
- **The desktop.** `Invoke-VMDesktop.ps1` runs a file of mouse, keyboard and
  screenshot actions on a VM's console in one call; `waitfor` lines check a
  pixel's colour before each screen's input, so one file can walk through
  many screens and stop with a screenshot where one is different. The VMS
  use skills keep ready files in their `actions` folders; with those, a VMS
  test VM with a camera and live video (v9 or v10) is one call of about 20
  minutes.

## Managing local test VMs

Start with [the inventory and examples](.agents/skills/vm-use/references/management.md).
New ticketed VMs remember their work key across sessions. Pass the same
`-Work MS-1234` to `Invoke-Elevated.ps1` when resuming the task. Existing
VMs can be assigned explicitly. The key helps coordinate work, and a
per-VM lock prevents simultaneous operations. Each wrapper invocation
gets a unique log, even when two tasks start the same script together.
Use a distinct path per run if overriding it with `-LogPath`.

- Use `Show-VMs.ps1` for resources, owners, holds and parking history.
  Inventory is read-only by default. Scope `-RepairParking` to the test
  VMs used by the task. For long tests, a timed hold expires automatically.
- `Test-VMHealth.ps1` checks Windows and Hyper-V without starting the VM.
  A TCP target is optional. Creation and resume report available resources.
- Preview a named checkpoint or temporary network disconnection with
  `-WhatIf`. The network test schedules and verifies an automatic reconnect
  before disconnecting any guest adapter. Keep this checkout in place
  until the guest connections are restored.
- [Desktop evidence](.agents/skills/vm-use/references/desktop.md#evidence)
  records steps, pixel checks and screenshots in Markdown and JSON.
  Check screenshots marked `REVIEW` manually.

Run `.\scripts\tests\Test-LocalManagement.ps1` under Windows PowerShell
5.1 with the Hyper-V module installed for offline regression checks.
The tests use simulated VMs, Task Scheduler and recording jobs.

## Requirements

- Windows with Hyper-V, Windows PowerShell 5.1 and a host account that can
  elevate.
- Read access to the folders named in the settings file.
- For recordings: `ffmpeg` and `ffprobe` with libx264 on the host.
- For VMS: the Azure CLI signed in (`az login`) with read access to the
  legacy repository in Azure DevOps, from which the license signing keys are
  read.
- Free space: a copy needs its template's size; a VM from an ISO about 35 GB;
  VMS v10 about 15 GB more plus twice its setups.

## Notes

- The nightly tasks run the scripts from this checkout. After moving it,
  register each template again (`vm-create-template`). Switching to a branch
  without the scripts makes the next nightly run fail.
- Generated files stay out of git: `.state/` (template accounts, config,
  logs), `.cache/` and `License*.lic`.
- Nothing is rolled back when a step fails: VMs, files and logs are left for
  inspection, and the script says what is left.
- [`Validation.txt`](Validation.txt) records what was checked for each
  change, and what was not.
