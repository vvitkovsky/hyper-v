#Requires -Version 5.1
#Requires -PSEdition Desktop
# Checks that the recorder in a test VM is writing video: the newest write
# time among the material files on the recording disk (D:\dvr\materials) must
# move on while the script watches, for up to -Seconds (default 120). The
# recorder flushes about every 30 seconds. It also reports the recorder
# service. Works for VMS v9 and v10.
# Run through vm-use\scripts\Invoke-Elevated.ps1. Exit 0 recording, 1 not.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Name,[ValidateRange(30,900)][int]$Seconds = 120)
$ErrorActionPreference='Stop'
$exitCode=1
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    Assert-VMAdministrator
    $vm=Start-VMUseVM -VM (Get-VMUseVM $Name)
    $credential=Get-VMUseCredential -VM $vm
    $result=Invoke-VMGuestCommand -VMId $vm.Id -Credential $credential -Arguments @($Seconds) -TimeoutSeconds ($Seconds+120) -Script {
        param($Seconds)
        $folder=Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object { Join-Path $_.DeviceID '\dvr\materials' } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        $services=@(Get-Service | Where-Object { $_.Name -in 'VmsRecorderService','DVRServer' -or $_.DisplayName -match 'Recorder|DVR Server' } | ForEach-Object { "$($_.Name) ($($_.Status))" })
        if (-not $folder) { return [pscustomobject]@{Folder=$null;Services=$services} }
        $newest={ (Get-ChildItem -LiteralPath $folder -Filter *.dat -File -Force | Measure-Object LastWriteTimeUtc -Maximum).Maximum }
        $first=& $newest; $last=$first; $started=Get-Date
        while ($last -eq $first -and ((Get-Date)-$started).TotalSeconds -lt $Seconds) { Start-Sleep -Seconds 5; $last=& $newest }
        [pscustomobject]@{Folder=$folder;Services=$services;Changed=($last -ne $first);LastWrite=$(if ($last) { $last.ToLocalTime().ToString('HH:mm:ss') });Waited=[int]((Get-Date)-$started).TotalSeconds;Files=@(Get-ChildItem -LiteralPath $folder -Filter *.dat -File -Force).Count}
    }
    $null=Register-VMUsePark -VM $vm
    Write-Host "Recorder service: $(if ($result.Services.Count) { $result.Services -join ', ' } else { 'none found' })"
    if (-not $result.Folder) { throw 'No \dvr\materials folder on a disk of the VM: the recorder has no storage yet, or VMS is not installed.' }
    if (-not $result.Changed) { throw "Nothing was written to $($result.Folder) in $($result.Waited) seconds (last write $($result.LastWrite)). Is a camera added and in use, and is its recording mode continuous?" }
    Write-Host "RECORDING: $Name wrote to $($result.Folder) at $($result.LastWrite) ($($result.Files) material files, seen after $($result.Waited) s)."
    $exitCode=0
} catch { Write-Host "NOT RECORDING: $($_.Exception.Message)" }
exit $exitCode
