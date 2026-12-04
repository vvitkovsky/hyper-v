#Requires -Version 5.1
# The setups of a DVMS v10 build: one WiX bundle per product, which the nightly
# build publishes to <BuildRoot>\<product folder>\<branch>\. The Main Server and
# Recorder setups take their MSIs and third-party installers from folders next
# to the exe (Redists, Services, MS SQL, ...); the others are one file each.
# The list is in installation order. Product is the name the bundle registers
# under in Installed apps.
$script:DVMSSetups=@(
    [pscustomobject]@{Name='Main Server';Folder='VmsMainServer';File='VmsMainServerSetup.exe';Product='Mirasys VMS Main Server';Log='MainServer'}
    [pscustomobject]@{Name='Recorder';Folder='VmsRecorder';File='VmsRecorderSetup.exe';Product='Mirasys VMS Recorder';Log='Recorder'}
    [pscustomobject]@{Name='System Manager';Folder='VmsSystemManager';File='VmsSystemManagerSetup.exe';Product='Mirasys VMS System Manager';Log='SystemManager'}
    [pscustomobject]@{Name='Spotter Desktop';Folder='VmsSpotter';File='VmsSpotterSetup.exe';Product='Mirasys VMS Spotter Desktop';Log='Spotter'}
)
# Earlier builds of a branch, kept by the build share next to the current one.
$script:DVMSSetupRotation='build-rotation'

function Get-DVMSSetupVersions([string]$BuildRoot) {
    # Branches that have every setup, newest last change first.
    if (-not (Test-Path -LiteralPath $BuildRoot)) { throw "Build share is not reachable: $BuildRoot" }
    $first=$script:DVMSSetups[0]
    $root=Join-Path $BuildRoot $first.Folder
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "Main Server builds not found: $root" }
    foreach ($folder in Get-ChildItem -LiteralPath $root -Directory -ErrorAction Stop) {
        $files=@(foreach ($setup in $script:DVMSSetups) {
            Get-Item -LiteralPath (Join-Path (Join-Path (Join-Path $BuildRoot $setup.Folder) $folder.Name) $setup.File) -ErrorAction SilentlyContinue
        })
        if ($files.Count -eq $script:DVMSSetups.Count) {
            [pscustomobject]@{Version=$folder.Name;Updated=($files | Measure-Object LastWriteTime -Maximum).Maximum}
        }
    }
}

function Get-DVMSSetups {
    # Every setup of the version with the files it needs, each with the path it
    # gets on the install media disk: <product folder>\<path in the branch folder>.
    param([Parameter(Mandatory=$true)][string]$BuildRoot,[Parameter(Mandatory=$true)][string]$Version)
    foreach ($setup in $script:DVMSSetups) {
        $folder=Join-Path (Join-Path $BuildRoot $setup.Folder) $Version
        $exe=Get-Item -LiteralPath (Join-Path $folder $setup.File) -ErrorAction SilentlyContinue
        if (-not $exe) { throw "$($setup.Name) setup not found: $(Join-Path $folder $setup.File). A build may still be publishing." }
        $files=@(Get-ChildItem -LiteralPath $folder -File -Recurse -ErrorAction Stop | ForEach-Object {
            $relative=$_.FullName.Substring($folder.Length).TrimStart('\')
            if ($relative -notlike "$script:DVMSSetupRotation\*") {
                [pscustomobject]@{File=$_;Target=Join-Path $setup.Folder $relative}
            }
        })
        [pscustomobject]@{
            Name=$setup.Name;Folder=$folder;File=$setup.File;Product=$setup.Product;Log=$setup.Log
            Setup=$exe;MediaPath=Join-Path $setup.Folder $setup.File
            Files=$files;Bytes=[long]($files | ForEach-Object { $_.File.Length } | Measure-Object -Sum).Sum
        }
    }
}

function ConvertTo-DVMSMirrorPath([string]$UncPath,[string]$Root) {
    # \\server\share\path -> <Root>\server\share\path
    Join-Path $Root $UncPath.Substring(2)
}

function Test-DVMSSetupFileCached([IO.FileInfo]$Source,[string]$CacheRoot) {
    $cached=Get-Item -LiteralPath (ConvertTo-DVMSMirrorPath $Source.FullName $CacheRoot) -ErrorAction SilentlyContinue
    [bool]($cached -and $cached.Length -eq $Source.Length -and $cached.LastWriteTimeUtc -eq $Source.LastWriteTimeUtc)
}

function Save-DVMSSetupFile {
    # Mirrors one share file into the host cache; unchanged files are reused.
    param([Parameter(Mandatory=$true)][IO.FileInfo]$Source,[Parameter(Mandatory=$true)][string]$CacheRoot)
    $target=ConvertTo-DVMSMirrorPath $Source.FullName $CacheRoot
    if (Test-DVMSSetupFileCached $Source $CacheRoot) { return $target }
    New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
    Write-Host ("  copying {0} ({1:N0} MB)..." -f $Source.FullName,($Source.Length/1MB))
    $partial="$target.partial"
    Copy-Item -LiteralPath $Source.FullName -Destination $partial -Force
    (Get-Item -LiteralPath $partial).LastWriteTimeUtc=$Source.LastWriteTimeUtc
    Move-Item -LiteralPath $partial -Destination $target -Force
    $target
}

function Remove-DVMSStaleSetupFiles {
    # Removes cached files of the setup's branch folder that the current build
    # no longer has, so replaced payloads do not pile up.
    param([Parameter(Mandatory=$true)]$Setup,[Parameter(Mandatory=$true)][string]$CacheRoot)
    $folder=ConvertTo-DVMSMirrorPath $Setup.Folder $CacheRoot
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { return }
    $keep=@{}
    foreach ($file in $Setup.Files) { $keep[(ConvertTo-DVMSMirrorPath $file.File.FullName $CacheRoot)]=$true }
    Get-ChildItem -LiteralPath $folder -File -Recurse | Where-Object { -not $keep.ContainsKey($_.FullName) } | Remove-Item -Force
}

function Get-DVMSSetupCommand([string]$GuestPath,[string]$LogPath,[string]$Arguments) {
    # Silent install in the VM. Burn writes the bundle log to LogPath and each
    # package's log beside it (<name>_<number>_<package>.log).
    $line="/quiet /norestart /log `"$LogPath`""
    if ($Arguments) { $line+=" $Arguments" }
    [pscustomobject]@{FilePath=$GuestPath;Arguments=$line}
}
