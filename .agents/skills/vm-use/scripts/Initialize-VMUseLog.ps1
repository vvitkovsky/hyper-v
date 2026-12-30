#Requires -Version 5.1
# Reserve a unique log before elevation. An explicit path keeps its overwrite semantics.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Name,
    [string]$LogPath,
    [string]$Folder=(Join-Path ([IO.Path]::GetTempPath()) 'vm-use')
)
if ($LogPath) {
    $file=[IO.Path]::GetFullPath($LogPath)
    $mode=[IO.FileMode]::Create
} else {
    $leaf='{0}-{1:yyyyMMdd-HHmmss}-{2:N}.log' -f $Name,(Get-Date),[guid]::NewGuid()
    $file=Join-Path $Folder $leaf
    $mode=[IO.FileMode]::CreateNew
}
$null=[IO.Directory]::CreateDirectory((Split-Path -Parent $file))
[IO.File]::Open($file,$mode,[IO.FileAccess]::Write,[IO.FileShare]::Read).Dispose()
$file
