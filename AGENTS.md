# hyper-v

Agent skills and their PowerShell scripts for Hyper-V test VMs: templates
updated nightly, test VMs copied from them, and VMS installed and used in
them. [README.md](README.md) explains how the parts fit together.

## Agent skills

The skills are under `.agents/skills/`, one folder per skill with a
`SKILL.md`. This list is their index. When a task matches a skill, or the user
names one (`vm-use`, `/vm-use`, `$vm-use`), read its `SKILL.md` completely and
follow it before doing anything else.

- [`vm-use`](.agents/skills/vm-use/SKILL.md): the entry point in every session
  that involves a Hyper-V test VM, including read-only inventory. Its wrapper
  runs every VM operation.
- [`vm-recording`](.agents/skills/vm-recording/SKILL.md): a video of a VM's
  screen.
- [`vm-secrets`](.agents/skills/vm-secrets/SKILL.md): saved accounts.
- [`vm-create-test`](.agents/skills/vm-create-test/SKILL.md): a test VM from a
  template.
- [`vm-create-new`](.agents/skills/vm-create-new/SKILL.md): a VM from a
  Windows ISO.
- [`vm-create-template`](.agents/skills/vm-create-template/SKILL.md):
  templates and their nightly updates.
- [`vm-vms-license`](.agents/skills/vm-vms-license/SKILL.md): a VMS license
  for a VM.
- [`vm-vms-install-v9`](.agents/skills/vm-vms-install-v9/SKILL.md),
  [`vm-vms-install-v10`](.agents/skills/vm-vms-install-v10/SKILL.md):
  installing VMS.
- [`vm-vms-use-v9`](.agents/skills/vm-vms-use-v9/SKILL.md),
  [`vm-vms-use-v10`](.agents/skills/vm-vms-use-v10/SKILL.md): using VMS.
- [`vm-vms-use-camera`](.agents/skills/vm-vms-use-camera/SKILL.md): a real
  lab camera in a VMS test VM.

A new skill needs its folder with `SKILL.md` and `agents/openai.yaml`, a line
here and in `README.md`, and `scripts\install\register-skills.cmd` run again
(`unregister-skills.cmd` removes the links).

## Working on the scripts

- The scripts run under Windows PowerShell 5.1 and need an administrator. Do
  not start them just to try something: use
  `.agents/skills/vm-use/scripts/Invoke-Elevated.ps1`, which keeps their
  output, and say first that a UAC prompt may appear.
- Keep script files ASCII. Windows PowerShell 5.1 reads a file without a byte
  order mark as ANSI.
- Scripts take parameters and ask no questions. The only interactive part is
  the credential dialog of `vm-secrets`. Paths and defaults come from the
  user's settings file (`Get-VMSetting`), never from a constant in a script.
- A skill's text is short and says which script to run; logic belongs in the
  scripts. A helper used by several skills lives in the skill that owns it
  and is loaded with `Get-VMSkillScript`.
- The nightly tasks run `vm-create-new/scripts/Update-VM.ps1` straight from
  this checkout. A change there, or switching to a branch without it, takes
  effect at the next nightly run.
- Never start, change, restore or delete a template VM except through
  `vm-create-template` on the user's request, and leave VMs a task is not
  about alone.
- When behaviour changes, update the skill's `SKILL.md` and `README.md` in the
  same change, and add a dated entry to `Validation.txt` saying what was
  checked and what was not.
- Generated files stay out of git: the `.state/` and `.cache/` folders and
  `License*.lic`.
