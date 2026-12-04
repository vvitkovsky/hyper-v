#Requires -Version 5.1
# Mirasys DVMS license files: base64( gzip( BinaryFormatter( UTF-16 XML string ) ) ),
# with an enveloped XML-DSig signature (C14N, RSA-SHA1, Reference URI="").
# Matches Mirasys/Common/Utils/License/CompressionExtensions.cs and
# Mirasys/Tools/DVMSLicense/LicenseEncoder/EncodeLicense.cs (SignAndPackLicense).
# BinaryFormatter and SignedXml need Windows PowerShell 5.1 (.NET Framework).
$script:DsigNamespace='http://www.w3.org/2000/09/xmldsig#'

function Get-DVMSLicenseKeys {
    # Reads the signing key pair from a branch of the legacy repository in Azure
    # DevOps, so no local checkout is needed and a stale or switched one does
    # not matter. Signs in with the Azure CLI account (az login); the token and
    # the keys are never written out.
    param(
        [string]$RepositoryUrl='https://mirasys.visualstudio.com/ADV/_git/legacy',
        [string]$Branch='main'
    )
    if ($RepositoryUrl -notmatch '^(https://.+)/([^/]+)/_git/([^/?#]+)/?$') { throw "Not an Azure DevOps repository URL (https://<organization>/<project>/_git/<repository>): $RepositoryUrl" }
    $items="$($Matches[1])/$($Matches[2])/_apis/git/repositories/$($Matches[3])/items"
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'The Azure CLI (az) is not installed; the license keys are read from Azure DevOps with its sign-in.' }
    # Windows PowerShell turns a native command's stderr into errors; az writes
    # warnings there, so they are collected instead of stopping the script.
    $ErrorActionPreference='Continue'
    $output=@(& az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv 2>&1)
    $azExit=$LASTEXITCODE
    $ErrorActionPreference='Stop'
    $token=@($output | Where-Object { $_ -is [string] -and $_.Trim() }) | Select-Object -Last 1
    if ($azExit -ne 0 -or -not $token) {
        $message=(@($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] }) -join ' ').Trim()
        throw "Azure CLI gave no Azure DevOps token (exit $azExit). Sign in with 'az login' as this Windows user and run again. $message"
    }
    [Net.ServicePointManager]::SecurityProtocol=[Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers=@{Authorization="Bearer $($token.Trim())";Accept='application/json'}
    $read={
        param($Path)
        $uri="${items}?path=$([uri]::EscapeDataString('/'+$Path))&versionDescriptor.versionType=branch&versionDescriptor.version=$([uri]::EscapeDataString($Branch))&includeContent=true&api-version=7.1"
        try { $item=Invoke-RestMethod -Uri $uri -Headers $headers -UseBasicParsing }
        catch { throw "Reading $Path from $RepositoryUrl (branch $Branch) failed: $($_.Exception.Message)" }
        if ($item -isnot [psobject] -or -not $item.content) { throw "Azure DevOps returned no content for $Path from $RepositoryUrl (branch $Branch); is the sign-in allowed to read that repository?" }
        $item
    }
    $public=& $read 'Mirasys/Tools/DVMSLicense/LicenseDecoder/PublicKey.xml'
    $private=& $read 'Mirasys/Tools/DVMSLicense/LicenseEncoder/PrivateKey.xml'
    [pscustomobject]@{
        PublicKey=[string]$public.content
        PrivateKey=[string]$private.content
        Source="$RepositoryUrl, branch $Branch at $(([string]$private.commitId).Substring(0,[Math]::Min(9,([string]$private.commitId).Length)))"
    }
}

function ConvertFrom-DVMSLicenseCode([string]$Code) {
    $compressed=[Convert]::FromBase64String($Code.Trim())
    $stream=New-Object IO.MemoryStream(,$compressed)
    $gzip=New-Object IO.Compression.GZipStream($stream,[IO.Compression.CompressionMode]::Decompress)
    $raw=New-Object IO.MemoryStream
    try { $gzip.CopyTo($raw) } finally { $gzip.Dispose() }
    $raw.Position=0
    $value=(New-Object Runtime.Serialization.Formatters.Binary.BinaryFormatter).Deserialize($raw)
    if ($value -isnot [string]) { throw "License payload is $($value.GetType().FullName), not a string." }
    $value
}

function ConvertTo-DVMSLicenseCode([string]$Xml) {
    $serialized=New-Object IO.MemoryStream
    (New-Object Runtime.Serialization.Formatters.Binary.BinaryFormatter).Serialize($serialized,$Xml)
    $output=New-Object IO.MemoryStream
    $gzip=New-Object IO.Compression.GZipStream($output,[IO.Compression.CompressionMode]::Compress,$true)
    $bytes=$serialized.ToArray()
    try { $gzip.Write($bytes,0,$bytes.Length) } finally { $gzip.Dispose() }
    [Convert]::ToBase64String($output.ToArray())
}

