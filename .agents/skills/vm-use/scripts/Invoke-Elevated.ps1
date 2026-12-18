#Requires -Version 5.1
<#
.SYNOPSIS
Runs one PowerShell script, or several in a row, as administrator in Windows
PowerShell 5.1 and returns the output and exit code to the caller.

.DESCRIPTION
Hyper-V cmdlets and the vm-* skills' scripts need an administrator. This
wrapper starts them elevated and keeps their output:

- In an elevated session it runs the script directly.
- Otherwise Windows prompts for elevation. After approval, the child runs
  with its console hidden and the wrapper streams its output from the log.

Either way every line is also appended to a log file, whose path is the first
line printed. The script runs with -NonInteractive, so a question it would ask
(a missing parameter) fails at once instead of waiting for an answer.

.PARAMETER Parameters
Parameters for the script as a hashtable. $true passes a switch, numbers and
arrays are passed as such, everything else as a literal string.

.PARAMETER Steps
Several scripts for one elevated run, so the user approves one prompt: an
array of hashtables, each with ScriptPath and optionally Parameters. They run
in order; the first one that ends with a nonzero exit code stops the run, and
that code is returned.

.EXAMPLE
$skills = "$HOME\.claude\skills"
& "$skills\vm-use\scripts\Invoke-Elevated.ps1" -ScriptPath "$skills\vm-use\scripts\Show-VMs.ps1"

.EXAMPLE
& "$skills\vm-use\scripts\Invoke-Elevated.ps1" -Steps @(
    @{ ScriptPath="$skills\vm-create-test\scripts\New-TestVM.ps1"; Parameters=@{ Name='Windows 11 Test MS-1234'; NoSignIn=$true } },
    @{ ScriptPath="$skills\vm-vms-license\scripts\Set-VMSLicense.ps1"; Parameters=@{ Name='Windows 11 Test MS-1234'; Product='v10' } },
    @{ ScriptPath="$skills\vm-vms-install-v10\scripts\Install-VMS10.ps1"; Parameters=@{ Name='Windows 11 Test MS-1234' } })
#>
[CmdletBinding()]
param(
    [string]$ScriptPath,
    [hashtable]$Parameters = @{},
    [object[]]$Steps,
    [string]$LogPath,
    [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9_.-]{0,79}\z')][string]$Work
)
$ErrorActionPreference='Stop'

