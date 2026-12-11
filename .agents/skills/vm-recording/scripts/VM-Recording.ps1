# Video recording of a VM's basic-session display. Load after vm-use's
# VM-Use.ps1, whose desktop helpers read the frames:
#   . (Get-VMSkillScript vm-recording VM-Recording.ps1)
# Record-VMDesktop.ps1 is the script to run; these are its parts.
$VMRecordingScripts=$PSScriptRoot

function Get-VMRecordingTool {
    # Full path of ffmpeg.exe or ffprobe.exe: from PATH, else from the WinGet
    # links folder, where "winget install Gyan.FFmpeg" puts them.
    param([Parameter(Mandatory=$true)][ValidateSet('ffmpeg','ffprobe')][string]$Name)
    $tool=Get-Command "$Name.exe" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($tool) { return $tool.Source }
    $link=Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links\$Name.exe"
    if (Test-Path -LiteralPath $link -PathType Leaf) { return $link }
    throw "$Name.exe is not on PATH. Recording needs ffmpeg with the libx264 encoder on the host, for example from 'winget install Gyan.FFmpeg'; ask the user before installing it."
}

function Invoke-VMRecordingTool {
    # Runs ffmpeg or ffprobe hidden and returns its standard output; throws
    # with the tool's error text when it fails.
    param([Parameter(Mandatory=$true)][string]$Name,[Parameter(Mandatory=$true)][string]$Arguments)
    $start=[Diagnostics.ProcessStartInfo]::new()
    $start.FileName=Get-VMRecordingTool $Name
    $start.Arguments=$Arguments
    $start.UseShellExecute=$false
    $start.CreateNoWindow=$true
    $start.RedirectStandardOutput=$true
    $start.RedirectStandardError=$true
    $process=[Diagnostics.Process]::Start($start)
    try {
        $errors=$process.StandardError.ReadToEndAsync()
        $output=$process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "$Name exited $($process.ExitCode): $($errors.GetAwaiter().GetResult().Trim())" }
        $output
    } finally { $process.Dispose() }
}

function Save-VMUseRecording {
    # Records the VM's display as a silent H.264 MP4 for -Seconds, or until
    # the file -StopFile appears, whichever comes first. Writes 'Recording
    # started' once the first frame is captured, at the end a line with the
    # number of frames sampled, and last the path of the finished file.
    # -AsJob records in a background job, so the caller can operate the
    # desktop meanwhile; read the same lines from the job.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$VM,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateRange(1,86400)][int]$Seconds,
        [ValidateRange(2,8192)][int]$Width = 800,
        [ValidateRange(1,30)][int]$FramesPerSecond = 8,
        [string]$StopFile,
        [switch]$AsJob
    )
    $outputPath = [IO.Path]::GetFullPath($Path)
    if ([IO.Path]::GetExtension($outputPath) -ne '.mp4') { throw 'Choose an .mp4 file for the recording.' }
    if ([IO.File]::Exists($outputPath)) { throw "File already exists: $outputPath" }
    if (-not [IO.Directory]::Exists([IO.Path]::GetDirectoryName($outputPath))) { throw "The folder of the recording does not exist: $([IO.Path]::GetDirectoryName($outputPath))" }
    $null = Get-VMRecordingTool ffmpeg
    if ($AsJob) {
        # The job is another process with its own CIM objects; it loads the
        # helpers again.
        return Start-Job -ArgumentList $VMUseScripts,$VMRecordingScripts,$VM.Id,$outputPath,$Seconds,$Width,$FramesPerSecond,$StopFile -ScriptBlock {
            param($UseScripts,$RecordingScripts,$Id,$Destination,$Duration,$CaptureWidth,$Rate,$Stop)
            $ErrorActionPreference = 'Stop'
            . (Join-Path $UseScripts 'VM-Use.ps1')
            . (Join-Path $RecordingScripts 'VM-Recording.ps1')
            Save-VMUseRecording -VM (Get-VM -Id $Id) -Path $Destination -Seconds $Duration -Width $CaptureWidth -FramesPerSecond $Rate -StopFile $Stop
        }
    }
    $source = Get-VMUseFrameSource -VM $VM -Width $Width -Video
    $directory = [IO.Path]::GetDirectoryName($outputPath)
    $temporary = Join-Path $directory ([guid]::NewGuid().ToString('N') + '.mp4')
    $size = "$($source.Width)x$($source.Height)"
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Get-VMRecordingTool ffmpeg
    $start.Arguments = "-hide_banner -loglevel error -nostdin -n -f rawvideo -pix_fmt rgb565le -s $size -r $FramesPerSecond -i pipe:0 -an -c:v libx264 -preset veryfast -pix_fmt yuv420p -movflags +faststart ""$temporary"""
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardError = $true
    [byte[]]$frame = Read-VMUseFrame $source
    $process = [Diagnostics.Process]::Start($start)
    try {
        $errors = $process.StandardError.ReadToEndAsync()
        $pipe = $process.StandardInput.BaseStream
        $total = $Seconds * $FramesPerSecond
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $pipe.Write($frame, 0, $frame.Length)
        Write-Output 'Recording started'
        $written = 1
        $sampled = 1
        while ($written -lt $total) {
            if ($StopFile -and [IO.File]::Exists($StopFile)) { break }
            # Sample just before the next output tick. When capture runs
            # slower than requested, fill the intervening ticks with the
            # preceding frame so the movie keeps wall-clock time.
            [byte[]]$next = Read-VMUseFrame $source
            $sampled++
            $due = [Math]::Min($total, [int][Math]::Ceiling($clock.Elapsed.TotalSeconds * $FramesPerSecond))
            while ($written -lt $due) {
                $pipe.Write($frame, 0, $frame.Length)
                $written++
            }
            if ($written -ge $total) { break }
            $delay = [int](1000 * ($written / $FramesPerSecond - $clock.Elapsed.TotalSeconds))
            if ($delay -gt 0) { Start-Sleep -Milliseconds $delay }
            $frame = $next
            $pipe.Write($frame, 0, $frame.Length)
            $written++
        }
        $elapsed = $clock.Elapsed.TotalSeconds
        $process.StandardInput.Close()
        $process.WaitForExit()
        $message = $errors.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw "ffmpeg exited $($process.ExitCode): $message" }
        [IO.File]::Move($temporary, $outputPath)
        Write-Output ('Sampled {0} frames in {1:N1} s ({2:N1} per second), wrote {3} at {4} per second' -f $sampled,$elapsed,($sampled/[Math]::Max(0.1,$elapsed)),$written,$FramesPerSecond)
        Write-Output $outputPath
    } finally {
        try { if ($process.StandardInput.BaseStream.CanWrite) { $process.StandardInput.Close() } } catch { } finally {
            $process.WaitForExit()
            $process.Dispose()
            if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
        }
    }
}

