#Requires -Version 5.1
# Creates a test VM in one run: a full copy of a template with its own disks,
# VM ID and Windows computer name, then starts it, signs in on its console and
# arms parking. The copy's 'clean' checkpoint is the renamed Windows state.
#
#   -TemplateName <template>   default: the "Default template" setting, or the only template
#   -Ticket MS-1234            puts the Jira key into the VM and computer names
#   -Label v9.8                added to the default VM name, for example a build
#   -Plan                      prints what would be created and changes nothing
#
# Everything else has a default and can be overridden: -Name, -ComputerName,
# -Destination (default: <VM folder setting>\<name>). -NoStart leaves the VM
# Off; -NoSignIn starts it without the console sign-in.
# Run through vm-use\scripts\Invoke-Elevated.ps1.
#
# Exit codes: 0 done (or plan printed), 1 nothing usable was created,
# 2 the VM was created but could not be started or signed in to.
[CmdletBinding()]
param(
    [string]$TemplateName,
    [string]$Ticket,
    [string]$Label,
    [string]$Name,
    [string]$ComputerName,
    [string]$Destination,
    [switch]$NoStart,
    [switch]$NoSignIn,
    [switch]$Plan
)
$ErrorActionPreference='Stop'
$exitCode=1
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')

    # Template: the one named, else the default from the settings, else the only one.
    $templates=@(Get-VMUseTemplates)
    if (-not $templates.Count) { throw 'This host has no template VM. Create one with the vm-create-template skill.' }
    if (-not $TemplateName) {
        $default=Get-VMSetting 'Default template' -AllowEmpty
        if ($default -and @($templates | Where-Object Name -EQ $default).Count) { $TemplateName=$default }
        elseif ($templates.Count -eq 1) { $TemplateName=$templates[0].Name }
        else { throw "Say which template to copy with -TemplateName: $(($templates | ForEach-Object Name) -join ', ')." }
    }
    $template=@($templates | Where-Object Name -EQ $TemplateName)[0]
    if (-not $template) { throw "There is no template named '$TemplateName'. Templates: $(($templates | ForEach-Object Name) -join ', ')." }
    if (-not $template.Ready) { throw "Template '$TemplateName' is not ready to copy: $($template.Problems)." }
    # Renaming signs in to the copy with the template's administrator account.
    $credential=Get-VMUseTemplateCredential -TemplateName $TemplateName

    if ($Ticket) {
        if ($Ticket -notmatch '^[A-Za-z][A-Za-z0-9]*-\d+$') { throw "'$Ticket' is not a Jira key such as MS-1234." }
        $Ticket=$Ticket.ToUpperInvariant()
        if (!$global:VMUseWork) { $global:VMUseWork=$Ticket }
    }

    # Names: '<template> Test [<ticket>] [<label>]', and a computer name with the ticket.
    $base=((($TemplateName -replace '\s*\bTemplate\b','').Trim())+' Test').Trim()
    if (-not $Name) { $Name=(@($base,$Ticket,$Label) | Where-Object { $_ }) -join ' ' }
    $existing=@(Get-VM | Where-Object Name -EQ $Name)
    if ($existing.Count) { throw "A VM named '$Name' already exists ($($existing[0].State)). Use that VM, or pass another -Name." }
    if ($Name -like '*Template*') { throw "A test VM must not have ""Template"" in its name: '$Name'." }
    if (-not $ComputerName) {
        if ($Ticket) {
            $ComputerName=(ConvertTo-GuestComputerName ($TemplateName -replace '\s*\bTemplate\b',''))+'-'+($Ticket -replace '-','')
            if ($ComputerName.Length -gt 15) { $ComputerName=$ComputerName.Substring(0,15).TrimEnd('-') }
        } else {
            $ComputerName=ConvertTo-GuestComputerName $Name -MaxLength 63
            # A long name would be cut to its first words, which all copies of
            # one template share: use the template's short form and the last word.
            if ($ComputerName.Length -gt 15) {
                $last=(@($Name -split '\s+' | Where-Object { $_ })[-1]) -replace '[^A-Za-z0-9]',''
                $ComputerName=(ConvertTo-GuestComputerName ($TemplateName -replace '\s*\bTemplate\b',''))+$(if ($last) { '-'+$last })
            }
        }
        if ($ComputerName.Length -gt 15) { $ComputerName=$ComputerName.Substring(0,15).TrimEnd('-') }
    }
    if (-not (Test-GuestComputerName $ComputerName)) { throw "'$ComputerName' is not a valid Windows computer name: up to 15 letters, digits and hyphens. Pass -ComputerName." }
    if (-not $Destination) {
        if ($Name.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $Name.EndsWith('.') -or $Name.EndsWith(' ') -or $Name -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') {
            throw "The VM name '$Name' cannot be used as a folder name. Choose another name or pass -Destination."
        }
        $Destination=Join-Path (Get-VMSetting 'VM folder') $Name
    }
    if (Test-Path -LiteralPath $Destination) { throw "The folder already exists: $Destination. Pass another -Destination or -Name." }
    $drive=[IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Destination))
    $freeGB=(New-Object IO.DriveInfo $drive).AvailableFreeSpace/1GB
    $neededGB=$template.SizeGB+5
    Show-VMUseCapacity (Get-VM -Id $template.Id) $Destination $neededGB
    if ($freeGB -lt $neededGB) { throw ("Drive {0} has {1:N0} GB free; a copy of '{2}' needs about {3:N0} GB." -f $drive,$freeGB,$TemplateName,$neededGB) }

    $after=if ($NoStart) { 'left Off' } elseif ($NoSignIn) { 'started, parking armed' } else { 'started, signed in on the console, parking armed' }
    Write-Host $(if ($Plan) { 'PLAN (nothing is created):' } else { 'Creating:' })
    Write-Host "  VM:            $Name"
    Write-Host "  Template:      $TemplateName (checkpoint '$($template.Checkpoint)', $($template.SizeGB) GB)"
    Write-Host "  Computer name: $ComputerName"
    Write-Host ("  Folder:        {0} ({1:N0} GB free on {2})" -f $Destination,$freeGB,$drive)
    Write-Host "  Windows user:  $($credential.UserName)"
    Write-Host "  Afterwards:    $after"
    if ($Plan) { exit 0 }

    Write-Host ''
    Write-Host "Copying the template to $Destination, please wait..."
    $copy=Copy-VMTemplate -TemplateName $TemplateName -Name $Name -Destination $Destination -CheckpointName $template.Checkpoint
    $created=Lock-VMUseTest (Get-VM -Id $copy.Id)
    if ($global:VMUseWork) { Set-VMUseWork $created }
    # Get-VMUseCredential reads the source template from this note.
    $note="Copied from template '$TemplateName' on $(Get-Date -Format 'yyyy-MM-dd') by the vm-create-test skill."
    Set-VM -VM (Get-VM -Id $copy.Id) -Notes $note
    try { $null=Set-VMCopyComputerName -VMId $copy.Id -ComputerName $ComputerName -Credential $credential -CheckpointName $template.Checkpoint }
    catch { throw "VM '$Name' was created, but its Windows computer name was not changed; the VM was left as it is for inspection. $($_.Exception.Message)" }

    $vm=Get-VMUseVM $Name
    $state=''
    if (-not $NoStart) {
        $exitCode=2
        $vm=Start-VMUseVM -VM $vm
        $credential=Get-VMUseCredential -VM $vm -TemplateName $TemplateName
        $state="Running, parks at $((Get-VMUsePark -VM $vm).ToString('HH:mm')) unless used"
        if (-not $NoSignIn) {
            $user=Connect-VMUseConsole -VM $vm -Credential $credential
            $state="Running, signed in on the console as $user, parks at $((Get-VMUsePark -VM $vm).ToString('HH:mm')) unless used"
        }
    } else { $state=[string](Get-VM -Id $vm.Id).State }
    Write-Host ''
    Write-Host "TEST VM READY: $Name"
    Write-Host "  Template:      $TemplateName (checkpoint '$($template.Checkpoint)')"
    Write-Host "  Computer name: $ComputerName"
    Write-Host "  Folder:        $Destination"
    Write-Host "  State:         $state"
    $exitCode=0
} catch {
    if ($exitCode -eq 2) { Write-Host "VM CREATED, BUT NOT READY: $($_.Exception.Message)" }
    else { Write-Host "NEW VM FAILED: $($_.Exception.Message)" }
}
exit $exitCode
