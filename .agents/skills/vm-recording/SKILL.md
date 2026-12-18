---
name: vm-recording
description: Record a video of a Hyper-V test VM's screen - a silent MP4 of its console for a number of seconds or while a list of mouse and keyboard actions runs, checked with ffprobe, with its last frame as a PNG and an optional animated GIF or WebP. Use when the user asks for a video, screen recording, demo clip or GIF of something in a test VM.
---

# Recording a test VM's screen

`Record-VMDesktop.ps1` records what the VM's console shows (the basic
session that `vm-use` signs in to and controls), from the host. Nothing is
installed in the VM. Read `vm-use` first; `<skills>` is the folder that holds
this skill's folder.

The host needs `ffmpeg.exe` and `ffprobe.exe` (with the libx264 encoder) on
PATH or in the WinGet links folder. When they are missing the script says so;
ask the user before installing them (`winget install Gyan.FFmpeg`).

## Record

Prepare first, outside the clip: start the application, sign in, and bring
the screen to the starting state with `vm-use` (`Invoke-VMDesktop.ps1`),
checking a screenshot. For a VMS application follow `vm-vms-use-v9` or
`vm-vms-use-v10`: `C:\Program Files\DVMS` in the VM means v9,
`C:\Program Files\Mirasys VMS` means v10. Then record in one call, one UAC
prompt:

```powershell
# while actions run: the recording ends when they are done
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-recording\scripts\Record-VMDesktop.ps1' -Parameters @{
    Name='<vm>'; Path='C:\Temp\work\demo.mp4'; ActionsPath='C:\Temp\work\actions.txt' }

# or a fixed time, when the screen changes by itself
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-recording\scripts\Record-VMDesktop.ps1' -Parameters @{
    Name='<vm>'; Path='C:\Temp\work\live.mp4'; Seconds=15 }
```

| Parameter | Meaning |
|---|---|
| `Name` | the test VM; it is started or resumed |
| `Path` | a new `.mp4` in an existing host folder outside the repositories; a new name for each take |
| `ActionsPath` | actions performed while recording, in the format of `Invoke-VMDesktop.ps1` (vm-use, `references/desktop.md`): `click`, `dblclick`, `text`, `key`, `wait`, `shot` and so on. Their screenshots go to the video's folder |
| `Seconds` | length of the recording; with `ActionsPath` the longest it may get (default 900) |
| `HoldSeconds` | still time before the first and after the last action, default 1.5, so the viewer sees the start and the result |
| `Width`, `FramesPerSecond` | default at most 800 pixels wide, 8 frames per second. The aspect ratio is kept |
| `Gif`, `WebP` | also write an animated GIF or WebP beside the MP4, on the same timeline |
| `NoPark` | keep the VM running afterwards |
| `Evidence` | with `ActionsPath`, write a timestamped Markdown report and JSON timeline alongside the MP4 |

For annotated evidence, set `Evidence=$true`, use a fresh video file name
with letters, digits, dot, underscore or hyphen, and add
[steps and checks](../vm-use/references/desktop.md#evidence) to the action
file. For `demo.mp4`, read `demo.report.md` and `demo.timeline.json`.
Offsets start when the wrapper observes the first frame and are approximate.
Check the video's duration before citing a timestamp. A time limit can
end the clip before the last action. Review screenshots and video for
sensitive data before sharing. Keep evidence local unless asked to publish.

Put `wait` lines between actions so each step can be followed, and a last
`wait` long enough for the result to appear. Take click positions from a
full-size screenshot, not from the video, which is scaled down.

## Result

```text
RECORDING SAVED: C:\Temp\work\demo.mp4
  Video:      h264, 800x500, 14.6 s, 0.1 MB
  Capture:    Sampled 117 frames in 14.5 s (8.1 per second), wrote 117 at 8 per second
  Last frame: C:\Temp\work\demo.last.png
  Also:       C:\Temp\work\demo.gif (0.9 MB)
  VM state:   Running, parks at 14:32 unless used
```

- Exit 0, `RECORDING SAVED`: the file was checked with ffprobe. Look at the
  last-frame PNG before delivering: it must show the intended result. When it
  does not, fix the actions and record again under a new name.
- Exit 1, `RECORDING FAILED: <reason>`. When the actions failed part-way the
  video so far is kept, with a screenshot `failed.png`.
- `Capture` says how many screen samples per second the host managed. Below
  the frame rate asked for, frames are repeated so the video keeps real time.
  Reading the screen gets slower with size: one host managed 8 per second at
  the default 800 pixels and 3.6 at the full 1280, so keep the default width
  for anything that moves.

## Rules

- Record only what was asked for. Keep sign-ins out of the clip: never put
  `user` or `password` actions in a recorded list.
- Deliver the MP4 unless the user asked for a GIF or WebP. Say what is left
  on the VM's screen and the VM's state.
- The recording has no sound, and the mouse pointer does not appear in it.

## In your own script

For something the script does not cover, load the function it uses in a
script run through the wrapper, after `VM-Use.ps1`:

```powershell
. (Get-VMSkillScript vm-recording VM-Recording.ps1)
Save-VMUseRecording -VM $vm -Path (Join-Path $folder 'desktop.mp4') -Seconds 10
```

`-AsJob` records in a background job while the script operates the desktop;
wait for its output line `Recording started` before the first input, and end
it early by creating the file given as `-StopFile`. `Get-VMRecordingInfo`,
`Export-VMRecordingFrame` and `Convert-VMRecording` check and convert a
finished file. `Record-VMDesktop.ps1` shows the whole sequence.
