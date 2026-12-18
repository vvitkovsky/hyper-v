# Basic-session desktop helpers: display, screenshots and mouse. VM-Use.ps1
# loads these in the host wrapper. Video recording is in the vm-recording skill.
function Get-VMUseDisplay {
    param([Parameter(Mandatory)]$VM)
    $id = [guid]$VM.Id
    $heads = @(Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_VideoHead -Filter "SystemName='$id'" -ErrorAction Stop |
        Where-Object { $_.CurrentHorizontalResolution -gt 0 -and $_.CurrentVerticalResolution -gt 0 })
    if ($heads.Count -ne 1) { throw "Expected one active basic-session display on '$($VM.Name)', found $($heads.Count)." }
    $heads[0]
}

function Get-VMUseFrameSource {
    param($VM, [int]$Width, [switch]$Video)
    $head = Get-VMUseDisplay -VM $VM
    $w = [int]$head.CurrentHorizontalResolution
    $h = [int]$head.CurrentVerticalResolution
    if ($Video) {
        $scaled = [Math]::Min($w, $Width)
        $h = [int](2 * [Math]::Max(1, [Math]::Round($h * $scaled / $w / 2)))
        $w = [int](2 * [Math]::Floor($scaled / 2))
    }
    $ns = 'root\virtualization\v2'
    $id = [guid]$VM.Id
    $system = Get-CimInstance -Namespace $ns -ClassName Msvm_ComputerSystem -Filter "Name='$id'" -ErrorAction Stop
    $settings = @(Get-CimAssociatedInstance -InputObject $system -ResultClassName Msvm_VirtualSystemSettingData -ErrorAction Stop |
        Where-Object VirtualSystemType -eq 'Microsoft:Hyper-V:System:Realized')
    if ($settings.Count -ne 1) { throw "Cannot resolve the running configuration of '$($VM.Name)'." }
    [pscustomobject]@{
        Service = Get-CimInstance -Namespace $ns -ClassName Msvm_VirtualSystemManagementService -ErrorAction Stop
        Arguments = @{ TargetSystem = $settings[0]; WidthPixels = [uint16]$w; HeightPixels = [uint16]$h }
        Width = $w
        Height = $h
    }
}

function Read-VMUseFrame {
    param($Source)
    $r = Invoke-CimMethod -InputObject $Source.Service -MethodName GetVirtualSystemThumbnailImage -Arguments $Source.Arguments -ErrorAction Stop
    $expected = $Source.Width * $Source.Height * 2
    [byte[]]$pixels = $r.ImageData
    if ($r.ReturnValue -ne 0 -or $pixels.Length -notin @($expected, ($expected + 4))) {
        throw "Hyper-V returned an incomplete console frame (result $($r.ReturnValue), $($r.ImageData.Length) bytes)."
    }
    if ($pixels.Length -gt $expected) {
        # This host returns a WMI octet string: a four-byte big-endian
        # length (including the length itself), followed by RGB565 pixels.
        $size = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($pixels, 0))
        if ($size -ne $pixels.Length) { throw 'Unexpected Hyper-V console frame prefix.' }
        $frame = [byte[]]::new($expected)
        [Buffer]::BlockCopy($pixels, 4, $frame, 0, $expected)
        return ,$frame
    }
    return ,$pixels
}

