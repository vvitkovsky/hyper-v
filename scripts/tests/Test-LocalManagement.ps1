#Requires -Version 5.1
# Offline tests. Use an empty disposable folder and fake VM, guest and scheduler objects.
[CmdletBinding()]
param([string]$ScratchRoot=$env:TEMP)
$ErrorActionPreference='Stop'
$root=(Resolve-Path -LiteralPath $ScratchRoot).Path
$scripts=(Resolve-Path "$PSScriptRoot\..\..\.agents\skills\vm-use\scripts").Path
$leaf='vm-check-'+[guid]::NewGuid().ToString('N')
$dir=Join-Path $root $leaf
$null=New-Item -ItemType Directory -Path $dir
$count=0
function Confirm-Case($Condition,[string]$Label) {
    if (!$Condition) { throw "FAILED: $Label" }
    $script:count++
}
function Confirm-Refusal([scriptblock]$Run,[string]$Expected) {
    try { & $Run | Out-Null } catch {
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
        $script:count++
        return
    }
    throw "Expected refusal: $Expected"
}
$oldWork=$global:VMUseWork
$oldLocks=$global:VMUseLocks
try {
    # Same command and same clock tick, independent result lines.
    $init=Join-Path $scripts 'Initialize-VMUseLog.ps1'
    $paths=& {
        function Get-Date { [datetime]'2026-12-30T12:00:00' }
        1..2 | ForEach-Object { & $init -Name Show-VMs -Folder $dir }
    }
    Confirm-Case ($paths.Count -eq 2 -and $paths[0] -ne $paths[1]) 'unique default logs'
    [IO.File]::AppendAllText($paths[0],'first')
    [IO.File]::AppendAllText($paths[1],'second')
    Confirm-Case ([IO.File]::ReadAllText($paths[0]) -eq 'first' -and [IO.File]::ReadAllText($paths[1]) -eq 'second') 'independent results'
    $custom=& $init -Name Show-VMs -LogPath $paths[1]
    Confirm-Case ($custom -eq $paths[1] -and !(Get-Item -LiteralPath $custom).Length) 'explicit log path'

    . "$scripts\VM-Use.ps1"
    # Run the actual entry points with our already loaded helpers and in-process fakes.
    Set-Content -LiteralPath "$dir\VM-Use.ps1" -Value '# Loaded by test' -Encoding Ascii
    foreach ($file in 'Show-VMs','Park-TestVM','Set-VMWork','Test-VMHealth','Checkpoint-TestVM','Set-VMTestNetwork','Invoke-VMDesktop','Reset-TestVM','Remove-TestVM') {
        Copy-Item -LiteralPath "$scripts\$file.ps1" -Destination $dir
    }
    $fake=[pscustomobject]@{Id=[guid]::NewGuid();Name='Fixture';State='Running';Heartbeat='OkApplicationsUnknown'
        ConfigurationLocation=$dir;SnapshotFileLocation=$dir;MemoryStartup=2GB;MemoryAssigned=1GB}
    $f=[pscustomobject]@{Busy=$false;Timers=@{};Failed=$false;FailNic='';Gpu=$false;Snapshots=@();Restored='';GuestPending=$false
        Free=100GB;Disabled=$false;Cuts=0}
    function Get-VMUseFreeBytes { $f.Free }
    function Get-VMUseTemplates {}
    function Get-VMSettingsPath { 'fixture' }
    function Get-VMSetting { 'test' }
    function Get-VMSecretList {}
    function Get-CimInstance { [pscustomobject]@{FreePhysicalMemory=10MB;TotalVisibleMemorySize=16MB} }
    function Get-VMNetworkAdapter { $nics }
    $nics=@()
    function Get-VM($Id) { if ($Id -and $Id -ne $fake.Id) { throw 'Unexpected ID' }; $fake }
    function Get-VMUpdateInstallations {}
    function Enter-VMUpdateMutex($VMId,[switch]$Network) { if ($f.Busy) { throw 'Busy' }; 'lock' }
    function Exit-VMUpdateMutex {}
    function Get-VMGpuPartitionAdapter { if ($f.Gpu) { 'GPU' } }
    function Get-ScheduledTask($TaskName) { $f.Timers[$TaskName] }
    function Get-ScheduledTaskInfo($TaskName) { $f.Timers[$TaskName] }
    function New-ScheduledTaskSettingsSet { 'settings' }
    function New-ScheduledTaskPrincipal { 'principal' }
    function New-ScheduledTaskAction($Execute,$Argument) { $Argument }
    function New-ScheduledTaskTrigger($At) { $At }
    function Register-ScheduledTask($TaskName,$Trigger,$Action) {
        if ($f.Failed) { throw 'Scheduler failed' }
        $f.Timers[$TaskName]=[pscustomobject]@{State='Ready'; NextRunTime=$Trigger; LastTaskResult=0; LastRunTime=[datetime]::MinValue; Action=$Action}
        if ($f.Disabled) { $f.Timers[$TaskName].State='Disabled' }
    }
    function Unregister-ScheduledTask($TaskName) { $f.Timers.Remove($TaskName) }
    function Get-VMIntegrationService { [pscustomobject]@{Enabled=$true;Name='Heartbeat';PrimaryOperationalStatus='Ok'} }
    function Get-VMUseGuestStatus { [pscustomobject]@{
        HasAddress=$true;Reachable=$true;Pending=$f.GuestPending;Disks=@([pscustomobject]@{Drive='C:';FreeGB=20})} }
    function Get-VMSnapshot { $f.Snapshots }
    function Get-VMHardDiskDrive { [pscustomobject]@{Path="$dir\test.vhdx"} }
    function Get-VHD { [pscustomobject]@{FileSize=1GB} }
    function Test-VHD { $true }
    function Checkpoint-VM($VM,$SnapshotName) {
        $f.Snapshots+=@([pscustomobject]@{Name=$SnapshotName;Id=[guid]::NewGuid();CreationTime=Get-Date})
    }
    function Restore-VMSnapshot($VMSnapshot) { $f.Restored=$VMSnapshot.Name }
    function Stop-VM { throw 'Unexpected stop' }
    function Remove-VM { throw 'Unexpected delete' }
    function Start-VM { throw 'Unexpected start' }
    function Save-VM { $fake.State='Saved' }
    function Get-VMUseFrameSource { 'frame' }
    function Get-VMUsePixel { '#ffffff' }
    function Save-VMUseScreenshot($VM,$Path) { New-Item -ItemType File -Path $Path }
    function Send-VMUseText {}
    $global:VMUseLocks=@{}
    $global:VMUseWork='MS-1'
    $fake.Name='Fixture Template'
    Confirm-Refusal { Start-VMUseVM $fake } 'template'
    $fake.Name='Fixture'
    & "$dir\Set-VMWork.ps1" -Name Fixture
    Confirm-Case ((Read-VMUseState $fake).Work -eq 'MS-1') 'claim'
    $global:VMUseWork='MS-2'
    Confirm-Refusal { Start-VMUseVM $fake } 'belongs to work'
    Confirm-Refusal { Set-VMUseWork $fake -Release } 'belongs to work'
    $global:VMUseWork='MS-1'
    $global:VMUseLocks=@{}
    $f.Busy=$true
    Confirm-Refusal { Start-VMUseVM $fake -NoPark } 'another script'
    & "$dir\Remove-TestVM.ps1" -Name Fixture
    Confirm-Case ($LASTEXITCODE -eq 1 -and !$f.Timers.Count) 'busy delete refusal'
    $f.Busy=$false
    Confirm-Case (!(Get-VMUseParkingStatus $fake).Repairable) 'unmanaged timer'
    $f.Failed=$true
    Confirm-Refusal { Start-VMUseVM $fake } 'Scheduler failed'
    Confirm-Case ((Get-VMUseParkingStatus $fake).Repairable) 'failed first arm remains repairable'
    $f.Failed=$false
    $null=Start-VMUseVM $fake
    $taskName=Get-VMUseParkTaskName $fake
    Confirm-Case ($f.Timers[$taskName].Action -match 'AfterMinutes 10 -Scheduled') 'default schedule'
    & "$dir\Park-TestVM.ps1" -Name Fixture -HoldMinutes 1 -Reason 'Short test'
    Confirm-Case ((Get-VMUsePark $fake) -lt (Get-Date).AddMinutes(2)) 'short hold'
    & "$dir\Park-TestVM.ps1" -Name Fixture -HoldMinutes 60 -Reason 'Long test'
    $hold=Read-VMUseState $fake
    $null=Register-VMUsePark $fake
    Confirm-Case ($hold.Mode -eq 'Hold' -and (Get-VMUseParkingStatus $fake).Held -and
        (Get-VMUsePark $fake) -gt (Get-Date).AddMinutes(59)) 'hold survives activity'
    $f.Timers.Clear()
    Confirm-Case (!(Get-VMUseParkingStatus $fake).Repairable) 'protect active hold'
    $future=(Get-Date).AddMinutes(61)
    $next=Get-VMUseSchedule $hold $future 10
    Confirm-Case ($hold.Mode -eq 'Auto' -and $next -eq $future.AddMinutes(10)) 'expiry'
    & "$dir\Park-TestVM.ps1" -Name Fixture -Cancel -Reason 'Manual'
    Confirm-Case ((Read-VMUseState $fake).Mode -eq 'Keep' -and !(Repair-VMUseParking $fake)) 'keep'
    & "$dir\Park-TestVM.ps1" -Name Fixture -AfterMinutes 10
    $f.Timers[$taskName].State='Disabled'
    Confirm-Case ((Get-VMUseParkingStatus $fake).Problem -match 'disabled') 'disabled timer'
    $f.Timers[$taskName].State='Ready'
    $f.Timers[$taskName].LastRunTime=Get-Date
    $f.Timers[$taskName].LastTaskResult=1
    Confirm-Case ((Get-VMUseParkingStatus $fake).Problem -match 'failed') 'failed timer'
    $f.Timers[$taskName].LastTaskResult=0
    $f.Timers[$taskName].NextRunTime=(Get-Date).AddMinutes(-5)
    Confirm-Case ((Get-VMUseParkingStatus $fake).Problem -match 'overdue') 'overdue timer'
    $f.Timers.Clear()
    & "$dir\Show-VMs.ps1"
    Confirm-Case ($LASTEXITCODE -eq 0 -and !$f.Timers.Count) 'inventory is read only'
    $global:VMUseWork='MS-2'
    & "$dir\Show-VMs.ps1" -RepairParking Fixture
    Confirm-Case ($LASTEXITCODE -eq 1 -and !$f.Timers.Count) 'protect another task'
    $global:VMUseWork='MS-1'
    & "$dir\Show-VMs.ps1" -RepairParking Fixture
    Confirm-Case ($f.Timers.Count -eq 1 -and !(Get-VMUseParkingStatus $fake).Problem) 'repair'
    & "$dir\Test-VMHealth.ps1" -Name Fixture -Target example.invalid -Port 123
    Confirm-Case ($LASTEXITCODE -eq 0) 'healthy'
    $f.GuestPending=$true
    & "$dir\Test-VMHealth.ps1" -Name Fixture
    Confirm-Case ($LASTEXITCODE -eq 2) 'pending reboot'
    $fake.State='Saved'
    & "$dir\Test-VMHealth.ps1" -Name Fixture
    Confirm-Case ($LASTEXITCODE -eq 1 -and $fake.State -eq 'Saved') 'no wake'
    $fake.State='Running'
    & "$dir\Checkpoint-TestVM.ps1" -Name Fixture -Create clean
    Confirm-Case ($LASTEXITCODE -eq 1) 'protect clean'
    $f.Gpu=$true
    & "$dir\Checkpoint-TestVM.ps1" -Name Fixture -Create before
    Confirm-Case ($LASTEXITCODE -eq 1) 'GPU refusal'
    $f.Gpu=$false
    $f.Free=5GB
    & "$dir\Checkpoint-TestVM.ps1" -Name Fixture -Create before
    Confirm-Case ($LASTEXITCODE -eq 1 -and !$f.Snapshots.Count) 'low checkpoint space'
    $f.Free=100GB
    & "$dir\Checkpoint-TestVM.ps1" -Name Fixture -Create before -WhatIf
    Confirm-Case (!$f.Snapshots.Count) 'dry run'
    & "$dir\Checkpoint-TestVM.ps1" -Name Fixture -Create before
    Confirm-Case ($LASTEXITCODE -eq 0 -and $f.Snapshots.Count -eq 1) 'create'
    & "$dir\Checkpoint-TestVM.ps1" -Name Fixture -Create before
    Confirm-Case ($LASTEXITCODE -eq 1 -and $f.Snapshots.Count -eq 1) 'duplicate'
    $fake.State='Off'
    $fake | Add-Member NoteProperty Status 'Operating normally'
    & "$dir\Reset-TestVM.ps1" -Name Fixture -CheckpointName before
    Confirm-Case ($LASTEXITCODE -eq 0 -and $f.Restored -eq 'before') 'named restore'
    $fake.State='Running'
    $nics=@(foreach($i in 1,2) { [pscustomobject]@{Id="nic$i";Name="Adapter $i";SwitchId=[guid]::NewGuid();SwitchName="Switch $i"} })
    $links=@{}
    foreach($nic in $nics){$links[$nic.SwitchId]=[pscustomobject]@{Id=$nic.SwitchId;Name=$nic.SwitchName}}
    function Get-VMSwitch([guid]$Id) { $links[$Id] }
    function Disconnect-VMNetworkAdapter($VMNetworkAdapter) {
        $f.Cuts++
        if ($VMNetworkAdapter.Id -eq $f.FailNic) { throw 'simulated failure' }
        $VMNetworkAdapter.SwitchId=$null; $VMNetworkAdapter.SwitchName=''
    }
    function Connect-VMNetworkAdapter($VMNetworkAdapter,$VMSwitch) {
        $VMNetworkAdapter.SwitchId=$VMSwitch.Id; $VMNetworkAdapter.SwitchName=$VMSwitch.Name
    }
    & "$dir\Set-VMTestNetwork.ps1" -Name Fixture -Restore
    Confirm-Case ($LASTEXITCODE -eq 1 -and !$f.Cuts) 'no plan'
    & "$dir\Set-VMTestNetwork.ps1" -Name Fixture -Seconds 30 -WhatIf
    Confirm-Case ($LASTEXITCODE -eq 0 -and !$f.Cuts -and !(Test-Path (Get-VMUseNetworkPath $fake))) 'network preview'
    $f.Disabled=$true
    & "$dir\Set-VMTestNetwork.ps1" -Name Fixture -Seconds 30
    Confirm-Case ($LASTEXITCODE -eq 1 -and !$f.Cuts) 'no cut with disabled task'
    $f.Disabled=$false
    $f.Failed=$true
    & "$dir\Set-VMTestNetwork.ps1" -Name Fixture -Seconds 30
    Confirm-Case ($LASTEXITCODE -eq 1 -and $nics[0].SwitchName) 'no cut without timer'
    $f.Failed=$false; $f.FailNic='nic2'
    & "$dir\Set-VMTestNetwork.ps1" -Name Fixture -Seconds 30
    Confirm-Case ($LASTEXITCODE -eq 1 -and $nics[0].SwitchName -eq 'Switch 1') 'rollback'
    $f.FailNic=''
    & "$dir\Set-VMTestNetwork.ps1" -Name Fixture -Seconds 30
    Confirm-Case ($LASTEXITCODE -eq 0 -and !$nics[0].SwitchName -and !$nics[1].SwitchName) 'isolation'
    $plan=Get-Content -LiteralPath (Get-VMUseNetworkPath $fake) -Raw | ConvertFrom-Json
    Complete-VMUseNetworkCut $fake 'old'
    Confirm-Case (!$nics[0].SwitchName) 'ignore stale timeout'
    Complete-VMUseNetworkCut $fake $plan.Token
    Confirm-Case ($nics[0].SwitchName -eq 'Switch 1' -and $nics[1].SwitchName -eq 'Switch 2') 'restore original switches'
    & "$dir\Set-VMTestNetwork.ps1" -Name Fixture -Seconds 30 -AdapterName 'Adapter 1'
    Confirm-Case (!$nics[0].SwitchName -and $nics[1].SwitchName) 'single link'
    $nics[0].SwitchName='Manual'
    $nics[0].SwitchId=[guid]::NewGuid()
    & "$dir\Set-VMTestNetwork.ps1" -Name Fixture -Restore
    Confirm-Case ($LASTEXITCODE -eq 1 -and $nics[0].SwitchName -eq 'Manual' -and (Test-Path (Get-VMUseNetworkPath $fake))) 'respect manual switch'
    $nics[0].SwitchName=''; $nics[0].SwitchId=$null
    & "$dir\Set-VMTestNetwork.ps1" -Name Fixture -Restore
    Confirm-Case ($LASTEXITCODE -eq 0 -and $nics[0].SwitchName -eq 'Switch 1') 'manual restore'
    $actions="$dir\actions.txt"
    Set-Content $actions @('step Open menu','text NeverIncludeInput','waitfor 1 1 1 #ffffff','check Picture visible','shot end') -Encoding Ascii
    & "$dir\Invoke-VMDesktop.ps1" -Name Fixture -ActionsPath $actions -Folder $dir -EvidenceName sample
    Confirm-Case ($LASTEXITCODE -eq 0) 'desktop execution'
    $timeline=Get-Content "$dir\sample.timeline.json" -Raw | ConvertFrom-Json
    $report=Get-Content "$dir\sample.report.md" -Raw
    Confirm-Case ($timeline.Events.Count -eq 4 -and $timeline.Events[1].Result -eq 'PASS' -and
        $timeline.Events[2].Result -eq 'REVIEW' -and $report -notmatch 'NeverIncludeInput' -and $report -match 'check-4.png') 'evidence'
    Set-Content $actions 'waitfor 0 1 1 #000000' -Encoding Ascii
    & "$dir\Invoke-VMDesktop.ps1" -Name Fixture -ActionsPath $actions -Folder $dir -EvidenceName failure
    $timeline=Get-Content "$dir\failure.timeline.json" -Raw | ConvertFrom-Json
    Confirm-Case (!$timeline.ActionsCompleted -and $timeline.Events[0].Result -eq 'FAIL') 'failed evidence'
    Confirm-Refusal { New-VMUseEvidence "$dir\failure" ([datetime]::UtcNow) } 'Evidence exists'
    Confirm-Refusal {
        Invoke-VMUseDesktopActions -VM $fake -Folder $dir -Lines @('if 1 1 #ffffff check {Secret}') -Values @('Secret=private') -Evidence $timeline
    } 'literal public labels'
    # Exercise the recording entry point with a fake encoder and first-frame signal.
    $rec="$dir\vm-recording\scripts"
    $null=New-Item -ItemType Directory -Path $rec,"$dir\vm-use\scripts"
    Copy-Item "$scripts\..\..\vm-recording\scripts\Record-VMDesktop.ps1" -Destination $rec
    Copy-Item "$dir\VM-Use.ps1" -Destination "$dir\vm-use\scripts"
    Set-Content "$rec\VM-Recording.ps1" '# Loaded by test' -Encoding Ascii
    function Get-VMSkillScript { "$dir\Invoke-VMDesktop.ps1" }
    function Assert-VMAdministrator {}
    function Get-VMRecordingTool {}
    function Send-VMUseKey {}
    function Save-VMUseRecording($Path) {
        $null=New-Item -ItemType File -Path $Path
        [pscustomobject]@{Path=$Path;State='Running'}
    }
    function Receive-Job($Job,[switch]$Keep) { if ($Keep) { 'Recording started' } else { $Job.Path } }
    function Wait-Job {}
    function Remove-Job {}
    function Get-VMRecordingInfo { [pscustomobject]@{Codec='h264';Seconds=2;Width=800;Height=600} }
    function Export-VMRecordingFrame($Destination) { New-Item -ItemType File -Path $Destination }
    Set-Content $actions @('step Show picture','check Picture visible') -Encoding Ascii
    & "$rec\Record-VMDesktop.ps1" -Name Fixture -Path "$dir\demo.mp4" -Evidence -ActionsPath $actions -HoldSeconds 0
    Confirm-Case ($LASTEXITCODE -eq 0 -and (Test-Path "$dir\demo.report.md")) 'recording evidence'
    $timeline=Get-Content "$dir\demo.timeline.json" -Raw | ConvertFrom-Json
    Confirm-Case ($timeline.ActionsCompleted -and $timeline.Events[0].Seconds -ge 0 -and
        $timeline.Events[1].Result -eq 'REVIEW') 'recording timeline'
    & "$dir\Park-TestVM.ps1" -Name Fixture
    Confirm-Case ($fake.State -eq 'Saved' -and !$f.Timers.Count -and (Read-VMUseState $fake).Work -eq 'MS-1') 'park retains ownership'
    & "$dir\Set-VMWork.ps1" -Name Fixture -Release
    Confirm-Case (!(Read-VMUseState $fake).Work) 'release'
    Write-Output "PASS: $count offline checks"
} finally {
    $global:VMUseWork=$oldWork
    $global:VMUseLocks=$oldLocks
    if ((Resolve-Path -LiteralPath $dir).Path -eq (Join-Path $root $leaf) -and !(Get-Item -LiteralPath $dir).LinkType) {
        Remove-Item -LiteralPath $dir -Force -Recurse
    }
}
