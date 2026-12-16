---
name: vm-vms-use-camera
description: Test Mirasys VMS in a Hyper-V test VM with a real lab camera instead of a virtual one - move the VM to the host's external switch on the cameras' network so the camera's UDP video and pushed events (Axis LPR) reach the recorder, point System Manager at the recorder's new address, add the camera with its driver, and clean up. Use after VMS is installed in a test VM (vm-vms-install-v9 or v10) when a test needs a real camera.
---

# A real lab camera in a VMS test VM

Done on VMS 9.10.2 (2026-12-15, MS-11249) and on a v10 `main` build
(2026-12-16), both with an Axis camera. Trust your screenshots over this text
and add what you confirm.

`<skills>` is the folder that holds this skill's folder. Read `vm-use` first
for the wrapper and scope rules, and `vm-vms-use-v9` or `vm-vms-use-v10` for
signing in and the System Manager screens.

## Why the network matters

On the Default Switch the VM reaches a camera through the host's NAT, but
the camera cannot reach the VM: RTP video over UDP and events the camera
pushes to the recorder (Axis LPR, for example) never arrive. The VM needs
the host's external switch on the cameras' network, named by the vm-use
setting `Camera switch`. The switch is the host's and stays between tests.

## Steps

1. **The camera:** the user gives its address. Its login is saved as a
   `vm-secrets` entry, for example `camera-<address>` with `-Purpose 'Lab
   camera login'`: the user types it into the Windows dialog, and it never
   passes through chat.
2. **Network:**

   ```powershell
   & '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -ScriptPath '<skills>\vm-vms-use-camera\scripts\Connect-VMCameraNetwork.ps1' -Parameters @{ Name='<vm>'; CameraAddress='<camera IP>' }
   ```

   Exit 0 and `CAMERA NETWORK READY: '<vm>' on '<switch>', address <IPv4>`;
   exit 1 and `CAMERA NETWORK FAILED: <reason>`, which says whether the VM
   was already moved. The address is the guest's lease obtained after the
   move; a guest with a static address is not moved. `CameraAddress`
   (optional) checks that the guest reaches the camera on TCP `CameraPort`
   (default 80, 443 for an HTTPS-only camera); it does not prove that the
   camera reaches the guest. `NoPark=$true` keeps the VM running. Put it in
   the same `-Steps` call as the next desktop step to save a prompt.
3. **v9: the recorder's new address.** The guest got a new address, and
   System Manager keeps connecting to the recorder at the old one. In System
   Manager: System settings, **Change VMS server addresses**, double-click
   the recorder's row, enter the new address and confirm with the green
   check twice. Not needed in v10: the recorder showed its new address by
   itself.
4. **Add the camera** as `vm-vms-use-v9` or `vm-vms-use-v10` adds a virtual
   one (Hardware, add device), with the camera's driver (`NewAxisIPCapture` for Axis) and its
   address. Type the login into the dialog's fields with the desktop
   actions `user <entry>` and `password <entry>` (vm-use, desktop helpers),
   which never print it. In v10 both fields already hold text (`<default>`):
   click the field and press Ctrl+A (`key 0x41 hold 0x11`) before each.
5. **v10: "No signal" in Spotter.** The VMS installer's firewall rules are for
   Domain and Private networks only, and Windows can take the cameras' network
   for a Public one; it then drops the camera's UDP video. In System Manager:
   Cameras, the camera, tab General, Transport Type `RTP over RTSP`. Leave the
   guest's firewall as it is unless the user asks.
6. **Check** live video in Spotter and, for LPR, that the recorder log
   (`C:\Program Files\DVMS\DVR\logs\DVRLog.txt` in v9, the folder
   `C:\Program Files\Mirasys VMS\VmsRecorderService\logs` in v10) shows the
   camera's events. LPR is not tested in v10.

## Afterwards

- Tell the user when the test is done, also after a failure, so they can
  give the camera back. Remove its `vm-secrets` entry when the user agrees.
- A VM that stays for other tests can go back with
  `SwitchName='Default Switch'`. System Manager then most likely needs step
  3 again (not tried).
- Leave the switch on the host.

## The switch

The user creates the switch, once per host; never create one yourself, and
`Connect-VMCameraNetwork.ps1` never does. Binding a switch to a network
adapter moves the host's own address on that adapter to `vEthernet
(<switch>)`, so the host's connection on it drops for a moment, and the
wrong adapter cuts the host off. When the setting is empty or the switch is
missing, tell the user and give them the command to run in an elevated
PowerShell, with the adapter that is on the cameras' network:

```powershell
New-VMSwitch -Name 'External TestNetwork' -NetAdapterName '<adapter on the cameras network>' -AllowManagementOS $true
```

Then put the switch's name in the `Camera switch` setting when they ask.
