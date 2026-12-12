#Requires -Version 5.1
#Requires -PSEdition Desktop
# Puts a .wmv clip into the recorder's folder of a test VM, where the
# ASFSyncCapture driver plays it as a virtual camera:
#   v9   C:\Program Files\DVMS\DVR
#   v10  C:\Program Files\Mirasys VMS\VmsRecorderService
# The camera itself is then added in System Manager with driver ASFSyncCapture
# and the clip's file name as its address; the skill's SKILL.md has the steps.
#
#   -Name <vm>
#   -Product v9|v10    default v9
#   -Clip <name|path>  a file of the "Camera clips" folder, or a full path;
#                      default: the smallest .wmv in that folder
#   -List              only list the clips, smallest (the default) first; needs
#                      no administrator and no -Name
#
# Run through vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding()]
param(
    [string]$Name,
    [ValidateSet('v9','v10')][string]$Product = 'v9',
    [string]$Clip,
    [switch]$List
)
$ErrorActionPreference='Stop'
$exitCode=1
try {
    if ($List) {
        . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Common.ps1')
        $folder=Get-VMSetting 'Camera clips'
        $clips=@(Get-ChildItem -LiteralPath $folder -Filter *.wmv -File | Sort-Object Length,Name)
        if (-not $clips.Count) { throw "No .wmv file in $folder." }
        Write-Host "Clips in $folder, the default first (pass the name as Clip, and as clip= in Values):"
        foreach ($file in $clips) { Write-Host ('  {0,-40} {1,8:N1} MB{2}' -f $file.Name,($file.Length/1MB),$(if ($file.Name -notmatch '^[A-Za-z0-9._-]+$') { '  (not usable: the name must be letters, digits, dot, hyphen, underscore)' })) }
        exit 0
    }
    if (-not $Name) { throw 'Give -Name, the test VM.' }
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    Assert-VMAdministrator
    $recorder=if ($Product -eq 'v9') { 'C:\Program Files\DVMS\DVR' } else { 'C:\Program Files\Mirasys VMS\VmsRecorderService' }
    $vm=Get-VMUseVM $Name
    if ($Clip -and (Test-Path -LiteralPath $Clip -PathType Leaf)) { $source=Get-Item -LiteralPath $Clip }
    else {
        $folder=Get-VMSetting 'Camera clips'
        if (-not (Test-Path -LiteralPath $folder)) { throw "The camera clips folder is not reachable: $folder (setting ""Camera clips"" in $(Get-VMSettingsPath))." }
        $clips=@(Get-ChildItem -LiteralPath $folder -Filter *.wmv -File | Sort-Object Length,Name)
        if (-not $clips.Count) { throw "No .wmv file in $folder." }
        if ($Clip) {
            $source=$clips | Where-Object { $_.Name -eq $Clip -or $_.BaseName -eq $Clip } | Select-Object -First 1
            if (-not $source) { throw "No clip '$Clip' in $folder. It has: $(($clips | ForEach-Object Name) -join ', ')." }
        } else { $source=$clips[0] }
    }
    if ($source.Extension -ne '.wmv') { throw "The driver plays .wmv files; $($source.Name) is not one." }
    # The camera's address is the bare file name, so keep it simple to type.
    if ($source.Name -notmatch '^[A-Za-z0-9._-]+$') { throw "The file name '$($source.Name)' has characters other than letters, digits, dot, hyphen and underscore; pick or copy a clip with a plain name." }

    $vm=Start-VMUseVM -VM $vm
    $credential=Get-VMUseCredential -VM $vm
    $state=Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Arguments @($recorder,$source.Name,$source.Length) -Script {
        param($Recorder,$File,$Length)
        $existing=Get-Item -LiteralPath (Join-Path $Recorder $File) -ErrorAction SilentlyContinue
        $media=$null
        if (Get-Command Get-WindowsFeature -ErrorAction SilentlyContinue) { $media=[string](Get-WindowsFeature -Name Server-Media-Foundation).InstallState }
        [pscustomobject]@{
            Folder=[bool](Test-Path -LiteralPath $Recorder -PathType Container)
            Present=[bool]($existing -and $existing.Length -eq $Length)
            Driver=@(Get-ChildItem -LiteralPath $Recorder -Recurse -Filter 'ASFSync*' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.Substring($Recorder.Length+1) })
            MediaFoundation=$media
        }
    }
    if (-not $state.Folder) { throw "'$Name' has no $recorder, so VMS $Product is not installed in it. Install it first (vm-vms-install-$Product)." }
    if ($state.Present) { $copied='was already there' }
    else {
        $session=New-PSSession -VMId $vm.Id -Credential $credential
        try { Copy-Item -ToSession $session -LiteralPath $source.FullName -Destination (Join-Path $recorder $source.Name) -Force }
        finally { Remove-PSSession $session }
        $copied=('copied ({0:N1} MB)' -f ($source.Length/1MB))
    }
    $due=Register-VMUsePark -VM $vm
    Write-Host "CAMERA CLIP READY: $Name ($Product)"
    Write-Host "  Clip:      $($source.FullName), $copied"
    Write-Host "  In the VM: $(Join-Path $recorder $source.Name)"
    Write-Host "  Driver:    $(if ($state.Driver.Count) { $state.Driver -join ', ' } else { 'NO ASFSync* file found in the recorder folder; the driver may not be installed' })"
    if ($state.MediaFoundation) { Write-Host "  Windows Server Media Foundation: $($state.MediaFoundation)" }
    Write-Host "  Camera address to enter in System Manager: $($source.Name)"
    Write-Host "  State:     Running, parks at $($due.ToString('HH:mm')) unless used"
    $exitCode=0
} catch { Write-Host "CAMERA CLIP FAILED: $($_.Exception.Message)" }
exit $exitCode
