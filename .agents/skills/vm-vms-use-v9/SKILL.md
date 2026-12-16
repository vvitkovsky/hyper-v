---
name: vm-vms-use-v9
description: Use Mirasys VMS v9 (DVMS 9.x) inside a Hyper-V test VM - where its applications, services, logs and recordings are, how to start System Manager and Spotter and sign in with the saved VMS account, how to add a virtual camera that plays a .wmv file, and how to check live video and recording. Use after VMS v9 is installed in a test VM (vm-vms-install-v9).
---

# Using VMS v9 in a test VM

Everything here was done on `release-v9.10` (9.10.2, build of 2026-12-10) in
a Windows 11 test VM. Another build can look different: trust your
screenshot over this text, and say so when they disagree.

`<skills>` is the folder that holds this skill's folder. Scripts run through
`<skills>\vm-use\scripts\Invoke-Elevated.ps1`; read `vm-use` first for guest
commands and the console.

## Where things are

| What | Where |
|---|---|
| Product | `C:\Program Files\DVMS`: `DVR` (recorder), `SystemManagement`, `VAU` (application launcher), `Export`, `IncidentReporting`, `StorageLocker`, `Licenses` |
| Services | `DVRServer` (recorder, ports 5009 and 5011), `SMServer` (system management, 5008), `WDServer` (watchdog, 5010), `NATSService`, `ADVExportService`, `ADVIncidentReporting`, `ADVStorageLocker` |
| Logs | `C:\Program Files\DVMS\<folder>\logs` |
| Recorder settings, drivers, clips | `C:\Program Files\DVMS\DVR` |
| Recordings | `D:\dvr\materials` (pre-allocated `.dat` files; the disk on the host stays small) |
| License | `C:\Program Files\DVMS\Licenses\License.lic` |
| System Manager, Spotter, System Monitor | shortcuts on the desktop and in the Start menu (`DVMS`); each starts `C:\Program Files\DVMS\VAU\Vau.exe -c systemmanager.xml -s 127.0.0.1` (or `spotter.xml`, `systemmonitor.xml`) |

Service state: `Invoke-Command -VMId $vm.Id -Credential $cred { Get-Service DVRServer,SMServer,WDServer }`.

## Camera and live video in one call

For a fresh installation, one elevated call (one UAC prompt) signs in, adds
a virtual camera, opens it live in Spotter and checks the recording. It can
also be the end of the install call (`vm-vms-install-v9`), which makes the
whole task one prompt. Pick the clip first, without administrator:
`<skills>\vm-vms-use-v9\scripts\Copy-VMSCameraClip.ps1 -List` (the first is
the default; names with spaces cannot be used).

```powershell
$vm = '<vm>'; $clip = '1900x1200.wmv'; $shots = '<existing scratch folder>'; $a = '<skills>\vm-vms-use-v9\actions'
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -Steps @(
    @{ ScriptPath='<skills>\vm-vms-use-v9\scripts\Copy-VMSCameraClip.ps1'; Parameters=@{ Name=$vm; Clip=$clip } },
    @{ ScriptPath='<skills>\vm-use\scripts\Invoke-VMDesktop.ps1'; Parameters=@{ Name=$vm; ActionsPath="$a\first-start-system-manager.txt"; Folder=$shots } },
    @{ ScriptPath='<skills>\vm-use\scripts\Invoke-VMDesktop.ps1'; Parameters=@{ Name=$vm; ActionsPath="$a\add-camera.txt"; Folder=$shots; Values=@("clip=$clip") } },
    @{ ScriptPath='<skills>\vm-use\scripts\Invoke-VMDesktop.ps1'; Parameters=@{ Name=$vm; ActionsPath="$a\first-start-spotter.txt"; Folder=$shots } },
    @{ ScriptPath='<skills>\vm-vms-use-v9\scripts\Test-VMSRecording.ps1'; Parameters=@{ Name=$vm } })
```

