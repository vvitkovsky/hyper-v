#Requires -Version 5.1
# Runs a list of desktop actions on a test VM's console in one elevated call:
# keys, text, mouse, waits, screen checks and screenshots, so a whole piece of
# work in an application's windows costs one UAC prompt. The console must be
# signed in (Connect-VMUseConsole; New-TestVM.ps1 and the VMS install scripts
# do it).
#
#   -Name <vm>
#   -ActionsPath <file>   one action per line; empty lines and # lines are skipped
#   -Folder <folder>      where screenshots go; it must exist
#   -Values <name=value>  replaces {name} in the actions, for example
#                         @('clip=1900x1200.wmv'); a {name} left over is an error
#   -NoPark               keep the VM running afterwards instead of arming parking
#
# Actions:
#   shot <name>                  screenshot to <Folder>\<name>.png; when that
#                                file exists, <name>-2.png, -3 and so on (the
#                                output line names the file)
#   wait <seconds>
#   waitfor <seconds> <x> <y> <#rrggbb> [<x> <y> <#rrggbb> ...]
#                                waits until one of the pixels has its colour
#                                (each channel within 12), checking about every
#                                second; otherwise the run stops there. Use it
#                                before typing or clicking, so input only goes
#                                to the screen it was written for.
#   if <x> <y> <#rrggbb> <action>   runs the action only when the pixel has
#                                that colour now
#   also <action>                runs the action only when the last if matched
#                                (several actions for one if)
#   pixel <x> <y>                prints the pixel's colour, for writing checks
#   run <command line>           Win+R, the command line, Enter
#   text <text>                  types the rest of the line
#   user <secret name>           types the user name of a vm-secrets entry
#   password <secret name>       types its password; nothing of it is printed
#   key <code> [hold <code>...]  virtual-key codes, decimal or 0x..: 13 Enter,
#                                9 Tab, 27 Esc, 32 Space, 37-40 arrows, 46 Del,
#                                0x73 F4; hold 0x10 Shift, 0x11 Ctrl, 0x12 Alt,
#                                0x5B Windows
#   click|dblclick|rclick <x> <y>   pixels of a screenshot, from its top left
#   move <x> <y>
#   drag <x> <y> <toX> <toY>
#   wheel <x> <y> <delta>        120 scrolls one notch up, -120 down
#
# A failing action ends the run with exit code 1; a last screenshot named
# 'failed' is taken first. Run through Invoke-Elevated.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [Parameter(Mandatory=$true)][string]$ActionsPath,
    [Parameter(Mandatory=$true)][string]$Folder,
    [string[]]$Values=@(),
    [switch]$NoPark,
    [ValidatePattern('\A[A-Za-z0-9_.-]+\z')][string]$EvidenceName,
    [datetime]$EvidenceStart=[datetime]::UtcNow
)
$ErrorActionPreference='Stop'
$exitCode=1
$vm=$null
$evidence=$null
try {
    . (Join-Path $PSScriptRoot 'VM-Use.ps1')
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { throw "The screenshot folder does not exist: $Folder" }
    $lines=[IO.File]::ReadAllLines((Resolve-Path -LiteralPath $ActionsPath).ProviderPath)
    if ($EvidenceName) { $evidence=New-VMUseEvidence (Join-Path $Folder $EvidenceName) $EvidenceStart }
    $vm=Start-VMUseVM -VM (Get-VMUseVM $Name) -NoPark:$NoPark
    Invoke-VMUseDesktopActions -VM $vm -Lines $lines -Folder $Folder -Values $Values -Evidence $evidence
    if ($NoPark) { Write-Host 'DESKTOP ACTIONS DONE. The VM stays running; parking is not armed.' }
    else { Write-Host "DESKTOP ACTIONS DONE. The VM parks at $((Register-VMUsePark -VM $vm).ToString('HH:mm')) unless used." }
    $exitCode=0
} catch {
    Write-Host "DESKTOP ACTIONS FAILED: $($_.Exception.Message)"
    $file=if (Get-Command Save-VMUseFailureShot -ErrorAction SilentlyContinue) { Save-VMUseFailureShot -VM $vm -Folder $Folder }
    if ($file) { Write-Host "Screen at the failure: $($file.FullName)" }
    if ($evidence) { Add-VMUseEvidence $evidence 'failure' 'Actions complete' 'Stopped' 'FAIL' $file }
} finally {
    if ($evidence) {
        try { Save-VMUseEvidence $evidence ($exitCode -eq 0) }
        catch { Write-Host "EVIDENCE FAILED: $($_.Exception.Message)"; $exitCode=1 }
    }
}
exit $exitCode