function Save-VMUseScreenshot {
    param([Parameter(Mandatory)]$VM, [Parameter(Mandatory)][string]$Path)
    if ([IO.Path]::GetExtension($Path) -ne '.png') { throw 'Choose a .png file for the screenshot.' }
    $source = Get-VMUseFrameSource -VM $VM
    [byte[]]$frame = Read-VMUseFrame $source
    Add-Type -AssemblyName System.Drawing
    $format = [Drawing.Imaging.PixelFormat]::Format16bppRgb565
    $bitmap = [Drawing.Bitmap]::new($source.Width, $source.Height, $format)
    $pathFull = [IO.Path]::GetFullPath($Path)
    try {
        $rect = [Drawing.Rectangle]::new(0, 0, $bitmap.Width, $bitmap.Height)
        $bits = $bitmap.LockBits($rect, [Drawing.Imaging.ImageLockMode]::WriteOnly, $format)
        try {
            $rowBytes = $bitmap.Width * 2
            for ($y = 0; $y -lt $bitmap.Height; $y++) {
                $dst = [IntPtr]::Add($bits.Scan0, $y * $bits.Stride)
                [Runtime.InteropServices.Marshal]::Copy($frame, $y * $rowBytes, $dst, $rowBytes)
            }
        } finally { $bitmap.UnlockBits($bits) }
        $stream = [IO.File]::Open($pathFull, 'CreateNew', 'Write', 'None')
        try { $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Png) }
        catch { $stream.Dispose(); [IO.File]::Delete($pathFull); throw }
        finally { $stream.Dispose() }
    } finally { $bitmap.Dispose() }
    Get-Item -LiteralPath $pathFull
}

function Send-VMUseMouse {
    [CmdletBinding(DefaultParameterSetName='Move')]
    param(
        [Parameter(Mandatory)]$VM,
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y,
        [Parameter(Mandatory, ParameterSetName='Click')]
        [Parameter(ParameterSetName='Drag')]
        [ValidateSet('Left','Right','Middle')][string]$Button = 'Left',
        [Parameter(ParameterSetName='Click')][switch]$DoubleClick,
        [Parameter(Mandatory, ParameterSetName='Drag')][int]$ToX,
        [Parameter(Mandatory, ParameterSetName='Drag')][int]$ToY,
        [Parameter(Mandatory, ParameterSetName='Wheel')][int]$WheelDelta
    )
    $head = Get-VMUseDisplay -VM $VM
    $width = $head.CurrentHorizontalResolution
    $height = $head.CurrentVerticalResolution
    $drag = $PSCmdlet.ParameterSetName -eq 'Drag'
    if ($X -lt 0 -or $Y -lt 0 -or $X -ge $width -or $Y -ge $height -or
        ($drag -and ($ToX -lt 0 -or $ToY -lt 0 -or $ToX -ge $width -or $ToY -ge $height))) {
        throw "Mouse coordinates must be inside the $width x $height console."
    }
    $id = [guid]$VM.Id
    $mouse = Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_SyntheticMouse -Filter "SystemName='$id'" -ErrorAction Stop
    if (!$mouse) { throw "No synthetic mouse on '$($VM.Name)'." }
    function Send-MouseMethod($Method, $Arguments) {
        $r = Invoke-CimMethod -InputObject $mouse -MethodName $Method -Arguments $Arguments -ErrorAction Stop
        if ($r.ReturnValue -ne 0) { throw "$Method failed with Hyper-V result $($r.ReturnValue)." }
    }
    Send-MouseMethod SetAbsolutePosition @{horizontalPosition=$X; verticalPosition=$Y}
    $index = [uint32]@{Left=1; Right=2; Middle=3}[$Button]
    switch ($PSCmdlet.ParameterSetName) {
        Click {
            Send-MouseMethod ClickButton @{buttonIndex=$index}
            if ($DoubleClick) { Send-MouseMethod ClickButton @{buttonIndex=$index} }
        }
        Wheel { Send-MouseMethod SetScrollPosition @{scrollPositionDelta=$WheelDelta} }
        Drag {
            Send-MouseMethod SetButtonState @{buttonIndex=$index; isDown=$true}
            try {
                # Cross the drag threshold while the button is held.
                foreach ($step in 1..8) {
                    $px = [int]($X + ($ToX - $X) * $step / 8)
                    $py = [int]($Y + ($ToY - $Y) * $step / 8)
                    Send-MouseMethod SetAbsolutePosition @{horizontalPosition=$px; verticalPosition=$py}
                    Start-Sleep -Milliseconds 20
                }
            } finally { Send-MouseMethod SetButtonState @{buttonIndex=$index; isDown=$false} }
        }
    }
}

