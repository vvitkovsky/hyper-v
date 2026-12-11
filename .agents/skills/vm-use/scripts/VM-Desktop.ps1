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
