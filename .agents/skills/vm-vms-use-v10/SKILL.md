---
name: vm-vms-use-v10
description: Use Mirasys VMS v10 inside a Hyper-V test VM - where its applications, services, logs and recordings are, how to start System Manager and Spotter Desktop and sign in with the saved VMS account, how to add the recorder and a virtual camera that plays a .wmv file, and how to check live video and recording. Use after VMS v10 is installed in a test VM (vm-vms-install-v10).
---

# Using VMS v10 in a test VM

Everything here was done on a `main` build of 2026-12-11 in a Windows Server
2025 test VM. A different build can look different: trust your screenshot
over this text, and say so when they disagree.

`<skills>` is the folder that holds this skill's folder. Scripts run through
`<skills>\vm-use\scripts\Invoke-Elevated.ps1`; read `vm-use` first for guest
commands and the console.

## Where things are

| What | Where |
|---|---|
| Products | `C:\Program Files\Mirasys VMS`, one folder per service |
| Services | 35 Windows services named `Vms*`; the recorder is `VmsRecorderService`, system management `VmsSystemManagementService` |
| Logs | `C:\Program Files\Mirasys VMS\<service>\logs` |
| Recorder settings, drivers, clips | `C:\Program Files\Mirasys VMS\VmsRecorderService` |
| Recordings | `D:\dvr\materials` (pre-allocated `.dat` files; the disk on the host stays small) |
| License | `C:\Program Files\Mirasys VMS\Licenses\License.lic` |
| System Manager, Spotter Desktop | shortcuts on the desktop and in the Start menu (`Mirasys VMS`); both start `C:\Program Files\Mirasys VMS\VAU\VAU.exe -c systemmanager.xml` or `-c spotter.xml`, then `-s 127.0.0.1 -p 9500` |
| Sign-in | in the browser, `https://sso.mirasys.local:9300/login`; the names `*.mirasys.local` are this VM itself (hosts file) |

Service state: `Invoke-Command -VMId $vm.Id -Credential $cred { Get-Service Vms* | Where-Object Status -NE Running }`.
After a restart the recorder, watchdog and system management services start
about two minutes late.

## Recorder, camera and live video in one call

For a fresh installation, one elevated call (one UAC prompt) signs in, adds
the recorder and a virtual camera, opens it live in Spotter and checks the
recording. It can also be the end of the install call (`vm-vms-install-v10`),
which makes the whole task one prompt. Pick the clip first, without
administrator: `<skills>\vm-vms-use-v10\scripts\Copy-VMSCameraClip.ps1 -List`
(the first is the default; names with spaces cannot be used).

```powershell
$vm = '<vm>'; $clip = '1900x1200.wmv'; $shots = '<existing scratch folder>'; $a = '<skills>\vm-vms-use-v10\actions'
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -Steps @(
    @{ ScriptPath='<skills>\vm-vms-use-v10\scripts\Copy-VMSCameraClip.ps1'; Parameters=@{ Name=$vm; Clip=$clip } },
    @{ ScriptPath='<skills>\vm-use\scripts\Invoke-VMDesktop.ps1'; Parameters=@{ Name=$vm; ActionsPath="$a\first-start-system-manager.txt"; Folder=$shots } },
    @{ ScriptPath='<skills>\vm-use\scripts\Invoke-VMDesktop.ps1'; Parameters=@{ Name=$vm; ActionsPath="$a\add-camera.txt"; Folder=$shots; Values=@("clip=$clip") } },
    @{ ScriptPath='<skills>\vm-use\scripts\Invoke-VMDesktop.ps1'; Parameters=@{ Name=$vm; ActionsPath="$a\first-start-spotter.txt"; Folder=$shots } },
    @{ ScriptPath='<skills>\vm-vms-use-v10\scripts\Test-VMSRecording.ps1'; Parameters=@{ Name=$vm } })
```

It takes about three minutes. Then look at three screenshots in `$shots`:
`license-information.png` (green ticks, the VM's MAC), `camera-saved.png`
(the status bar says `Settings were updated`) and `camera-1-live.png` (the
picture with the time and `Camera 1`). Each step waits for its screen
before it types or clicks; when a screen does not come, the run stops with
`DESKTOP ACTIONS FAILED` and `failed.png`. Then continue by hand from that
screen with the sections below. The files are for a 1024x768 console and
the build named at the top; a second camera with `add-camera.txt` is not
tested.

## The desktop by hand

Work in the applications' windows with `Invoke-VMDesktop.ps1`; its action
format and rules are in vm-use `references/desktop.md`. The other ready
action files start an application and take a screenshot
(`start-system-manager.txt`, `start-spotter.txt`) or sign in
(`sign-in.txt`):

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-use\scripts\Invoke-VMDesktop.ps1' -Parameters @{
    Name='<vm>'; ActionsPath='<skills>\vm-vms-use-v10\actions\start-system-manager.txt'; Folder='<scratch folder>' }
