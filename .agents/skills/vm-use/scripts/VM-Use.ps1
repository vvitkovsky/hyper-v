#Requires -Version 5.1
# Functions for scripts that work with a test VM. Dot-source this file in a
# script that is run through Invoke-Elevated.ps1: Hyper-V and the templates'
# saved state need an administrator and Windows PowerShell 5.1.
#
# It also loads the helpers the other vm-* skills share: VM-Common.ps1
# (settings, Invoke-VMGuestCommand, Wait-VMGuest), the secrets file
# (Get-VMSecret), the template registrations and the template copy functions.
# Load aliases even in a fresh -WhatIf process. Restore the caller's setting
# before any VM operations.
$originalVMWhatIf=$WhatIfPreference
try {
    $WhatIfPreference=$false
    Import-Module Hyper-V -ErrorAction Stop
    Add-Type -AssemblyName System.Security
} finally { $WhatIfPreference=$originalVMWhatIf }
. (Join-Path $PSScriptRoot 'VM-Common.ps1')
. (Join-Path $VMUseScripts 'VM-Desktop.ps1')
. (Join-Path $VMUseScripts 'VM-Lifecycle.ps1')
. (Join-Path $VMUseScripts 'VM-Diagnostics.ps1')
. (Join-Path $VMUseScripts 'VM-Network.ps1')
. (Join-Path $VMUseScripts 'VM-Evidence.ps1')
# Its .state folder holds one folder per registered template.
$VMTemplateBase=Join-Path $VMSkills 'vm-create-template'
. (Get-VMSkillScript vm-secrets VM-Secrets.ps1)
. (Get-VMSkillScript vm-create-template Template-Registration.ps1)
. (Get-VMSkillScript vm-create-test Template-Clone.ps1)
function Get-VMUseVM {
    # The one VM with this exact name. Keep the object and address the VM by
    # its Id afterwards, so a second VM with the same name cannot be picked up.
    param([Parameter(Mandatory=$true)][string]$Name)
    $found=@(Get-VM | Where-Object Name -EQ $Name)
    if ($found.Count -ne 1) { throw "Expected exactly one VM named '$Name'; found $($found.Count)." }
    Assert-VMUseOwner $found[0] (Read-VMUseState $found[0])
    $found[0]
}

function Get-VMUseDiskBytes {
    # Bytes on the host of every disk file of a VM, checkpoints included.
    param([Parameter(Mandatory=$true)]$VM)
    $drives=@(Get-VMHardDiskDrive -VM $VM) + @(Get-VMSnapshot -VM $VM | ForEach-Object { Get-VMHardDiskDrive -VMSnapshot $_ })
    $bytes=[long]0; $seen=@{}
    foreach ($drive in $drives) {
        $path=$drive.Path
        while ($path -and -not $seen.ContainsKey($path)) {
            $seen[$path]=$true
            $vhd=Get-VHD -Path $path -ErrorAction SilentlyContinue
            if (-not $vhd) { break }
            $bytes+=$vhd.FileSize; $path=$vhd.ParentPath
        }
    }
    $bytes
}

function Test-VMUseGpu {
    # Whether a share of the host's GPU is attached (Set-VMGpu.ps1). Hyper-V
    # cannot save the state of such a VM or make checkpoints of it.
    param([Parameter(Mandatory=$true)]$VM)
    [bool]@(Get-VMGpuPartitionAdapter -VM $VM -ErrorAction SilentlyContinue).Count
}

