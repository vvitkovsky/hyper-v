# Record only explicit labels and observed checks. Never serialize desktop input or Values.
function New-VMUseEvidence([string]$Base,[datetime]$Start) {
    $basePath=[IO.Path]::GetFullPath($Base)
    foreach ($suffix in '.timeline.json','.report.md') {
        if (Test-Path -LiteralPath ($basePath+$suffix)) { throw "Evidence exists: $basePath$suffix" }
    }
    [pscustomobject]@{
        Base=$basePath; Start=$Start.ToUniversalTime()
        Events=[Collections.Generic.List[object]]::new()
    }
}

function Add-VMUseEvidence($Evidence,$Kind,$Expected,$Observed,$Result,$File) {
    if (!$Evidence) { return }
    $now=[datetime]::UtcNow
    $Evidence.Events.Add([pscustomobject][ordered]@{
        Utc=$now.ToString('o'); Seconds=[math]::Round(($now-$Evidence.Start).TotalSeconds,2)
        Kind=$Kind; Expected=$Expected; Observed=$Observed; Result=$Result
        Screenshot=$(if ($File) { [IO.Path]::GetFileName($File.FullName) })
    })
}

function Save-VMUseEvidence($Evidence,[bool]$Completed) {
    $timeline=[ordered]@{StartUtc=$Evidence.Start.ToString('o'); ActionsCompleted=$Completed; Events=$Evidence.Events.ToArray()}
    $report=@(
        '# Desktop evidence'
        ''
        "Actions completed: $Completed. REVIEW requires a person to check the screenshot."
        ''
        '| Seconds | Event | Expected | Observed | Result | Screenshot |'
        '|---:|---|---|---|---|---|'
        foreach ($entry in $Evidence.Events) {
            $link=if ($entry.Screenshot) { '[image]('+[uri]::EscapeDataString($entry.Screenshot)+')' } else { '' }
            $expected=[Net.WebUtility]::HtmlEncode($entry.Expected).Replace('|','&#124;')
            $observed=[Net.WebUtility]::HtmlEncode($entry.Observed).Replace('|','&#124;')
            "| $($entry.Seconds) | $($entry.Kind) | $expected | $observed | $($entry.Result) | $link |"
        }
    )
    $encoding=[Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllText($Evidence.Base+'.timeline.json',($timeline | ConvertTo-Json -Depth 5),$encoding)
    [IO.File]::WriteAllLines($Evidence.Base+'.report.md',[string[]]$report,$encoding)
    Write-Host "Evidence: $($Evidence.Base).report.md and .timeline.json"
}
