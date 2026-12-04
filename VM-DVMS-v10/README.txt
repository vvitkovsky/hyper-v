DVMS v10 test VM (main branch) from a maintained template

Run New-VM-DVMS-v10.cmd and approve administrator elevation. It prepares the VM
as ..\VM-DVMS\New-VM-DVMS.cmd does, but instead of one DVMS installer it runs
the product setups of a v10 build, silently and in this order:
  Main Server      \\rdfileserver\builds\DVMS\VmsMainServer\<version>\VmsMainServerSetup.exe
  Recorder         \\rdfileserver\builds\DVMS\VmsRecorder\<version>\VmsRecorderSetup.exe
  System Manager   \\rdfileserver\builds\DVMS\VmsSystemManager\<version>\VmsSystemManagerSetup.exe
  Spotter Desktop  \\rdfileserver\builds\DVMS\VmsSpotter\<version>\VmsSpotterSetup.exe
The Main Server setup installs the .NET runtimes, PostgreSQL, MongoDB, SQL
Server Express with Management Studio, System Management and the VMS services
(NATS, Consul, IAM, SSO, reverse proxy, observability and the others) from the
folders next to its exe. The Recorder setup installs the Recorder and Watchdog
and uses the SQL Server Express instance the Main Server setup installed. The
Recorder Proxy is not installed: it is only for 9.x recorders and must not run
on a V10 Recorder's PC, where both would need port 8280.

All questions come first, so the slow steps then run unattended:
  Template to copy [1]:           (as in ..\VM-DVMS\README.txt)
  New VM name [Windows 11 Test]:
  Destination [A:\VMs\<chosen name>]:
  Windows computer name [WIN11-Test]:
  DVMS version [<number of main>]: (numbered; only versions that have all four
                                   setups are listed)
  License file [<this folder>\License.lic]:
Press Enter to accept each default. When there is no License.lic in this folder,
the default is ..\VM-DVMS\License.lic.

WHAT IT DOES
1. Steps 1-7 of ..\VM-DVMS\README.txt: checks, license decode, template copy
   and rename with the D: storage disk, static MAC, license re-signed for it.
   The license is written into the VM as
   C:\Program Files\Mirasys VMS\Licenses\License.lic, where v10 reads it.
2. Before the VM is created, finds the four setups of the version and every
   file in their folders, except the build-rotation folders of earlier builds
   (Redists, Services, PostgreSQL, MongoDB, MS SQL and System Management for
   the Main Server; Redists, Services and MS SQL for the Recorder; the client
   setups are one file each). A missing setup stops the run: a build may still
   be publishing.
3. Caches the files on the host under
   .cache\setups\<server>\<share>\<path> (reused while size and time match;
   files the current build no longer has are removed) and puts them on the
   install media disk (see ..\VM-DVMS\README.txt, step 8) as
   <product folder>\<path>, for example VmsMainServer\Services\VmsIamService.msi,
   so each setup finds its media next to it. Windows sees the disk as
   C:\DVMSSetup\Media; nothing is copied into Windows.
4. Runs each setup from the disk:
     <setup>.exe /quiet /norestart /log C:\DVMSSetup\Logs\<product>.log
   The Recorder also gets
     STORAGE=manual STORAGE_DISKS=D: RECORDING_MODE=continuous
   (-RecordingMode motion records on motion instead; a silent Recorder
   installation has no default mode). Every other setting is the setup's
   default: PostgreSQL superuser postgres/postgres, MongoDB admin/admin,
   domain mirasys.local with hosts-file entries and a self-signed certificate,
   firewall exceptions on, and main server 127.0.0.1 for the clients.
   Burn writes each package's log next to the setup's log. The logs go to
   "<destination>\Install logs" after each setup. 3010 restarts Windows before
   the next setup. Before each setup the script also restarts Windows when a
   restart is pending (the WindowsUpdate RebootRequired or Component Based
   Servicing RebootPending key), which the setups refuse with 0x81F40001: the
   installations before System Manager can leave one without returning 3010.
   A setup that still returns 0x81F40001, or returns 1603 (a failure it rolled
   back), runs once more, logging to <product>-2.log; the first Main Server
   run on a new VM once failed that way in the NATS MSI and then passed. Any
   other exit code stops the run. The install media disk is then detached and
   deleted.
5. Confirms that the four products are registered (Mirasys VMS Main Server,
   Recorder, System Manager and Spotter Desktop), that D: is present and the
   license file is still there, and warns about VMS* Windows services that are
   not running. The recorder, watchdog and system management services are
   delayed-start, which Windows starts about two minutes after a restart. The
   script starts the stopped ones itself instead of waiting for that, then
   waits, at most until Windows has been up for 5 minutes, while any are still
   stopped. The VM is left running.

PARAMETERS (all optional; supplying one skips its question)
  -Name, -Destination, -ComputerName, -Version, -LicensePath, -TemplateName,
  -CheckpointName, -BuildRoot, -LegacyRepositoryUrl, -LegacyBranch (where the
  license keys are read in Azure DevOps; see ..\VM-DVMS\README.txt),
  -InstallTimeoutMinutes (default 120, for each setup),
  -StorageSizeGB (default 200), -RecordingMode (continuous or motion, default
  continuous), -NoPause
Example:
  .\New-VM-DVMS-v10.ps1 -Name 'DVMS v10' -ComputerName 'DVMS-V10' -Version main -LicensePath D:\License.lic

REQUIREMENTS
- Everything ..\VM-DVMS\README.txt lists; this script uses its DVMS-License.ps1,
  DVMS-Build.ps1, DVMS-Storage.ps1 and DVMS-Media.ps1.
- Free space on the cache drive for the setups (about 6.5 GB for main), and on
  the VM drive for the template copy, twice that and 15 GB more. The Main
  Server setup itself needs 16 GB free on the VM's C:.

FAILURES
Nothing is deleted on failure. The VM, its files, the host license copy, the
install media disk (still attached and mounted) and any logs are kept for
inspection, and the VM is left as it is.

License*.lic files and .cache are excluded from git.