function Test-DVMSLicenseSignature([string]$Xml,[string]$PublicKey) {
    $document=New-Object Xml.XmlDocument
    $document.PreserveWhitespace=$false
    $document.LoadXml($Xml)
    $signature=$document.GetElementsByTagName('Signature',$script:DsigNamespace)
    if ($signature.Count -ne 1) { return $false }
    $rsa=New-Object Security.Cryptography.RSACryptoServiceProvider
    try {
        $rsa.FromXmlString($PublicKey)
        $signed=New-Object Security.Cryptography.Xml.SignedXml($document)
        $signed.LoadXml([Xml.XmlElement]$signature[0])
        $signed.CheckSignature($rsa)
    } finally { $rsa.Dispose() }
}

function Read-DVMSLicense {
    # Decodes and verifies a license file; returns its XML and a short summary.
    param([Parameter(Mandatory=$true)][string]$Path,[Parameter(Mandatory=$true)][string]$PublicKey)
    $xml=ConvertFrom-DVMSLicenseCode ([IO.File]::ReadAllText($Path))
    if (-not (Test-DVMSLicenseSignature $xml $PublicKey)) { throw "License signature is not valid: $Path" }
    $document=New-Object Xml.XmlDocument
    $document.LoadXml($xml)
    [pscustomobject]@{
        Xml=$xml
        Product=[string]$document.License.Product
        SerialNumber=[string]$document.License.SerialNumber
        Version=[string]$document.License.Version
        Macs=@($document.SelectNodes('/License/Protection[@Type="MAC"]') | ForEach-Object { $_.InnerText })
    }
}

function ConvertTo-LicenseMac([string]$MacAddress) {
    # Hyper-V reports 00155D66E30C; licenses use 00-15-5D-66-E3-0C.
    $hex=($MacAddress -replace '[-_:;,.~| ]','').ToUpperInvariant()
    if ($hex -notmatch '^[0-9A-F]{12}$' -or $hex -eq '000000000000') { throw "Not a usable MAC address: '$MacAddress'" }
    ($hex -split '(..)' | Where-Object { $_ }) -join '-'
}

function Set-DVMSLicenseMac {
    # Replaces the first MAC protection entry, re-signs exactly like
    # EncodeLicense.SignAndPackLicense, and verifies the packed result.
    param(
        [Parameter(Mandatory=$true)][string]$Xml,
        [Parameter(Mandatory=$true)][string]$MacAddress,
        [Parameter(Mandatory=$true)][string]$PrivateKey,
        [Parameter(Mandatory=$true)][string]$PublicKey
    )
    $mac=ConvertTo-LicenseMac $MacAddress
    $document=New-Object Xml.XmlDocument
    $document.LoadXml($Xml)
    $nodes=@($document.SelectNodes('/License/Protection[@Type="MAC"]'))
    if ($nodes.Count -eq 0) { throw 'The license has no MAC protection entry to replace.' }
    foreach ($old in @($document.GetElementsByTagName('Signature',$script:DsigNamespace))) { [void]$old.ParentNode.RemoveChild($old) }
    $nodes[0].InnerText=$mac
    $rsa=New-Object Security.Cryptography.RSACryptoServiceProvider
    try {
        $rsa.FromXmlString($PrivateKey)
        $signed=New-Object Security.Cryptography.Xml.SignedXml($document)
        $signed.SigningKey=$rsa
        $signed.SignedInfo.CanonicalizationMethod=[Security.Cryptography.Xml.SignedXml]::XmlDsigCanonicalizationUrl
        $reference=New-Object Security.Cryptography.Xml.Reference('')
        $reference.AddTransform((New-Object Security.Cryptography.Xml.XmlDsigEnvelopedSignatureTransform($false)))
        $signed.AddReference($reference)
        $signed.ComputeSignature()
        [void]$document.DocumentElement.AppendChild($signed.GetXml())
    } finally { $rsa.Dispose() }
    # Writing through a StringWriter keeps the original utf-16 XML declaration.
    $writer=New-Object IO.StringWriter
    $xmlWriter=[Xml.XmlWriter]::Create($writer)
    try { $document.WriteTo($xmlWriter); $xmlWriter.Flush() } finally { $xmlWriter.Dispose() }
    $code=ConvertTo-DVMSLicenseCode $writer.ToString()
    $check=ConvertFrom-DVMSLicenseCode $code
    if (-not (Test-DVMSLicenseSignature $check $PublicKey)) { throw 'The re-signed license did not verify against the public key.' }
    $checkDocument=New-Object Xml.XmlDocument
    $checkDocument.LoadXml($check)
    if ($checkDocument.SelectNodes('/License/Protection[@Type="MAC"]')[0].InnerText -ne $mac) { throw 'The re-signed license does not contain the new MAC address.' }
    [pscustomobject]@{Code=$code;Mac=$mac}
}