It takes five to eight minutes. Then look at three screenshots in `$shots`:
`license-information.png` (green ticks, the VM's MAC), `camera-saved.png`
(the status bar says `Settings were updated`) and `camera-1-live.png` (the
picture with the time and `Camera 1`). Each step waits for its screen
before it types or clicks; when a screen does not come, the run stops with
`DESKTOP ACTIONS FAILED` and `failed.png`. Then continue by hand from that
screen with the sections below. The files are for the 1280x800 console of a
Windows 11 test VM and the build named at the top; a second camera with
`add-camera.txt` is not tested.

## The desktop by hand

Work in the applications' windows with `Invoke-VMDesktop.ps1`; its action
format and rules are in vm-use `references/desktop.md`. The other ready
action files start an application and take a screenshot
(`start-system-manager.txt`, `start-spotter.txt`) or sign in
(`sign-in.txt`):

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-use\scripts\Invoke-VMDesktop.ps1' -Parameters @{
    Name='<vm>'; ActionsPath='<skills>\vm-vms-use-v9\actions\start-system-manager.txt'; Folder='<scratch folder>' }
```

Batch: put several screens in one action file with a `waitfor` before each
(see `references/desktop.md`), and put desktop calls into the same `-Steps`
call as `Copy-VMSCameraClip.ps1` or `Test-VMSRecording.ps1`.

## Sign in

Each application has its own login window, titled with the system it logs on
to (`127.0.0.1:5008`, the VM's own system management service). It opens with
the focus in Username.

1. Run `actions\start-system-manager.txt` (or `start-spotter.txt`) and look
   at the screenshot. The first start of an application takes up to a minute
   (it is downloaded from the server first); Spotter's first sign-in stays at
   "99% Constructing profile" for one to three minutes more. Start Spotter
   with the desktop shown (Win+D, `key 0x44 hold 0x5B`): started while
   System Manager is in front, its windows open behind it. Right after an
   installation the launcher can say "Failed to login to the server": the
   server is not ready yet; close it, wait half a minute and start again.
2. If it shows the login window with the caret in Username, run
   `actions\sign-in.txt`. It types the saved account `vms-default`
   (`vm-secrets`) without printing it. Never run it on any other screen: it
   would type the password into whatever has the focus.
3. A **License Agreement** appears at each application's first sign-in.
   Accepting it in test VMs is the repository owner's standing decision:
   tick "do not show again" and confirm (the green check in System Manager,
   `Agree` in Spotter). If you may not accept agreements, ask the user to.
4. System Manager then shows **License Information**: every line should have
   a green check and the MAC should be the VM's. Close it with the green
   check. A red line means the license does not fit; see `vm-vms-license`.

Every start asks for the sign-in again. If `vms-default` is missing, use
`vm-secrets` to have the user save it. If the window rejects it, report that
and stop; do not try other passwords and do not create or change VMS users
unless asked.

## Add a virtual camera

The installation already has its recorder: the second tab of System
Manager's left pane (VMS servers) lists `Local recorder (<VM address>:5009)`.
The recorder's `ASFSyncCapture` driver plays a `.wmv` file from the
recorder's own folder as a camera, in a loop.

1. Copy a clip (default: the smallest `.wmv` of the `Camera clips` setting):

   ```powershell
   & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-vms-use-v9\scripts\Copy-VMSCameraClip.ps1' -Parameters @{ Name='<vm>' }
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
   `ASFSyncCapture` (second in the list; typing letters jumps one letter at a
   time, so use the mouse); Address: the file name; leave port, user name and
   password. Confirm.
4. **Accept IP camera driver** lists the clip as model with `Use` ticked:
   confirm. The hardware list now has `Camera 1`, and `Used camera licenses`
   counts it. Confirm Hardware Settings; the status bar says `Settings were
   updated`.
5. One clip is one camera. For a second camera copy another clip
   (`Clip='<name>'`) and add it the same way.

## Check live video and recording

- **Live:** start Spotter, sign in, expand `Cameras` in the left tree and
  double-click `Camera 1`. The picture shows the camera name and the current
  time.
- **Recording** (continuous by default), without the desktop:

  ```powershell
  & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-vms-use-v9\scripts\Test-VMSRecording.ps1' -Parameters @{ Name='<vm>' }
  ```

  `RECORDING` (exit 0) means the material files on `D:` were written while it
  watched; `NOT RECORDING` (exit 1) gives the reason. It watches for up to
  `Seconds` (default 120; the recorder writes about every 30 s), so allow
  three minutes for the call.
- Playback in Spotter was not tried.

## Not covered

System Monitor, users and profiles, alarms, VCA and PTZ. Work them out on the
console with screenshots, and add what you confirm here. Real lab cameras:
`vm-vms-use-camera`.
