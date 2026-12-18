#Requires -Version 5.1
# Records a test VM's screen as a silent H.264 MP4, optionally while a list
# of desktop actions runs, then checks the file and saves its last frame as a
# PNG. One elevated call, one UAC prompt.
#
#   -Name <vm>
#   -Path <file.mp4>        a new file in an existing folder outside the repositories
#   -Seconds <n>            how long to record. With -ActionsPath: the longest
#                           the recording may get (default 900); it ends when
#                           the actions are done
#   -ActionsPath <file>     actions to perform while recording, in the format
#                           of vm-use\scripts\Invoke-VMDesktop.ps1; their
#                           screenshots go to the recording's folder
#   -Values <name=value>    replaces {name} in the actions, as in Invoke-VMDesktop.ps1
#   -HoldSeconds <n>        still time before the first and after the last
#                           action, default 1.5
#   -Width <pixels>         largest width of the video, default 800; the
#                           aspect ratio is kept
#   -FramesPerSecond <n>    default 8
#   -Gif, -WebP             also write an animated GIF or WebP beside the MP4
#   -NoPark                 keep the VM running afterwards
#
# Prints RECORDING SAVED (exit 0) or RECORDING FAILED (exit 1). When the
# actions fail the video recorded so far is kept and the exit code is 1.
# Run through vm-use\scripts\Invoke-Elevated.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [Parameter(Mandatory=$true)][string]$Path,
    [ValidateRange(1,86400)][int]$Seconds,
    [string]$ActionsPath,
    [string[]]$Values=@(),
    [ValidateRange(0,60)][double]$HoldSeconds = 1.5,
    [ValidateRange(2,8192)][int]$Width = 800,
    [ValidateRange(1,30)][int]$FramesPerSecond = 8,
    [switch]$Gif,
    [switch]$WebP,
    [switch]$Evidence,
    [switch]$NoPark
)
$ErrorActionPreference='Stop'
$exitCode=1
$job=$null
$vm=$null
$stopFile=$null
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Use.ps1')
    . (Join-Path $PSScriptRoot 'VM-Recording.ps1')
    Assert-VMAdministrator
    if (-not $ActionsPath -and -not $Seconds) { throw 'Give -Seconds, -ActionsPath, or both.' }
    if ($ActionsPath -and -not (Test-Path -LiteralPath $ActionsPath -PathType Leaf)) { throw "The actions file does not exist: $ActionsPath" }
    $video=[IO.Path]::GetFullPath($Path)
    $folder=[IO.Path]::GetDirectoryName($video)
    if ([IO.Path]::GetExtension($video) -ne '.mp4') { throw 'Choose an .mp4 file for the recording.' }
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { throw "The folder of the recording does not exist: $folder" }
    if (Test-Path -LiteralPath $video) { throw "File already exists: $video. Use a new name for each recording." }
    $annotations=@{}
    if ($Evidence) {
        if (!$ActionsPath) { throw 'Evidence requires an actions file.' }
        $annotations.EvidenceName=[IO.Path]::GetFileNameWithoutExtension($video)
        if ($annotations.EvidenceName -notmatch '\A[A-Za-z0-9_.-]+\z') { throw 'Choose a simple video name for evidence.' }
        $null=New-VMUseEvidence (Join-Path $folder $annotations.EvidenceName) ([datetime]::UtcNow)
    }
    $null=Get-VMRecordingTool ffmpeg
    $null=Get-VMRecordingTool ffprobe
    if (-not $Seconds) { $Seconds=900 }

    $vm=Start-VMUseVM -VM (Get-VMUseVM $Name) -NoPark:$NoPark
    # A display that went to sleep records black: wake it with a Shift tap.
    Send-VMUseKey -VM $vm -KeyCode 0x10
    Start-Sleep -Milliseconds 700

    $stopFile=Join-Path $folder ([guid]::NewGuid().ToString('N') + '.stop')
    $job=Save-VMUseRecording -VM $vm -Path $video -Seconds $Seconds -Width $Width -FramesPerSecond $FramesPerSecond -StopFile $stopFile -AsJob
    while (@(Receive-Job $job -Keep -ErrorAction Stop) -notcontains 'Recording started') {
        if ($job.State -in 'Completed','Failed','Stopped') { throw "The recorder ended before its first frame ($($job.State))." }
        Start-Sleep -Milliseconds 200
    }
    Write-Host "Recording $Name to $video..."
    if ($Evidence) { $annotations.EvidenceStart=[datetime]::UtcNow }

    $actionsFailed=$false
    if ($ActionsPath) {
        Start-Sleep -Milliseconds ([int]($HoldSeconds*1000))
        & (Get-VMSkillScript vm-use Invoke-VMDesktop.ps1) -Name $Name -ActionsPath $ActionsPath -Folder $folder -Values $Values -NoPark:$NoPark @annotations
        $actionsFailed=($LASTEXITCODE -ne 0)
        Start-Sleep -Milliseconds ([int]($HoldSeconds*1000))
        [IO.File]::WriteAllText($stopFile,'')
    }
    $lines=@(Receive-Job $job -Wait -ErrorAction Stop)
    if ($lines -notcontains $video) { throw "The recorder did not finish the file. It said: $($lines -join ' | ')" }

    $info=Get-VMRecordingInfo -Path $video
    if ($info.Codec -ne 'h264' -or $info.Seconds -lt 0.5) { throw "The file does not look right: codec $($info.Codec), $($info.Seconds) s." }
    $last=Export-VMRecordingFrame -Path $video -Destination ([IO.Path]::ChangeExtension($video,'.last.png'))
    $extra=@()
    if ($Gif) { $extra+=Convert-VMRecording -Path $video -Format gif }
    if ($WebP) { $extra+=Convert-VMRecording -Path $video -Format webp }
    $state=if ($NoPark) { 'Running; parking is not armed' } else { "Running, parks at $((Register-VMUsePark -VM $vm).ToString('HH:mm')) unless used" }

    Write-Host "RECORDING SAVED: $video"
    Write-Host ('  Video:      {0}, {1}x{2}, {3:N1} s, {4:N1} MB' -f $info.Codec,$info.Width,$info.Height,$info.Seconds,((Get-Item -LiteralPath $video).Length/1MB))
    Write-Host "  Capture:    $($lines | Where-Object { $_ -like 'Sampled *' })"
    Write-Host "  Last frame: $($last.FullName)"
    foreach ($file in $extra) { Write-Host ('  Also:       {0} ({1:N1} MB)' -f $file.FullName,($file.Length/1MB)) }
    Write-Host "  VM state:   $state"
    if ($actionsFailed) { Write-Host 'RECORDING FAILED: the desktop actions failed (see above); the video shows what happened until then.' }
    else { $exitCode=0 }
} catch { Write-Host "RECORDING FAILED: $($_.Exception.Message)" }
finally {
    if ($job) { try { if ($stopFile) { [IO.File]::WriteAllText($stopFile,'') }; $null=Wait-Job $job -Timeout 60; Remove-Job $job -Force } catch { } }
    if ($vm -and -not $NoPark) { try { $null=Register-VMUsePark -VM $vm } catch { } }
    if ($stopFile -and (Test-Path -LiteralPath $stopFile)) { Remove-Item -LiteralPath $stopFile -Force -ErrorAction SilentlyContinue }
}
exit $exitCode
