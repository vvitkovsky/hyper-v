# Basic-session screenshots, mouse and keyboard

These helpers run on the Hyper-V host and act on the same console shown by
VMConnect in basic session mode. They are available to every test VM, with or without VMS,
as soon as the VM is running. The guest needs no capture software. Use the
[sign-in procedure](use.md#the-console) when the task needs the signed-in desktop.

## A list of actions in one call

`Invoke-VMDesktop.ps1` runs a text file of actions on the console in one
elevated call, so a whole step in a window costs one UAC prompt. It starts or
resumes the VM but does not sign in: the console must already be signed in
(`New-TestVM.ps1` and the install scripts do it, as their `State:` or
`Console:` line says; otherwise `Connect-VMUseConsole`, see
[use.md](use.md#the-console)).
`Folder`, where screenshots go, must exist.

```text
run notepad
wait 3
text Hello from the host
key 0x41 hold 0x11
shot after-typing
```

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-use\scripts\Invoke-VMDesktop.ps1' -Parameters @{
    Name='Windows 11 Test'; ActionsPath='C:\Temp\work\actions.txt'; Folder='C:\Temp\work' }
```

| Action | Effect |
|---|---|
| `shot <name>` | screenshot to `<Folder>\<name>.png`; a name already used there gets `-2`, `-3`, and the output line names the file |
| `wait <seconds>` | pause |
| `run <command line>` | Win+R, the command line, Enter |
| `text <text>` | types the rest of the line |
| `user <secret>`, `password <secret>` | types the user name or password of a `vm-secrets` entry; the value is never printed |
| `key <code> [hold <code> ...]` | virtual-key codes: 13 Enter, 9 Tab, 27 Esc, 32 Space, 37-40 arrows; hold 0x10 Shift, 0x11 Ctrl, 0x12 Alt, 0x5B Windows |
| `click`, `dblclick`, `rclick`, `move` `<x> <y>` | mouse, in pixels of a screenshot |
| `drag <x> <y> <toX> <toY>`, `wheel <x> <y> <delta>` | drag with the left button; scroll (120 is one notch up) |

End a list with `shot` and read the PNG before sending the next list: decide
each click from what the last screenshot shows. Put `password` in a list only
when the last screenshot shows the sign-in field it is meant for with the
focus about to be there; it types into whatever has the focus.

The run prints one line per action and ends with `DESKTOP ACTIONS DONE` and
the parking time (exit 0). A failing action ends it with `DESKTOP ACTIONS
FAILED: <reason>` (exit 1) and a screenshot `failed.png`; the actions after
it were not performed. `NoPark=$true` keeps the VM running afterwards.

## See and control the desktop from your own script

In a script run through `Invoke-Elevated.ps1`, load `VM-Use.ps1` and start or
resume the selected VM as in [Working in a VM](use.md). Keep the resulting
`$vm` object. Set `$folder` to an existing host scratch directory outside the
repositories. Use a fresh output filename for each capture.

```powershell
$screen = Save-VMUseScreenshot -VM $vm -Path (Join-Path $folder 'before.png')
$screen.FullName
```

Open the PNG and choose a target on the current desktop. The PNG uses the
native resolution. Mouse coordinates are zero-based pixels from its top left.
If a viewer scales the image, use the original pixel coordinates. Measure
again after the display resolution or window layout changes.

```powershell
Send-VMUseMouse -VM $vm -X 320 -Y 240                 # move
Send-VMUseMouse -VM $vm -X 320 -Y 240 -Button Left    # Left, Right or Middle
Send-VMUseMouse -VM $vm -X 320 -Y 240 -Button Left -DoubleClick
Send-VMUseMouse -VM $vm -X 320 -Y 240 -ToX 400 -ToY 280  # left drag
Send-VMUseMouse -VM $vm -X 320 -Y 240 -WheelDelta 120    # scroll up
```

Combine mouse actions with `Send-VMUseKey` and `Send-VMUseText`. Inspect the
screen after an action changes focus and before entering sensitive input.
A dark display can be asleep. Tap Shift and capture again. A locked desktop
or first-sign-in privacy page needs attention before application input.

## Record a video

Recording the screen as an MP4, also while a list of actions runs, is the
`vm-recording` skill (`Record-VMDesktop.ps1`).