function Get-VMUsePixel {
    # The colour of one console pixel as #rrggbb, read from a fresh frame. The
    # frame is RGB565; each channel is widened by repeating its high bits, as
    # the PNG screenshots are, so a colour read from a screenshot matches.
    param([Parameter(Mandatory)]$VM,[Parameter(Mandatory)][int]$X,[Parameter(Mandatory)][int]$Y,$Source)
    if (-not $Source) { $Source = Get-VMUseFrameSource -VM $VM }
    if ($X -lt 0 -or $Y -lt 0 -or $X -ge $Source.Width -or $Y -ge $Source.Height) { throw "Pixel $X,$Y is outside the $($Source.Width)x$($Source.Height) console." }
    [byte[]]$frame = Read-VMUseFrame $Source
    $i = ($Y * $Source.Width + $X) * 2
    $v = [int]$frame[$i] -bor ([int]$frame[$i + 1] -shl 8)
    $r5 = ($v -shr 11) -band 31; $g6 = ($v -shr 5) -band 63; $b5 = $v -band 31
    '#{0:x2}{1:x2}{2:x2}' -f (($r5 -shl 3) -bor ($r5 -shr 2)), (($g6 -shl 2) -bor ($g6 -shr 4)), (($b5 -shl 3) -bor ($b5 -shr 2))
}

function Test-VMUseColor {
    # Whether two #rrggbb colours are within Tolerance on every channel.
    param([string]$Actual,[string]$Expected,[int]$Tolerance = 12)
    foreach ($at in 1, 3, 5) {
        if ([Math]::Abs([Convert]::ToInt32($Actual.Substring($at, 2), 16) - [Convert]::ToInt32($Expected.Substring($at, 2), 16)) -gt $Tolerance) { return $false }
    }
    $true
}