function Get-VMUseTemplates {
    # The templates: every VM with "Template" in its name, and every VM
    # registered for nightly updates by vm-create-template. For each, whether
    # it passes the checks made before it is copied.
    $installations=@(Get-VMUpdateInstallations -BaseDirectory $VMTemplateBase)
    foreach ($candidate in @(Get-TemplateCandidates -Installations $installations)) {
        $vm=$candidate.VM; $installation=$candidate.Installation
        $checkpoint=if ($installation) { $installation.Checkpoint } else { 'clean' }
        $credentialPath=if ($installation) { Join-Path $installation.Root 'guest-credential.json' } else { $null }
        $problems=@()
        if (-not $vm) { $problems+='the VM no longer exists' }
        else {
            if ($vm.State -ne 'Off') { $problems+="it is $($vm.State) and must be Off" }
            $count=@(Get-VMSnapshot -VM $vm | Where-Object Name -EQ $checkpoint).Count
            if ($count -ne 1) { $problems+="it has $count '$checkpoint' checkpoints and needs exactly one" }
            if (@(Get-VM | Where-Object Name -EQ $vm.Name).Count -ne 1) { $problems+='another VM has the same name' }
        }
        if (-not $installation) { $problems+='it is not registered as a template (vm-create-template, Register-Template.ps1)' }
        # The last nightly run: a night the host was off is skipped, not caught up.
        $lastRun=$null
        if ($installation) {
            $latest=Join-Path $installation.Root 'Logs\latest.json'
            if (Test-Path -LiteralPath $latest) {
                try { $saved=Get-Content -LiteralPath $latest -Raw | ConvertFrom-Json; $lastRun=[pscustomobject]@{Started=[datetime]$saved.Started;State=[string]$saved.State;Message=[string]$saved.Message} } catch { }
            }
        }
        [pscustomobject]@{
            # The scripts find a template by its current name.
            Name=$candidate.Name
            Id=$candidate.Id
            Installed=[bool]$installation
            Checkpoint=$checkpoint
            NightlyUpdate=$(if ($installation) { $installation.Time } else { $null })
            State=$(if ($vm) { [string]$vm.State } else { 'missing' })
            SizeGB=$(if ($vm) { [math]::Round((Get-VMUseDiskBytes $vm)/1GB,1) } else { $null })
            Ready=(-not $problems.Count)
            Problems=($problems -join '; ')
            CredentialPath=$credentialPath
            LastRun=$lastRun
        }
    }
}

function Get-VMUseTemplateCredential {
    # The Windows administrator of a template, and so of a fresh copy of it:
    # the account saved for its nightly update, else the secrets
    # vm:<template name> and vm-default.
    param([Parameter(Mandatory=$true)][string]$TemplateName)
    $installation=@(Get-VMUpdateInstallations -BaseDirectory $VMTemplateBase | Where-Object VMName -EQ $TemplateName) | Select-Object -First 1
    if ($installation) {
        $path=Join-Path $installation.Root 'guest-credential.json'
        if (Test-Path -LiteralPath $path) { return Read-VMMachineCredential -Path $path }
    }
    foreach ($name in @("vm:$TemplateName",'vm-default')) {
        $credential=Get-VMSecret -Name $name
        if ($credential) { return $credential }
    }
    throw "No Windows account is saved for template '$TemplateName'. Have the user save it with the vm-secrets skill: Set-VMSecret.ps1 -Name 'vm:$TemplateName'. Do not ask for the password in chat."
}

function Get-VMUseSourceTemplate {
    # The template a test VM was copied from, as New-TestVM.ps1 notes it on the VM.
    param([Parameter(Mandatory=$true)]$VM)
    if ([string]$VM.Notes -match "Copied from template '([^']+)'") { $Matches[1] } else { $null }
}