function Get-VMRecordingInfo {
    # Codec, size, frame rate and duration of a video file, read by ffprobe.
    param([Parameter(Mandatory=$true)][string]$Path)
    $json=Invoke-VMRecordingTool ffprobe "-v error -select_streams v:0 -show_entries stream=codec_name,width,height,r_frame_rate:format=duration -of json ""$Path""" | ConvertFrom-Json
    $stream=@($json.streams)[0]
    if (-not $stream) { throw "ffprobe found no video stream in $Path." }
    [pscustomobject]@{
        Codec=[string]$stream.codec_name
        Width=[int]$stream.width
        Height=[int]$stream.height
        FrameRate=[string]$stream.r_frame_rate
        Seconds=[double]::Parse([string]$json.format.duration,[Globalization.CultureInfo]::InvariantCulture)
    }
}

function Export-VMRecordingFrame {
    # Saves the last frame of a video as a PNG, to look at the final state.
    param([Parameter(Mandatory=$true)][string]$Path,[Parameter(Mandatory=$true)][string]$Destination)
    # Reads the last second and overwrites the image with each frame, which
    # leaves the last one.
    $null=Invoke-VMRecordingTool ffmpeg "-hide_banner -loglevel error -nostdin -y -sseof -1 -i ""$Path"" -update 1 ""$Destination"""
    Get-Item -LiteralPath $Destination
}

function Convert-VMRecording {
    # Makes an animated GIF or WebP beside the MP4, on the MP4's own timeline,
    # so holds and action timing survive.
    param([Parameter(Mandatory=$true)][string]$Path,[Parameter(Mandatory=$true)][ValidateSet('gif','webp')][string]$Format)
    $destination=[IO.Path]::ChangeExtension($Path,".$Format")
    if ($Format -eq 'gif') { $arguments="-filter_complex ""[0:v]split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5"" -loop 0" }
    else { $arguments='-c:v libwebp_anim -lossless 0 -quality 75 -loop 0 -an' }
    $null=Invoke-VMRecordingTool ffmpeg "-hide_banner -loglevel error -nostdin -y -i ""$Path"" $arguments ""$destination"""
    Get-Item -LiteralPath $destination
}