function ConvertTo-ArgumentLiteral($Value) {
    if ($null -eq $Value) { throw 'Parameter values must not be $null.' }
    if ($Value -is [bool] -or $Value -is [switch]) { if ([bool]$Value) { return '$true' } else { return '$false' } }
    if ($Value -is [byte] -or $Value -is [int16] -or $Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) {
        return ([IConvertible]$Value).ToString([Globalization.CultureInfo]::InvariantCulture)
    }
    if ($Value -is [array]) { return '@('+((@($Value) | ForEach-Object { ConvertTo-ArgumentLiteral $_ }) -join ',')+')' }
    "'"+[Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent([string]$Value)+"'"
}

function Get-StepCommand([string]$Path,[hashtable]$Values) {
    # The script's full path and its arguments as text, after checking the
    # script parses and has every parameter named.
    $script=(Resolve-Path -LiteralPath $Path).ProviderPath
    if ([IO.Path]::GetExtension($script) -ne '.ps1') { throw "Not a PowerShell script: $script" }
    $tokens=$null; $parseErrors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($script,[ref]$tokens,[ref]$parseErrors)
    if ($parseErrors.Count) { throw "$(Split-Path -Leaf $script) has syntax errors: $($parseErrors[0].Message)" }
    $declared=@()
    if ($ast.ParamBlock) { $declared=@($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) }
    $common=@('WhatIf','Confirm','Verbose','Debug','ErrorAction','WarningAction','InformationAction')
    $arguments=@{}
    foreach ($key in $Values.Keys) {
        if ($key -notin $declared -and $key -notin $common) { throw "$(Split-Path -Leaf $script) has no parameter -$key. It has: $(($declared | ForEach-Object { "-$_" }) -join ', ')" }
        $arguments[[string]$key]=$Values[$key]
    }
    [pscustomobject]@{
        Script=$script
        Name=[IO.Path]::GetFileNameWithoutExtension($script)
        ArgumentText=(@($arguments.Keys | Sort-Object | ForEach-Object { "-${_}:$(ConvertTo-ArgumentLiteral $arguments[$_])" }) -join ' ')
    }
}

if ($Steps -and $ScriptPath) { throw 'Use -ScriptPath with -Parameters, or -Steps, not both.' }
if (-not $Steps) {
    if (-not $ScriptPath) { throw 'Supply -ScriptPath or -Steps.' }
    $Steps=@(@{ScriptPath=$ScriptPath;Parameters=$Parameters})
}
$commands=@(foreach ($step in $Steps) {
    if ($step -isnot [Collections.IDictionary] -or -not $step['ScriptPath']) { throw 'Each step is a hashtable with ScriptPath and, optionally, Parameters.' }
    $values=if ($step['Parameters']) { [hashtable]$step['Parameters'] } else { @{} }
    Get-StepCommand ([string]$step['ScriptPath']) $values
})

if (-not $LogPath) {
    $LogPath=Join-Path (Join-Path ([IO.Path]::GetTempPath()) 'vm-use') ("{0}-{1:yyyyMMdd-HHmmss}.log" -f $commands[0].Name,(Get-Date))
}
$LogPath=[IO.Path]::GetFullPath($LogPath)
New-Item -ItemType Directory -Path (Split-Path -Parent $LogPath) -Force | Out-Null
[IO.File]::WriteAllText($LogPath,'')

# Runs in Windows PowerShell 5.1. Every output stream goes to the log line by
# line, so the log can be followed while the script is still running. Lines are
# written with [Console]::Out: with redirected output Windows PowerShell would
# repeat anything sent through Write-Host as CLIXML on the error stream.
$body=''
for ($index=0; $index -lt $commands.Count; $index++) {
    $command=$commands[$index]
    $label="step $($index+1) of $($commands.Count), $($command.Name)"
    if ($commands.Count -gt 1) { $body+="    Write-Line $(ConvertTo-ArgumentLiteral "=== $label ===")`r`n" }
    $body+=@"
    `$global:LASTEXITCODE=0
    & $(ConvertTo-ArgumentLiteral $command.Script) $($command.ArgumentText) *>&1 | ForEach-Object {
        if (`$_ -is [Management.Automation.WarningRecord]) { 'WARNING: '+`$_.Message } else { `$_ }
    } | Out-String -Stream -Width 250 | ForEach-Object { Write-Line `$_ }
    `$code=[int]`$LASTEXITCODE

"@
    if ($index -lt $commands.Count-1) {
        $body+="    if (`$code -ne 0) { Write-Line ($(ConvertTo-ArgumentLiteral "STOPPED: $label ended with exit code ")+`$code+'; the later steps were not run.'); exit `$code }`r`n"
    }
}
$inner=@"
`$ProgressPreference='SilentlyContinue'
`$global:VMUseWork=$(ConvertTo-ArgumentLiteral ([string]$Work))
`$log=$(ConvertTo-ArgumentLiteral $LogPath)
`$encoding=New-Object Text.UTF8Encoding(`$false)
function Write-Line([string]`$Text) {
    [IO.File]::AppendAllText(`$log,`$Text+"``r``n",`$encoding)
    [Console]::Out.WriteLine(`$Text)
}
`$code=1
try {
$body} catch {
    Write-Line ('FAILED: '+`$_.Exception.Message)
    `$code=1
}
exit `$code
"@
$encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inner))
$powershell="$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$processArguments=@('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-EncodedCommand',$encoded)
$isAdmin=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

Write-Output "Log: $LogPath"
if ($isAdmin) {
    # The script's own output all arrives on the output stream. On the error
    # stream Windows PowerShell adds progress records of its jobs as CLIXML,
    # which is dropped here; anything else on that stream is passed on.
    $ErrorActionPreference='Continue'
    $clixml=$false
    & $powershell @processArguments 2>&1 | ForEach-Object {
        if ($_ -isnot [Management.Automation.ErrorRecord]) { return $_ }
        $text=[string]$_.Exception.Message
        if ($text -like '#< CLIXML*') { $clixml=$true }
        if (-not $clixml) { $text }
    }
    exit $LASTEXITCODE
}

Write-Output 'This session is not elevated: waiting for the user to approve the UAC prompt...'
try { $process=Start-Process -FilePath $powershell -Verb RunAs -WindowStyle Hidden -PassThru -ArgumentList $processArguments }
catch {
    Write-Output "NOT STARTED: elevation was declined or timed out, so nothing ran. $($_.Exception.Message)"
    exit 1223
}
# Stream the log while the elevated process runs.
$stream=[IO.FileStream]::new($LogPath,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
$reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8)
$pending=''
try {
    do {
        $finished=$process.WaitForExit(1000)
        $pending+=$reader.ReadToEnd()
        $lines=$pending -split "`r?`n"
        $pending=$lines[-1]
        if ($lines.Count -gt 1) { $lines[0..($lines.Count-2)] | Write-Output }
    } until ($finished)
    $pending+=$reader.ReadToEnd()
    if ($pending) { $pending -split "`r?`n" | Where-Object { $_ } | Write-Output }
} finally { $reader.Dispose() }
exit $process.ExitCode
