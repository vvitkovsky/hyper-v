# A test VM with the host's GPU

`Set-VMGpu.ps1` gives a test VM a share of the host's NVIDIA or Intel GPU (a
Hyper-V GPU partition), so programs in it render, decode and encode video on
the GPU. The host keeps using the GPU at the same time. Add it only when the
user asks for a GPU or the test needs one, because of the limits below.

A new VM with a GPU, in one call:

```powershell
& '<skills>\vm-use\scripts\Invoke-Elevated.ps1' -Steps @(
    @{ ScriptPath='<skills>\vm-create-test\scripts\New-TestVM.ps1'; Parameters=@{ TemplateName='Windows 11 Template'; Name='Windows 11 Test GPU'; NoSignIn=$true } },
    @{ ScriptPath='<skills>\vm-use\scripts\Set-VMGpu.ps1'; Parameters=@{ Name='Windows 11 Test GPU' } })
```

For an existing VM run the second step alone. With VMS, add the GPU after the
installation; the other order is not tested.

| Parameter | Meaning |
|---|---|
| `Name` | the test VM; templates are refused |
| `Gpu` | `Nvidia` or `Intel`, on a host with both. Default: the GPU the VM has now, else NVIDIA, else Intel. Naming the other one replaces it; a VM has one GPU |
| `Remove` | take the GPU away again; a running VM is restarted for it, and the driver files stay in the guest |
| `NoSignIn` | do not sign in on the console afterwards |
| `NoPark` | keep the VM running afterwards |

- It copies the host's driver files into the guest (2 to 3 GB, two to three
  minutes), attaches the GPU and restarts Windows: **open programs in
  the VM close**.
- Exit 0 and `GPU READY: '<vm>' uses <GPU>` after the guest's driver answered
  (NVIDIA: `nvidia-smi`; Intel: Direct3D opens the GPU and offers H.264 or
  H.265 decoding), or `GPU REMOVED`; exit 1 and `GPU FAILED: <reason>`
  with the VM's state and whether it has the GPU now. `NOT signed in` in a
  `GPU READY` line concerns the console only; the GPU works.
- **After a host driver update** run it again: the guest's files must be the
  host's version, and it replaces them when they are not.

## Quick Sync on an Intel GPU

The script puts Intel's Quick Sync runtime in the guest's `System32` and
`SysWOW64`. Without it programs find none: they look for an Intel device, and
in the guest the GPU is a Microsoft device.

Direct3D in the guest lists the Intel GPU twice, and Quick Sync works with the
second one only. A program that takes the first, as ffmpeg does by default,
gets `Error creating a MFX session: -9`. With ffmpeg name the adapter:

```text
ffmpeg -init_hw_device d3d11va=d:1 -init_hw_device qsv=q@d -hwaccel_device q -hwaccel qsv -c:v h264_qsv -i <file> ...
```

VMS opens Quick Sync the way ffmpeg does by default (`FFmpegCodec`,
`Decoder.cpp`), so expect its `Intel` decoding to fail in a VM or fall back to
software; not tried with VMS. To test VMS with hardware decoding use an NVIDIA
GPU. Decoding through Direct3D 11 (`-hwaccel d3d11va`) and encoding with
`h264_qsv` work without naming the adapter.

## Limits while the GPU is attached

- Hyper-V cannot save the VM's state. Parking shuts Windows down instead, so
  programs do not continue where they were. A VM used for a long test by hand
  can use a [timed hold](management.md#parking) with a reason.
- Scheduled parking runs as SYSTEM, which cannot read the user's saved
  accounts. Without another account for the VM, Hyper-V shuts Windows down.
- Hyper-V refuses checkpoints. Make a wanted checkpoint first, or use
  `Remove`, make it, and add the GPU again. Restoring any such checkpoint
  takes the GPU away.
- `Reset-TestVM.ps1` works. `clean` predates the GPU, so afterwards the VM
  has no GPU; run `Set-VMGpu.ps1` again.

## Not in a template

The GPU belongs to each test VM, not to a template. A copy of a template does
not take over the GPU, the template's nightly checkpoint would fail with one,
and the driver files would be out of date after the next host driver update.

## Check that a program uses it

The guest's Task Manager and `GPU Engine` counters show nothing for a GPU
partition. Look at the host instead: `nvidia-smi dmon -s u` shows the load
(`sm`), the decoder (`dec`) and the encoder (`enc`) of all programs on the
host and in VMs together (NVIDIA only). Spotter decodes on the GPU only after a
setting is changed: see `vm-vms-use-v10`.

Tested with Windows 11 in the VM on Windows 11 hosts with an NVIDIA RTX A4000,
and with an NVIDIA RTX PRO 500 and an Intel Arc Pro 140T (integrated) in one
laptop. Not tested: Windows Server guests, two VMs with a GPU at once, other
Intel GPUs, VMS with an Intel GPU. AMD GPUs are not supported by the script.
