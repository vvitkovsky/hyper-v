# Basic-session screenshots, mouse and video

These helpers run on the Hyper-V host and act on the same console shown by
VMConnect in basic session mode. They are available to clean and DVMS copies
as soon as the VM is running. The guest needs no capture software. Use the
[sign-in procedure](use.md#the-console) when the task needs the signed-in desktop.

## See and control the desktop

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

## Record a demonstration

The host needs `ffmpeg.exe` on PATH with the libx264 encoder. The screenshot
and mouse helpers use Windows components. For an on-demand, silent H.264 MP4:

```powershell
Save-VMUseRecording -VM $vm -Path (Join-Path $folder 'desktop.mp4') -Seconds 10
```

For an interaction, use `-AsJob` within the same wrapper call. Wait for the
first captured frame before sending input. Choose a duration that includes
the whole interaction and a moment to show the final state.

```powershell
$job = Save-VMUseRecording -VM $vm -Path (Join-Path $folder 'interaction.mp4') -Seconds 15 -AsJob
try {
    while ((Receive-Job $job -Keep -ErrorAction Stop) -notcontains 'Recording started') {
        if ($job.State -in 'Completed','Failed','Stopped') { throw "Recorder ended: $($job.State)" }
        Start-Sleep -Milliseconds 200
    }
    # Perform the requested actions on $vm here.
    Receive-Job $job -Wait -ErrorAction Stop
} finally {
    Wait-Job $job | Out-Null
    Remove-Job $job
}
```

The default video is at most 800 pixels wide and targets 8 frames per second.
Set `-Width` and `-FramesPerSecond` when needed. Capture preserves aspect ratio
and repeats frames when the host samples slowly. For precise mouse targeting,
use a full-resolution screenshot. Use `ffprobe` to check the MP4 duration and
dimensions, then inspect a frame showing the intended result. Record only the
requested interaction and keep sign-in credentials outside the clip.
