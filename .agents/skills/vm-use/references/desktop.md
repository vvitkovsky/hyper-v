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
| `waitfor <seconds> <x> <y> <#rrggbb> [<x> <y> <#rrggbb> ...]` | waits until one of the pixels has its colour (each channel within 12); otherwise the run stops there with `failed.png` |
| `if <x> <y> <#rrggbb> <action>` | runs the action only when the pixel has that colour now |
| `also <action>` | runs the action only when the last `if` matched (several actions for one screen, such as closing an error and starting again) |
| `pixel <x> <y>` | prints the pixel's colour |

`Values=@('clip=1900x1200.wmv')` replaces `{clip}` in the lines; a `{name}`
without a value stops the run before any action.

**Do several screens in one call.** Each call is a UAC prompt, so do not
stop after every click to look. Put a `waitfor` before each screen's input,
on a pixel that only that screen has (a field, a button, a highlighted row),
and the run walks through the screens as fast as they appear and stops with
a screenshot where one does not. Take the colours from your screenshots: the
PNG has the console's own pixels, so

```powershell
Add-Type -AssemblyName System.Drawing; $b=[Drawing.Bitmap]::new('C:\Temp\work\shot.png'); $c=$b.GetPixel(420,614); '#{0:x2}{1:x2}{2:x2}' -f $c.R,$c.G,$c.B
```

gives the value to write (no administrator needed). Pick a pixel inside a
plain area, not on text or an edge, and check that the screen before has
another colour there. Before typing, prefer a colour only that screen has
(a coloured button or icon) to a white field: a loading window you have not
seen, such as an application's first-start download, can be white at that
place too. Put `password` only after a `waitfor` on the sign-in
screen it is meant for: it types into whatever has the focus. End the list
with `shot` and read it.

The run prints one line per action and ends with `DESKTOP ACTIONS DONE` and
the parking time (exit 0). A failing action ends it with `DESKTOP ACTIONS
FAILED: <reason>` (exit 1) and a screenshot `failed.png`; the actions after
it were not performed. Leave parking armed between desktop calls. Use
`NoPark=$true` only for an [explicit request to keep the VM running](../SKILL.md#keep-automatic-parking-armed).
Desktop calls can be steps of one `-Steps` call with other scripts, for
example after an install and before a check.

## Evidence

Use `EvidenceName='demo'` with `Invoke-VMDesktop.ps1` for screenshots and
reports, or `Evidence=$true` with `Record-VMDesktop.ps1` for a video too.
Use a new name each time. Write public, literal labels only.

```text
step Open the camera
dblclick 180 260
waitfor 10 54 38 #ffffff
check Camera 1 shows moving video
shot live
```

`step` records a timestamped label. `waitfor` reports the expected and
observed pixels and whether they matched. `check` saves a screenshot and
marks it REVIEW. Verify the actual expectation separately, using the clip
for motion. A successful sequence alone never proves that video is live.
The Markdown report links to the screenshots. The JSON timeline includes
UTC and elapsed seconds. Both include failures when actions stop early.
Keep account details, passwords and other sensitive content out of labels
and captured screens.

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