```

Batch: put several screens in one action file with a `waitfor` before each
(see `references/desktop.md`), and put desktop calls into the same `-Steps`
call as `Copy-VMSCameraClip.ps1` or `Test-VMSRecording.ps1`.

## Sign in

The applications have no sign-in window of their own: they open the default
browser on the SSO page, and the page hands the result back to the
application.

1. Edge must not ask its own questions. `Install-VMS10.ps1` sets that up; for
   a VM installed another way, or after a checkpoint restore, run
   `<skills>\vm-vms-use-v10\scripts\Set-VMSBrowserPolicy.ps1` with `Name`
   (`BROWSER READY`, or `BROWSER NOT PREPARED: <reason>`).
   Without it Edge shows first-run pages, then "Save your password?" (click
   `Not now`) and "This site is trying to open Mirasys VAU" (click `Open`).
2. Run `actions\start-system-manager.txt` (or `start-spotter.txt`) and look
   at the screenshot.
3. If it shows the Login page with an empty Username field, run
   `actions\sign-in.txt`. It clicks the Username field first, at its place
   on a 1024x768 console with Edge as the VMS start opens it; when your
   screenshot differs, copy the file and put your own positions in its
   `waitfor` and `click` lines. It types the
   saved account `vms-default` (`vm-secrets`) without printing it. It runs
   only when the Login page is on the screen (it checks first). The browser
   remembers the sign-in: the other application, and later starts of either
   (also after all of them and Edge were closed), open without the Login
   page. Spotter's first start can stop on a `Redirecting...` page instead;
   click its green `Go to Spotter` button.
4. A **License Agreement** appears at each application's first start.
   Accepting it in test VMs is the repository owner's standing decision:
   tick "do not show again" and confirm (the green check in System Manager,
   `Agree` in Spotter). If you may not accept agreements, ask the user to.
5. System Manager then shows **License Information**: every line should have
   a green check and the MAC should be the VM's. Close it with the green
   check. A red line means the license does not fit; see `vm-vms-license`.

If `vms-default` is missing, use `vm-secrets` to have the user save it. If the
page rejects it, report that and stop; do not try other passwords and do not
create or change VMS users unless asked.

## Add the recorder (once per installation)

A fresh installation lists no recorder. In System Manager:

1. Second tab of the left pane (VMS servers), first toolbar button (add).
2. In **General Settings**: Name `Recorder`, Address `127.0.0.1`, Port `5009`
   as offered; leave the password and the rest. Confirm with the green check.
3. After some seconds the tree shows `Recorder (<VM address>:5009)` with
   General, Hardware, Cameras, Storage and more, and the status bar says
   `Settings were updated`.

## Add a virtual camera

The recorder's `ASFSyncCapture` driver plays a `.wmv` file from the recorder's
own folder as a camera, in a loop.

1. Copy a clip (default: the smallest `.wmv` of the `Camera clips` setting):

   ```powershell
   & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-vms-use-v10\scripts\Copy-VMSCameraClip.ps1' -Parameters @{ Name='<vm>' }
   ```

   `CAMERA CLIP READY` (exit 0) prints the camera address to enter: the bare
   file name, for example `1900x1200.wmv`. A path does not work. `CAMERA CLIP
   FAILED: <reason>` is exit 1. A `Driver:` line saying `NO ASFSync* file
   found` means the recorder has no virtual camera driver: report it, the
   camera will not work. The `Windows Server Media Foundation:` line is for
   information: in the live test it said `Available` (not installed) and
   the recorder still wrote the clip's video.
2. In System Manager double-click **Hardware** under the recorder, then the
   first button of the bottom row (add device).
3. In **Configure IP Camera**: open the Driver list and click
   `ASFSyncCapture` (typing letters jumps one letter at a time, so use the
   mouse); Address: the file name; leave port, user name and password.
   Confirm.
4. **Accept IP camera driver** lists the clip as model with `Use` ticked:
   confirm. The hardware list now has `Camera 1`, and `Used camera licenses`
   counts it. Confirm Hardware Settings; the status bar says `Settings were
   updated`.
5. One clip is one camera. For a second camera copy another clip
   (`Clip='<name>'`) and add it the same way.

Nothing else adds a camera in v10 for now: no command line or REST call for
it is known.

## Check live video and recording

- **Live:** start Spotter (`actions\start-spotter.txt`), expand `Cameras` in
  the left tree and double-click `Camera 1`. The picture shows the camera
  name and the current time.
- **Recording** (continuous by default), without the desktop:

  ```powershell
  & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-vms-use-v10\scripts\Test-VMSRecording.ps1' -Parameters @{ Name='<vm>' }
  ```

  `RECORDING` (exit 0) means the material files on `D:` were written while it
  watched; `NOT RECORDING` (exit 1) gives the reason. It watches for up to
  `Seconds` (default 120; the recorder writes about every 30 s), so allow
  three minutes for the call.
- Playback in Spotter (the play-backwards button under the picture) showed
  recorded video in one try; it is not checked further here.

## Decode video on the GPU

In a VM with the host's GPU (vm-use `references/gpu.md`) Spotter draws with
the GPU at once, but decodes in software until this is changed. In Spotter:
File, Settings, tab **Video**, tick `Use custom decoding settings`, choose
`Nvidia` for H.264 (and H.265), drag `How many streams are decoded with the
display hardware` to 100%. The Save button is below a 1024x768 screen on that
tab: switch to the tab General first, nothing is lost. `Nvidia` cannot be
chosen when Spotter found no NVIDIA GPU at its start. In a VM with an Intel
GPU do not expect `Intel` to decode on it: see Quick Sync in `gpu.md`.

To see which decoder is used, tick `Show codec` on the tab Display: the
picture then says `H.264 Nvidia HW`, or `H.264 CoreAVC SW` for software. The
virtual camera's `.wmv` clips are not decoded on the GPU; use a real camera
(`vm-vms-use-camera`).

## Not covered

The web clients, users and profiles, alarms, VCA and PTZ. Work them out on the
console with screenshots, and add what you confirm here. Real lab cameras:
`vm-vms-use-camera`.