function Invoke-VMUseDesktopActions {
    # Runs desktop action lines on a running, signed-in VM (the format is in
    # Invoke-VMDesktop.ps1). {name} in a line is replaced from Values
    # ('name=value' strings) first. Throws at the first action that fails.
    param(
        [Parameter(Mandatory)]$VM,
        [Parameter(Mandatory)][string[]]$Lines,
        [Parameter(Mandatory)][string]$Folder,
        [string[]]$Values = @(),
        $Evidence
    )
    $map = @{}
    foreach ($pair in $Values) {
        if ($pair -notmatch '^([A-Za-z][A-Za-z0-9_]*)=(.*)$') { throw "A value is name=value: '$pair'." }
        $map[$Matches[1]] = $Matches[2]
    }
    $actions = @($Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notlike '#*' } | ForEach-Object {
        $line = $_
        if ($line -match '^(?:(?:also|if\s+\S+\s+\S+\s+\S+)\s+)*(step|check)\b') {
            if (!$Evidence) { throw 'Enable evidence for step and check actions.' }
            if ($line -match '\{[A-Za-z][A-Za-z0-9_]*\}') { throw 'Use literal public labels in evidence.' }
        }
        foreach ($key in $map.Keys) { $line = $line.Replace('{' + $key + '}', $map[$key]) }
        if ($line -match '\{([A-Za-z][A-Za-z0-9_]*)\}') { throw "The action '$_' needs a value for {$($Matches[1])}: pass Values @('$($Matches[1])=...')." }
        $line
    })
    if (-not $actions.Count) { throw 'No actions.' }
    $shotPath = { param($Base) $path = Join-Path $Folder "$Base.png"; for ($n = 2; Test-Path -LiteralPath $path; $n++) { $path = Join-Path $Folder "$Base-$n.png" }; $path }
    $number = { param($Text) if ($Text -match '^0x([0-9a-fA-F]+)$') { [Convert]::ToInt32($Matches[1], 16) } else { [int]$Text } }
    $source = $null
    $probe = {
        # Words x y #rrggbb [x y #rrggbb ...]: the index of the first that matches, else -1, and what was seen.
        param([string[]]$Words, [string]$Where)
        if (-not $Words.Count -or $Words.Count % 3) { throw "${Where}: give x y #rrggbb, one or more times." }
        if (-not $script:desktopSource) { $script:desktopSource = Get-VMUseFrameSource -VM $VM }
        $seen = @()
        for ($k = 0; $k -lt $Words.Count; $k += 3) {
            if ($Words[$k + 2] -notmatch '^#[0-9a-fA-F]{6}$') { throw "${Where}: '$($Words[$k + 2])' is not a #rrggbb colour." }
            $color = Get-VMUsePixel -VM $VM -X ([int]$Words[$k]) -Y ([int]$Words[$k + 1]) -Source $script:desktopSource
            $seen += "$($Words[$k]),$($Words[$k + 1]) is $color (expected $($Words[$k + 2]))"
            if (Test-VMUseColor $color $Words[$k + 2]) { return [pscustomobject]@{ Index = $k / 3; Seen = $seen } }
        }
        [pscustomobject]@{ Index = -1; Seen = $seen }
    }
    $script:desktopSource = $null
    $script:desktopLastIf = $false
    $run = {
        param([string]$Action, [string]$Label)
        $verb, $rest = $Action -split '\s+', 2
        $words = @(if ($rest) { $rest -split '\s+' })
        switch ($verb.ToLowerInvariant()) {
            'step' {
                if (!$Evidence -or !$rest) { throw 'A step needs evidence and a label.' }
                Add-VMUseEvidence $Evidence 'step' $rest '' '' $null
            }
            'check' {
                if (!$Evidence -or !$rest) { throw 'A check needs evidence and an expectation.' }
                $file=Save-VMUseScreenshot -VM $VM -Path (& $shotPath "check-$index")
                Add-VMUseEvidence $Evidence 'check' $rest 'See screenshot' 'REVIEW' $file
            }
            'shot' {
                if ($rest -notmatch '^[A-Za-z0-9._-]+$') { throw "Action ${Label}: a screenshot name has letters, digits, dot, hyphen and underscore only." }
                $file = Save-VMUseScreenshot -VM $VM -Path (& $shotPath $rest)
                Add-VMUseEvidence $Evidence 'shot' '' '' '' $file
                Write-Host "$Label shot $($file.FullName)"
            }
            'wait' { Start-Sleep -Milliseconds ([int]([double]$rest * 1000)); Write-Host "$Label wait $rest" }
            'waitfor' {
                $seconds = [double]$words[0]
                $started = Get-Date
                do {
                    $found = & $probe @($words | Select-Object -Skip 1) "Action $Label"
                    if ($found.Index -ge 0) { break }
                    Start-Sleep -Milliseconds 700
                } while (((Get-Date) - $started).TotalSeconds -lt $seconds)
                if ($Evidence) {
                    $result=if ($found.Index -ge 0) { 'PASS' } else { 'FAIL' }
                    Add-VMUseEvidence $Evidence 'waitfor' $rest ($found.Seen -join ', ') $result $null
                }
                if ($found.Index -lt 0) { throw "Action ${Label}: after $seconds s the screen is not as expected: $($found.Seen -join '; ')." }
                Write-Host ("{0} waitfor: state {1} after {2:N1} s" -f $Label, ($found.Index + 1), ((Get-Date) - $started).TotalSeconds)
            }
            'if' {
                if ($words.Count -lt 4) { throw "Action ${Label}: if x y #rrggbb <action>." }
                $found = & $probe @($words[0..2]) "Action $Label"
                $script:desktopLastIf = ($found.Index -eq 0)
                if ($script:desktopLastIf) { & $run (($words | Select-Object -Skip 3) -join ' ') "$Label (if)" }
                else { Write-Host "$Label if: no match ($($found.Seen -join '')), skipped" }
            }
            'also' {
                # Runs only when the last if matched, so one if can have several actions.
                if (-not $rest) { throw "Action ${Label}: also <action>." }
                if ($script:desktopLastIf) { & $run $rest "$Label (also)" }
                else { Write-Host "$Label also: skipped" }
            }
            'pixel' {
                if (-not $script:desktopSource) { $script:desktopSource = Get-VMUseFrameSource -VM $VM }
                Write-Host "$Label pixel $($words[0]),$($words[1]) is $(Get-VMUsePixel -VM $VM -X ([int]$words[0]) -Y ([int]$words[1]) -Source $script:desktopSource)"
            }
            'run' {
                Send-VMUseKey -VM $VM -KeyCode 0x52 -Hold 0x5B
                Start-Sleep -Milliseconds 1500
                Send-VMUseText -VM $VM -Text $rest
                Start-Sleep -Milliseconds 300
                Send-VMUseKey -VM $VM -KeyCode 13
                Write-Host "$Label run $rest"
            }
            'text' { Send-VMUseText -VM $VM -Text $rest; Write-Host "$Label text ($($rest.Length) characters)" }
            'user' { Send-VMUseText -VM $VM -Text ((Get-VMSecret -Name $rest -Required).UserName -split '\\')[-1]; Write-Host "$Label user of '$rest'" }
            'password' { Send-VMUseText -VM $VM -Text (Get-VMSecret -Name $rest -Required).GetNetworkCredential().Password; Write-Host "$Label password of '$rest'" }
            'key' {
                $hold = @(); $at = [array]::IndexOf([string[]]$words, 'hold')
                if ($at -ge 0) { $hold = @($words[($at + 1)..($words.Count - 1)] | ForEach-Object { [uint32](& $number $_) }) }
                Send-VMUseKey -VM $VM -KeyCode ([uint32](& $number $words[0])) -Hold $hold
                Write-Host "$Label key $rest"
            }
            { $_ -in 'click', 'dblclick', 'rclick', 'move' } {
                $x = [int]$words[0]; $y = [int]$words[1]
                switch ($verb.ToLowerInvariant()) {
                    'click' { Send-VMUseMouse -VM $VM -X $x -Y $y -Button Left }
                    'dblclick' { Send-VMUseMouse -VM $VM -X $x -Y $y -Button Left -DoubleClick }
                    'rclick' { Send-VMUseMouse -VM $VM -X $x -Y $y -Button Right }
                    'move' { Send-VMUseMouse -VM $VM -X $x -Y $y }
                }
                Write-Host "$Label $verb $x $y"
            }
            'drag' { Send-VMUseMouse -VM $VM -X ([int]$words[0]) -Y ([int]$words[1]) -ToX ([int]$words[2]) -ToY ([int]$words[3]); Write-Host "$Label drag $rest" }
            'wheel' { Send-VMUseMouse -VM $VM -X ([int]$words[0]) -Y ([int]$words[1]) -WheelDelta ([int]$words[2]); Write-Host "$Label wheel $rest" }
            default { throw "Action ${Label}: '$verb' is not an action. See the top of Invoke-VMDesktop.ps1." }
        }
        # Give the guest a moment to react before the next input.
        if ($verb -notin 'step', 'check', 'shot', 'wait', 'waitfor', 'if', 'also', 'pixel') { Start-Sleep -Milliseconds 400 }
    }
    $index = 0
    foreach ($action in $actions) { $index++; & $run $action "$index" }
}

function Save-VMUseFailureShot {
    # The screen at a failure, in Folder, named failed(-n).png; returns the file or nothing.
    param($VM,[string]$Folder)
    if (-not $VM -or -not $Folder -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return }
    $path = Join-Path $Folder 'failed.png'; for ($n = 2; Test-Path -LiteralPath $path; $n++) { $path = Join-Path $Folder "failed-$n.png" }
    try { Save-VMUseScreenshot -VM $VM -Path $path } catch { }
}