function Get-VMUseCredential {
    # The Windows administrator credential for a running VM, from the user's
    # secrets file (vm-secrets). Tried in this order: the entry for the VM
    # (vm:<VM name>), the entry for the template it was copied from, vm-default,
    # every other vm:* entry, and last the accounts saved for the templates'
    # nightly updates. -SecretName uses that entry only. A user name saved as
    # COMPUTER\user is also tried as plain user, because a copy has its own
    # computer name. An account the guest rejects is tried once only.
    param([Parameter(Mandatory=$true)]$VM,[string]$TemplateName,[string]$SecretName,[int]$TimeoutMinutes=10)
    $vm=Get-VM -Id $VM.Id
    if ($vm.State -ne 'Running') { throw "VM '$($vm.Name)' is $($vm.State); start it before asking for its credential." }
    $candidates=New-Object 'System.Collections.Generic.List[object]'
    $add={
        param($Credential,$Source)
        if (-not $Credential) { return }
        $candidates.Add([pscustomobject]@{Credential=$Credential;Source=$Source;Rejected=$false})
        if ($Credential.UserName -match '^[^\\]+\\(.+)$') {
            $candidates.Add([pscustomobject]@{Credential=[Management.Automation.PSCredential]::new($Matches[1],$Credential.Password);Source=$Source;Rejected=$false})
        }
    }
    if ($SecretName) { & $add (Get-VMSecret -Name $SecretName -Required) "secret '$SecretName'" }
    else {
        if (-not $TemplateName) { $TemplateName=Get-VMUseSourceTemplate $vm }
        $saved=@()
        # SYSTEM, which runs scheduled parking, has no secrets file.
        try { $saved=@(Get-VMSecretList | ForEach-Object Name) } catch { Write-Verbose "Secrets file not read: $($_.Exception.Message)" }
        $names=@("vm:$($vm.Name)")
        if ($TemplateName) { $names+="vm:$TemplateName" }
        $names+='vm-default'
        $names+=@($saved | Where-Object { $_ -like 'vm:*' })
        foreach ($name in @($names | Select-Object -Unique)) {
            if ($name -notin $saved) { continue }
            try { & $add (Get-VMSecret -Name $name) "secret '$name'" } catch { Write-Verbose $_.Exception.Message }
        }
        foreach ($installation in @(Get-VMUpdateInstallations -BaseDirectory $VMTemplateBase | Sort-Object @{Expression={$_.VMName -ne $TemplateName}},VMName)) {
            $path=Join-Path $installation.Root 'guest-credential.json'
            if (-not (Test-Path -LiteralPath $path)) { continue }
            try { & $add (Read-VMMachineCredential -Path $path) "template '$($installation.VMName)'" } catch { Write-Verbose $_.Exception.Message }
        }
    }
    if (-not $candidates.Count) { throw "No Windows account is saved for '$($vm.Name)'. Have the user save one with the vm-secrets skill: Set-VMSecret.ps1 -Name 'vm:$($vm.Name)', or -Name vm-default for all VMs. Do not ask for the password in chat." }
    # Windows is reachable shortly after the heartbeat service reports in.
    $deadline=(Get-Date).AddMinutes($TimeoutMinutes)
    while ((Get-VM -Id $vm.Id).Heartbeat -notlike 'Ok*' -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 5 }
    $lastError=''
    do {
        foreach ($candidate in @($candidates | Where-Object { -not $_.Rejected })) {
            try {
                Invoke-VMGuestCommand -VMId $vm.Id -Credential $candidate.Credential -Script { $env:COMPUTERNAME } | Out-Null
                return $candidate.Credential
            } catch {
                $lastError=$_.Exception.Message
                if ($lastError -match 'credential') { $candidate.Rejected=$true }
            }
        }
        if (-not @($candidates | Where-Object { -not $_.Rejected }).Count) { break }
        Start-Sleep -Seconds 10
    } while ((Get-Date) -lt $deadline)
    $tried=(@($candidates | ForEach-Object { "$($_.Credential.UserName) (from $($_.Source))" }) -join ', ')
    throw "No saved account works for '$($vm.Name)'. Tried: $tried. Last error: $lastError. If the VM has an account of its own, have the user save it with vm-secrets: Set-VMSecret.ps1 -Name 'vm:$($vm.Name)'."
}
function Stop-VMUseGuest {
    # Shuts Windows down from inside and waits for Off. A locked guest rejects
    # Hyper-V's own shutdown request, and a forced power-off risks its disks.
    param([Parameter(Mandatory=$true)]$VM,[Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential,[int]$TimeoutMinutes=15)
    try {
        Invoke-VMGuestCommand -VMId $VM.Id -Credential $Credential -Script { & "$env:SystemRoot\System32\shutdown.exe" /s /t 0 } | Out-Null
    } catch { Write-Verbose 'Shutdown command disconnected; waiting for Windows to turn off.' }
    $deadline=(Get-Date).AddMinutes($TimeoutMinutes)
    while ((Get-VM -Id $VM.Id).State -ne 'Off') {
        if ((Get-Date) -ge $deadline) { throw "Windows in '$($VM.Name)' did not shut down within $TimeoutMinutes minutes." }
        Start-Sleep -Seconds 5
    }
}

# ---- Parking ---------------------------------------------------------------
# A test VM that nobody uses is parked: its state is saved to disk, which
# frees the host's memory, and Start-VMUseVM resumes it where it was. A
# one-time scheduled task per VM (VMUsePark-<VM ID>, running as SYSTEM) does
# the parking, so it happens with no agent session open.

function Get-VMUseParkTaskName {
    param([Parameter(Mandatory=$true)]$VM)
    'VMUsePark-'+([guid]$VM.Id).ToString('D')
}

function Get-VMUsePark {
    # When the VM is due to be parked, or $null when no parking is pending.
    param([Parameter(Mandatory=$true)]$VM)
    $name=Get-VMUseParkTaskName $VM
    if (-not (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)) { return $null }
    $next=(Get-ScheduledTaskInfo -TaskName $name).NextRunTime
    if ($next) { $next } else { $null }
}

function Register-VMUsePark {
    # Parks the VM once it has gone unused for AfterMinutes. Calling it again
    # restarts the countdown. Returns the time parking is due.
    param([Parameter(Mandatory=$true)]$VM,[ValidateRange(1,1440)][int]$AfterMinutes=10,[switch]$ShutDown,
        [ValidateRange(1,1440)][int]$HoldMinutes,[string]$Reason,[switch]$ReplaceHold,[switch]$Postpone)
    $current=Get-VM -Id $VM.Id
    if ($current.Name -like '*Template*') { throw "'$($current.Name)' is a template; templates are never parked." }
    if ($Postpone) {
        $state=Read-VMUseState $current
        if ($state.Mode -eq 'Keep') { return }
        # A concurrent user action may already have registered a newer timer.
        if ($state.Due -gt [datetime]::UtcNow.AddSeconds(1).Ticks) { return (Get-VMUseLocalTime $state.Due) }
    } else {
        $current=Lock-VMUseTest $current
        $state=Read-VMUseState $current
        if ($state.Mode -eq 'Keep' -and !$ReplaceHold) { throw 'Parking is disabled by request. Release with Park-TestVM.ps1 -AfterMinutes 10 first.' }
        if ($HoldMinutes) {
            if ([string]::IsNullOrWhiteSpace($Reason)) { throw 'Give a reason for the hold.' }
            $state.Mode='Hold'; $state.Reason=$Reason
            $state.Until=[datetime]::UtcNow.AddMinutes($HoldMinutes).Ticks
        }
        $state.LastUse=[datetime]::UtcNow.Ticks
        $state.Shutdown=[bool]$ShutDown
    }
    $due=Get-VMUseSchedule $state (Get-Date) $AfterMinutes -ReplaceHold:($ReplaceHold -and !$HoldMinutes)
    if ($HoldMinutes) {
        $due=Get-VMUseLocalTime $state.Until
        $state.Due=$state.Until
    }
    $script=Join-Path $VMUseScripts 'Park-TestVM.ps1'
    $arguments="-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`" -VMId $(([guid]$current.Id).ToString('D')) -AfterMinutes $AfterMinutes -Scheduled"
    if ($ShutDown) { $arguments+=' -ShutDown' }
    $action=New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $arguments -WorkingDirectory $VMUseScripts
    $trigger=New-ScheduledTaskTrigger -Once -At $due
    $principal=New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings=New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    $description="Park test VM '$($current.Name)' when it has not been used for $AfterMinutes minutes: $(if ($ShutDown -or (Test-VMUseGpu $current)) { 'shut Windows down' } else { 'save its state' }). Registered by the vm-use skill; postponed while a script is using the VM."
    try {
        Register-ScheduledTask -TaskName (Get-VMUseParkTaskName $current) -Description $description -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
    } catch {
        # A first arm that failed must be distinguishable from a VM we never managed.
        if (!$Postpone -and $state.Mode -eq 'Auto' -and (Read-VMUseState $current).Mode -eq 'Unmanaged') {
            Write-VMUseState $current $state
        }
        throw
    }
    if (!$Postpone) { Write-VMUseState $current $state }
    $due
}

function Unregister-VMUsePark {
    # Cancels pending parking. Returns whether there was any.
    param([Parameter(Mandatory=$true)]$VM)
    $name=Get-VMUseParkTaskName $VM
    if (-not (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)) { return $false }
    Unregister-ScheduledTask -TaskName $name -Confirm:$false
    $true
}

function Enter-VMUseLock {
    # Marks the VM as in use by this process until the process ends. Parking
    # that falls due meanwhile is postponed. Returns whether the mark is held.
    param([Parameter(Mandatory=$true)]$VM,[switch]$Maintenance)
    if (-not $global:VMUseLocks) { $global:VMUseLocks=@{} }
    $key=([guid]$VM.Id).ToString('D')
    if (!$global:VMUseLocks.ContainsKey($key)) {
        try { $global:VMUseLocks[$key]=Enter-VMUpdateMutex -VMId $VM.Id }
        catch { return $false }
    }
    if (!$Maintenance) { Assert-VMUseOwner $VM (Read-VMUseState $VM) }
    $true
}

function Start-VMUseVM {
    # Makes a test VM ready for use and returns it refreshed: marks it as in
    # use, starts it from Off, resumes it when parked (Saved) or paused, and
    # waits for Windows. It also arms the parking countdown, so a VM is never
    # left running for good by a script that fails; -NoPark cancels parking
    # instead, for a VM the user wants kept running.
    param([Parameter(Mandatory=$true)]$VM,[ValidateRange(1,1440)][int]$ParkAfterMinutes=10,[switch]$NoPark,[int]$TimeoutMinutes=10)
    $current=Get-VM -Id $VM.Id
    if ($current.Name -like '*Template*') { throw "'$($current.Name)' is a template; templates are never started for use." }
    $current=Lock-VMUseTest $current
    if (!$NoPark -and (Read-VMUseState $current).Mode -eq 'Keep') {
        throw 'This VM is kept running by request. Use -NoPark or release it with Park-TestVM.ps1 -AfterMinutes 10.'
    }
    if ($current.State -in 'Off','Saved') { Show-VMUseCapacity $current $current.ConfigurationLocation }
    switch ([string]$current.State) {
        'Running' { }
        'Paused' { Resume-VM -VM $current }
        'Off' { Start-VM -VM $current }
        'Saved' { Start-VM -VM $current }
        default { throw "VM '$($current.Name)' is $($current.State); it can be used when it is Running, Off, Saved or Paused." }
    }
    if ($NoPark) { $null=Disable-VMUsePark $current } else { $null=Register-VMUsePark -VM $current -AfterMinutes $ParkAfterMinutes }
    $deadline=(Get-Date).AddMinutes($TimeoutMinutes)
    while ((Get-VM -Id $current.Id).Heartbeat -notlike 'Ok*') {
        if ((Get-Date) -ge $deadline) { Write-Warning "Windows in '$($current.Name)' did not report a heartbeat within $TimeoutMinutes minutes."; break }
        Start-Sleep -Seconds 3
    }
    Get-VM -Id $current.Id
}

# ---- Console sign-in --------------------------------------------------------

function Connect-VMUseConsole {
    # Signs in to Windows on the VM's console: the desktop that Hyper-V's
    # basic session mode shows, that screenshots and recordings capture and
    # that programs with a window need. PowerShell Direct alone signs nobody
    # in there. The sign-in screen preselects the last user who signed in on
    # the console, so the credential's account is selected first; then its
    # password is typed on the VM's virtual keyboard.
    # Returns the user signed in on the console.
    param([Parameter(Mandatory=$true)]$VM,[Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential,[int]$TimeoutSeconds=120)
    $consoleUser={ (Get-CimInstance Win32_ComputerSystem).UserName }
    $user=Invoke-VMGuestCommand -VMId $VM.Id -Credential $Credential -Script $consoleUser
    if ($user) { return $user }
    $password=$Credential.GetNetworkCredential().Password
    if ($password -match '[^\x20-\x7E]') { throw 'The password has characters the virtual keyboard cannot type; sign in on the console by hand.' }
    $account=($Credential.UserName -split '\\')[-1]
    $keyboard=Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_Keyboard | Where-Object SystemName -EQ ([guid]$VM.Id).ToString()
    if (-not $keyboard) { throw "VM '$($VM.Name)' has no virtual keyboard; is it running?" }
    # Preselect the account on the sign-in screen. Its values are read when the
    # sign-in screen starts, so a screen already showing another account is
    # restarted; Windows brings it back on Ctrl+Alt+Del.
    $restarted=Invoke-VMGuestCommand -VMId $VM.Id -Credential $Credential -Arguments @($account) -Script {
        param($Account)
        $ErrorActionPreference='Stop'
        $local=Get-LocalUser -Name $Account
        $key='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI'
        $current=Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        $wanted=[ordered]@{
            LastLoggedOnUser=".\$Account"; LastLoggedOnSAMUser=".\$Account"
            LastLoggedOnDisplayName=$(if ($local.FullName) { $local.FullName } else { $Account })
            LastLoggedOnUserSID=$local.SID.Value; SelectedUserSID=$local.SID.Value
        }
        $changed=$false
        foreach ($name in $wanted.Keys) {
            if ($current.$name -ne $wanted[$name]) { Set-ItemProperty -Path $key -Name $name -Value $wanted[$name]; $changed=$true }
        }
        $screen=Get-Process -Name LogonUI -ErrorAction SilentlyContinue
        if ($changed -and $screen) { $screen | Stop-Process -Force; $true } else { $false }
    }
    if ($restarted) { Start-Sleep -Seconds 3 }
    try {
        $deadline=(Get-Date).AddSeconds($TimeoutSeconds)
        $attempt=0
        do {
            $attempt++
            # Ctrl+Alt+Del brings up the password box on every Windows version
            # and restarts the sign-in screen when it was closed above.
            $null=Invoke-CimMethod -InputObject $keyboard -MethodName TypeCtrlAltDel
            Start-Sleep -Seconds 4
            if (-not (Invoke-VMGuestCommand -VMId $VM.Id -Credential $Credential -Script { [bool](Get-Process -Name LogonUI -ErrorAction SilentlyContinue) })) { Start-Sleep -Seconds 2; continue }
            $null=Invoke-CimMethod -InputObject $keyboard -MethodName TypeText -Arguments @{asciiText=$password}
            Start-Sleep -Milliseconds 500
            $null=Invoke-CimMethod -InputObject $keyboard -MethodName TypeKey -Arguments @{keyCode=[uint32]13}
            $until=(Get-Date).AddSeconds(45)
            do {
                Start-Sleep -Seconds 3
                $user=Invoke-VMGuestCommand -VMId $VM.Id -Credential $Credential -Script $consoleUser
            } until ($user -or (Get-Date) -ge $until)
            if ($user) { break }
            # A rejected password leaves a message with an OK button; Enter closes it.
            $null=Invoke-CimMethod -InputObject $keyboard -MethodName TypeKey -Arguments @{keyCode=[uint32]13}
            Start-Sleep -Seconds 2
        } while ($attempt -lt 2 -and (Get-Date) -lt $deadline)
    } finally { $password=$null }
    if (-not $user) { throw "Nobody is signed in on the console of '$($VM.Name)' as '$account'. Look at its screen and the guest's Security log (event 4625)." }
    $user
}

# ---- VMS applications --------------------------------------------------------

function Get-VMUseAppCredential {
    # The account for signing in to the VMS applications installed in a test
    # VM (Spotter, System Manager, the web clients): the installer's default
    # administrator, which the user saved once as vms-default with vm-secrets.
    # It is not the Windows account; that one comes from Get-VMUseCredential.
    param([string]$SecretName='vms-default')
    Get-VMSecret -Name $SecretName -Required
}
function Send-VMUseText {
    # Types text on the VM's virtual keyboard, into whatever has the focus on
    # its console. Use it for a user name or a password, so the secret is
    # never part of a command line or of the output.
    param([Parameter(Mandatory=$true)]$VM,[Parameter(Mandatory=$true)][AllowEmptyString()][string]$Text)
    if ($Text -match '[^\x20-\x7E]') { throw 'The text has characters the virtual keyboard cannot type.' }
    $keyboard=Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_Keyboard | Where-Object SystemName -EQ ([guid]$VM.Id).ToString()
    if (-not $keyboard) { throw "VM '$($VM.Name)' has no virtual keyboard; is it running?" }
    if ($Text) { $null=Invoke-CimMethod -InputObject $keyboard -MethodName TypeText -Arguments @{asciiText=$Text} }
}

function Send-VMUseKey {
    # Presses one key on the VM's virtual keyboard by its virtual-key code:
    # 13 Enter, 9 Tab, 27 Escape. -Hold keeps modifier keys down meanwhile:
    # 0x5B Windows, 0x11 Ctrl, 0x12 Alt, 0x10 Shift. Win+R, which opens the
    # Run box, is -KeyCode 0x52 -Hold 0x5B.
    param([Parameter(Mandatory=$true)]$VM,[Parameter(Mandatory=$true)][uint32]$KeyCode,[uint32[]]$Hold=@())
    $keyboard=Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_Keyboard | Where-Object SystemName -EQ ([guid]$VM.Id).ToString()
    if (-not $keyboard) { throw "VM '$($VM.Name)' has no virtual keyboard; is it running?" }
    $pressed=@()
    try {
        foreach ($code in $Hold) { $null=Invoke-CimMethod -InputObject $keyboard -MethodName PressKey -Arguments @{keyCode=$code}; $pressed+=$code }
        $null=Invoke-CimMethod -InputObject $keyboard -MethodName TypeKey -Arguments @{keyCode=$KeyCode}
    } finally {
        # A modifier left down would garble everything typed afterwards.
        [array]::Reverse($pressed)
        foreach ($code in $pressed) { $null=Invoke-CimMethod -InputObject $keyboard -MethodName ReleaseKey -Arguments @{keyCode=$code} }
    }
}
