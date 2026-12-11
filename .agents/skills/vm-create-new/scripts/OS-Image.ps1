#Requires -Version 5.1
# Finding a Windows installation image for the OS the user named, and the
# answer file a new VM starts with. Needs vm-use\scripts\VM-Common.ps1.

function ConvertTo-VMOSTokens([string]$Text) {
    @(($Text.ToLowerInvariant() -replace '[^a-z0-9]+',' ').Trim() -split ' ' | Where-Object { $_ })
}

function Get-VMOSImageFiles {
    # Every ISO file in the "OS images" folder and up to three folders below it.
    $root=Get-VMSetting 'OS images'
    if (-not (Test-Path -LiteralPath $root)) { throw "The OS images folder is not reachable: $root (setting ""OS images"" in $(Get-VMSettingsPath))." }
    $root=$root.TrimEnd('\')
    foreach ($file in Get-ChildItem -LiteralPath $root -Filter *.iso -File -Recurse -Depth 3 -ErrorAction SilentlyContinue) {
        [pscustomobject]@{
            Path=$file.FullName
            Relative=$file.FullName.Substring($root.Length+1)
            Folder=$file.DirectoryName.Substring([Math]::Min($root.Length+1,$file.DirectoryName.Length))
            Name=$file.Name; Length=$file.Length; LastWriteTimeUtc=$file.LastWriteTimeUtc
        }
    }
}

function Select-VMOSImage {
    # The ISO for an OS named in words, for example 'Windows Server 2019' or
    # 'Windows 11 IoT LTSC'. Every word must occur in the file's folder or
    # name. Of several matches the one whose folder says least beyond the
    # request wins: 'Windows 11' picks the folder Windows_11, not
    # 'Windows 11 IoT Enterprise LTSC 2024'. A tie is an error that lists them.
    param([Parameter(Mandatory=$true)][string]$OS)
    $wanted=ConvertTo-VMOSTokens $OS
    if (-not $wanted.Count) { throw 'Name the operating system, for example "Windows Server 2022".' }
    $all=@(Get-VMOSImageFiles)
    $matching=@(foreach ($image in $all) {
        $tokens=ConvertTo-VMOSTokens $image.Relative
        if (@($wanted | Where-Object { $_ -notin $tokens }).Count) { continue }
        $extra=@(ConvertTo-VMOSTokens $image.Folder | Where-Object { $_ -notin $wanted }).Count
        $image | Add-Member -NotePropertyName Extra -NotePropertyValue $extra -PassThru
    })
    if (-not $matching.Count) { throw "No ISO under $(Get-VMSetting 'OS images') matches '$OS'. Run Find-OSImage.ps1 to see what is there." }
    $best=($matching | Measure-Object Extra -Minimum).Minimum
    $chosen=@($matching | Where-Object Extra -EQ $best)
    if ($chosen.Count -gt 1) { throw "Several ISO files match '$OS': $(($chosen | ForEach-Object Relative) -join '; '). Say more, or pass one of them as -Image." }
    $chosen[0]
}

function Select-VMOSEdition {
    # The edition (an image of install.wim) to install. With words, every word
    # must occur in the edition's name; without 'core' the Desktop Experience
    # variant of a server edition wins. Without words: the only edition, else
    # Standard with Desktop Experience on servers and Pro on client Windows.
    param([Parameter(Mandatory=$true)][object[]]$Editions,[string]$Edition)
    $names=($Editions | ForEach-Object ImageName) -join '; '
    if ($Edition) {
        $wanted=ConvertTo-VMOSTokens $Edition
        $core=$wanted -contains 'core'
        $wanted=@($wanted | Where-Object { $_ -ne 'core' })
        $matching=@($Editions | Where-Object {
            $tokens=ConvertTo-VMOSTokens $_.ImageName
            -not @($wanted | Where-Object { $_ -notin $tokens }).Count
        })
        $desktop=@($matching | Where-Object ImageName -Like '*Desktop Experience*')
        $plain=@($matching | Where-Object ImageName -NotLike '*Desktop Experience*')
        if ($desktop.Count -and $plain.Count) { $matching=if ($core) { $plain } else { $desktop } }
        if (-not $matching.Count) { throw "No edition matches '$Edition'. The image has: $names." }
        return @($matching | Sort-Object { $_.ImageName.Length })[0]
    }
    if ($Editions.Count -eq 1) { return $Editions[0] }
    foreach ($pattern in @('Standard \(Desktop Experience\)$','^Windows \d+ Pro$','Enterprise LTSC( \d+)?$','^Windows \d+ Enterprise$')) {
        $found=@($Editions | Where-Object ImageName -Match $pattern)
        if ($found.Count) { return $found[0] }
    }
    throw "Say which edition to install with -Edition. The image has: $names."
}

function Save-VMOSImage {
    # A host-local copy of the ISO: a file on a share is copied to the cache
    # once and reused while its size and date match.
    # -NoCopy returns the cached copy when it is current and the file itself
    # otherwise, for a look at the image that should not take a long copy.
    param([Parameter(Mandatory=$true)][string]$Path,[switch]$NoCopy)
    $source=Get-Item -LiteralPath $Path
    if (-not ([uri]$source.FullName).IsUnc) { return $source.FullName }
    $folder=Join-Path (Get-VMCacheFolder) 'iso'
    $target=Join-Path $folder $source.Name
    $cached=Get-Item -LiteralPath $target -ErrorAction SilentlyContinue
    if ($cached -and $cached.Length -eq $source.Length -and $cached.LastWriteTimeUtc -eq $source.LastWriteTimeUtc) {
        if (-not $NoCopy) { Write-Host "Using the cached image: $target" }
        return $target
    }
    if ($NoCopy) { return $source.FullName }
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $free=(New-Object IO.DriveInfo ([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($folder)))).AvailableFreeSpace
    if ($free -lt $source.Length+1GB) { throw ("The cache drive has {0:N1} GB free; the image needs {1:N1} GB: {2}" -f ($free/1GB),($source.Length/1GB),$folder) }
    Write-Host ("Copying {0} ({1:N1} GB) to {2}..." -f $source.Name,($source.Length/1GB),$folder)
    $partial="$target.partial"
    Copy-Item -LiteralPath $source.FullName -Destination $partial -Force
    (Get-Item -LiteralPath $partial).LastWriteTimeUtc=$source.LastWriteTimeUtc
    Move-Item -LiteralPath $partial -Destination $target -Force
    $target
}

function New-VMUnattendXml {
    # The answer file Windows reads on its first start from
    # C:\Windows\Panther\unattend.xml: computer name, no first-run questions
    # and the administrator account. Passwords are in the encoded form Windows
    # Setup defines for answer files; Windows removes them once applied, and
    # New-VM.ps1 deletes the file afterwards. SkipMachineOOBE is what gets past
    # the "enter the product key" page of an image without a key (seen with
    # the Windows Server 2019 ISO); the VM stays unactivated.
    param(
        [Parameter(Mandatory=$true)][string]$ComputerName,
        [Parameter(Mandatory=$true)][Management.Automation.PSCredential]$Credential,
        [Parameter(Mandatory=$true)][string]$Language,
        [Parameter(Mandatory=$true)][string]$TimeZone
    )
    $escape={ param($Text) [Security.SecurityElement]::Escape([string]$Text) }
    $encode={ param($Password,$Suffix) [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Password+$Suffix)) }
    $user=($Credential.UserName -split '\\')[-1]
    $password=$Credential.GetNetworkCredential().Password
    $attributes='processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"'
    $builtIn=$user -eq 'Administrator'
    $accounts=if ($builtIn) { '' } else { @"

        <LocalAccounts>
          <LocalAccount wcm:action="add">
            <Name>$(& $escape $user)</Name>
            <DisplayName>$(& $escape $user)</DisplayName>
            <Group>Administrators</Group>
            <Password><Value>$(& $encode $password 'Password')</Value><PlainText>false</PlainText></Password>
          </LocalAccount>
        </LocalAccounts>
"@ }
    # Client Windows ships with the built-in Administrator disabled.
    $enable=if ($builtIn) { @"

        <RunSynchronousCommand wcm:action="add"><Order>2</Order><Path>net user Administrator /active:yes</Path></RunSynchronousCommand>
"@ } else { '' }
    @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" $attributes>
      <ComputerName>$(& $escape $ComputerName)</ComputerName>
      <TimeZone>$(& $escape $TimeZone)</TimeZone>
    </component>
    <component name="Microsoft-Windows-Deployment" $attributes>
      <RunSynchronous>
        <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>$enable
      </RunSynchronous>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" $attributes>
      <InputLocale>$Language</InputLocale>
      <SystemLocale>$Language</SystemLocale>
      <UILanguage>$Language</UILanguage>
      <UserLocale>$Language</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" $attributes>
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideLocalAccountScreen>true</HideLocalAccountScreen>
        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <ProtectYourPC>3</ProtectYourPC>
        <SkipMachineOOBE>true</SkipMachineOOBE>
        <SkipUserOOBE>true</SkipUserOOBE>
      </OOBE>
      <UserAccounts>
        <AdministratorPassword><Value>$(& $encode $password 'AdministratorPassword')</Value><PlainText>false</PlainText></AdministratorPassword>$accounts
      </UserAccounts>
    </component>
  </settings>
</unattend>
"@
}
