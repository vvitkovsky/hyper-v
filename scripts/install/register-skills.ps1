# Links each vm-* skill of this checkout into ~\.claude\skills (Claude Code)
# and ~\.agents\skills (Codex), one directory junction per skill, so every
# session finds them whatever folder it starts in. -Remove takes the links
# away again. Needs no administrator; Windows PowerShell 5.1 or PowerShell 7.
# The skills call each other's scripts, so they are linked as a set.
[CmdletBinding()]
param([switch]$Remove)
$ErrorActionPreference = 'Stop'
# The checkout is two folders up; GetFullPath drops the '..' without
# resolving a junction. A link is this checkout's only if its text is
# exactly "$skills\<name>" (-eq ignores case, as Windows paths do).
$checkout = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
$skills = [IO.Path]::Combine($checkout, '.agents', 'skills')
$userHome = [Environment]::GetFolderPath('UserProfile')
$status = 0
function Test-Link($Entry) {
    return [bool]($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint)
}
function Test-Own($Entry) {
    return (Test-Link $Entry) -and
        [string]@($Entry.Target)[0] -eq [IO.Path]::Combine($skills, $Entry.Name)
}
foreach ($agent in '.claude', '.agents') {
    $folder = [IO.Path]::Combine($userHome, $agent, 'skills')
    $entry = Get-Item -LiteralPath $folder -Force -ErrorAction SilentlyContinue
    if ($entry -and (Test-Link $entry)) {
        Write-Output "skipped: $folder (it is a link itself)"
        $status = 1
        continue
    }
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    # Remove this checkout's links: all of them, or those of retired skills.
    foreach ($entry in Get-ChildItem -LiteralPath $folder -Force) {
        $skillFile = [IO.Path]::Combine($skills, $entry.Name, 'SKILL.md')
        if ((Test-Own $entry) -and ($Remove -or !(Test-Path -LiteralPath $skillFile -PathType Leaf))) {
            # The item's own Delete() removes the link, never its target.
            $entry.Delete()
            Write-Output "removed: $($entry.FullName)"
        }
    }
    if ($Remove) { continue }
    foreach ($skill in Get-ChildItem -LiteralPath $skills -Directory) {
        if (!(Test-Path -LiteralPath (Join-Path $skill.FullName 'SKILL.md') -PathType Leaf)) { continue }
        $link = Join-Path $folder $skill.Name
        $entry = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
        if (!$entry) {
            # A junction needs no admin rights or Developer Mode.
            New-Item -ItemType Junction -Path $link -Target ([IO.Path]::Combine($skills, $skill.Name)) | Out-Null
            Write-Output "created: $link"
        } elseif (Test-Own $entry) {
            Write-Output "present: $link"
        } else {
            Write-Output "kept: $link (not this checkout's link; rename or remove it to use this checkout's skill)"
            $status = 1
        }
    }
}
exit $status
