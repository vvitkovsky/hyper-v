#Requires -Version 5.1
# Lists the ISO files under the "OS images" folder of the settings, or shows
# which one a request such as -OS 'Windows Server 2022' selects. Read-only and
# needs no administrator. The editions inside an image are listed by
# New-VM.ps1 -Plan, which has to mount it.
[CmdletBinding()]
param([string]$OS)
$ErrorActionPreference='Stop'
try {
    . (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-use\scripts\VM-Common.ps1')
    . (Join-Path $PSScriptRoot 'OS-Image.ps1')
    Write-Host "OS images: $(Get-VMSetting 'OS images')"
    if ($OS) {
        $image=Select-VMOSImage -OS $OS
        Write-Host ("SELECTED for '{0}': {1} ({2:N1} GB)" -f $OS,$image.Relative,($image.Length/1GB))
        exit 0
    }
    $images=@(Get-VMOSImageFiles | Sort-Object Relative)
    if (-not $images.Count) { Write-Host '  no ISO files found' }
    foreach ($image in $images) { Write-Host ("  {0} ({1:N1} GB)" -f $image.Relative,($image.Length/1GB)) }
    Write-Host 'New-VM.ps1 supports Windows 10 and Windows Server 2016 or later.'
    exit 0
} catch { Write-Host "NO IMAGE: $($_.Exception.Message)"; exit 1 }
