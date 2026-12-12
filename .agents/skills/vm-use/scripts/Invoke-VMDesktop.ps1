#Requires -Version 5.1
# Runs a list of desktop actions on a test VM's console in one elevated call:
# keys, text, mouse, waits and screenshots, so a whole step of work in an
# application's window costs one UAC prompt. The console must be signed in
# (Connect-VMUseConsole; New-TestVM.ps1 and the VMS install scripts do it).
#
#   -Name <vm>
#   -ActionsPath <file>   one action per line; empty lines and # lines are skipped
#   -Folder <folder>      where screenshots go; it must exist
#   -NoPark               keep the VM running afterwards instead of arming parking
#
# Actions:
#   shot <name>                  screenshot to <Folder>\<name>.png; when that
#                                file exists, <name>-2.png, -3 and so on (the
#                                output line names the file)
#   wait <seconds>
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
    [switch]$NoPark
)
$ErrorActionPreference='Stop'
$exitCode=1
$vm=$null
# Screenshots never replace a file: a name already used gets a number.
$shotPath={ param($Base) $path=Join-Path $Folder "$Base.png"; for ($n=2; Test-Path -LiteralPath $path; $n++) { $path=Join-Path $Folder "$Base-$n.png" }; $path }
try {
    . (Join-Path $PSScriptRoot 'VM-Use.ps1')
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { throw "The screenshot folder does not exist: $Folder" }
    $actions=@([IO.File]::ReadAllLines((Resolve-Path -LiteralPath $ActionsPath).ProviderPath) | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notlike '#*' })
    if (-not $actions.Count) { throw "No actions in $ActionsPath." }
    $vm=Start-VMUseVM -VM (Get-VMUseVM $Name) -NoPark:$NoPark
    $number={ param($Text) if ($Text -match '^0x([0-9a-fA-F]+)$') { [Convert]::ToInt32($Matches[1],16) } else { [int]$Text } }
    $index=0
    foreach ($action in $actions) {
        $index++
        $verb,$rest=$action -split '\s+',2
        $words=@(if ($rest) { $rest -split '\s+' })
        switch ($verb.ToLowerInvariant()) {
            'shot' {
                if ($rest -notmatch '^[A-Za-z0-9._-]+$') { throw "Action ${index}: a screenshot name has letters, digits, dot, hyphen and underscore only." }
                $file=Save-VMUseScreenshot -VM $vm -Path (& $shotPath $rest)
                Write-Host "$index shot $($file.FullName)"
            }
            'wait' { Start-Sleep -Milliseconds ([int]([double]$rest*1000)); Write-Host "$index wait $rest" }
            'run' {
                Send-VMUseKey -VM $vm -KeyCode 0x52 -Hold 0x5B
                Start-Sleep -Milliseconds 1500
                Send-VMUseText -VM $vm -Text $rest
                Start-Sleep -Milliseconds 300
                Send-VMUseKey -VM $vm -KeyCode 13
                Write-Host "$index run $rest"
            }
            'text' { Send-VMUseText -VM $vm -Text $rest; Write-Host "$index text ($($rest.Length) characters)" }
            'user' { Send-VMUseText -VM $vm -Text ((Get-VMSecret -Name $rest -Required).UserName -split '\\')[-1]; Write-Host "$index user of '$rest'" }
            'password' { Send-VMUseText -VM $vm -Text (Get-VMSecret -Name $rest -Required).GetNetworkCredential().Password; Write-Host "$index password of '$rest'" }
            'key' {
                $hold=@(); $at=[array]::IndexOf([string[]]$words,'hold')
                if ($at -ge 0) { $hold=@($words[($at+1)..($words.Count-1)] | ForEach-Object { [uint32](& $number $_) }) }
                Send-VMUseKey -VM $vm -KeyCode ([uint32](& $number $words[0])) -Hold $hold
                Write-Host "$index key $rest"
            }
            { $_ -in 'click','dblclick','rclick','move' } {
                $x=[int]$words[0]; $y=[int]$words[1]
                switch ($verb.ToLowerInvariant()) {
                    'click' { Send-VMUseMouse -VM $vm -X $x -Y $y -Button Left }
                    'dblclick' { Send-VMUseMouse -VM $vm -X $x -Y $y -Button Left -DoubleClick }
                    'rclick' { Send-VMUseMouse -VM $vm -X $x -Y $y -Button Right }
                    'move' { Send-VMUseMouse -VM $vm -X $x -Y $y }
                }
                Write-Host "$index $verb $x $y"
            }
            'drag' { Send-VMUseMouse -VM $vm -X ([int]$words[0]) -Y ([int]$words[1]) -ToX ([int]$words[2]) -ToY ([int]$words[3]); Write-Host "$index drag $rest" }
            'wheel' { Send-VMUseMouse -VM $vm -X ([int]$words[0]) -Y ([int]$words[1]) -WheelDelta ([int]$words[2]); Write-Host "$index wheel $rest" }
            default { throw "Action ${index}: '$verb' is not an action. See the top of Invoke-VMDesktop.ps1." }
        }
        # Give the guest a moment to react before the next input.
        if ($verb -notin 'shot','wait') { Start-Sleep -Milliseconds 400 }
    }
    if ($NoPark) { Write-Host 'DESKTOP ACTIONS DONE. The VM stays running; parking is not armed.' }
    else { Write-Host "DESKTOP ACTIONS DONE. The VM parks at $((Register-VMUsePark -VM $vm).ToString('HH:mm')) unless used." }
    $exitCode=0
} catch {
    Write-Host "DESKTOP ACTIONS FAILED: $($_.Exception.Message)"
    if ($vm) { try { $file=Save-VMUseScreenshot -VM $vm -Path (& $shotPath 'failed'); Write-Host "Screen at the failure: $($file.FullName)" } catch { } }
}
exit $exitCode
