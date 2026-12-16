# VM skill settings

The vm-* skills read this file themselves. Change the Value column only. An
empty value means the default from the skills' template. `~` is your user
folder.

| Setting | Value | Used for |
|---|---|---|
| OS images | \\mirafile\Departments\IT\Images | Folder searched, with its subfolders, for Windows ISO files |
| VM folder | C:\VMs | Parent folder of new test VMs |
| Template folder | C:\VMs | Parent folder of new templates |
| Default template | Windows 11 Template | Template copied when none is named |
| Cache folder | | Local copies of ISO files and VMS installers; empty means `.cache` in the VM folder |
| VM processors | 4 | Virtual processors of a VM created from an ISO |
| VM memory GB | 8 | Startup memory of a VM created from an ISO |
| VM disk GB | 127 | Size of the dynamically expanding system disk |
| VM switch | Default Switch | Virtual switch of a VM created from an ISO |
| Nightly update time | 00:00 | Daily update time of a new template, host time, HH:mm |
| VMS builds | \\rdfileserver\builds\DVMS | Build share with the VMS installers and setups |
| VMS license | ~\.vm\License.lic | License file that is re-signed for each VM |
| VMS storage GB | 200 | Size of the recording disk D: added before VMS is installed |
| Camera clips | \\rdfileserver\utils\Videos\Wmv | Folder of .wmv files played as virtual cameras |
| Camera switch | | External virtual switch on the lab cameras' network, for tests with real cameras |
