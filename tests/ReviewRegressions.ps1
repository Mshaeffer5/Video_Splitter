param([string]$FFmpeg, [string]$FFProbe)
$ErrorActionPreference = 'Stop'
$app = Join-Path (Split-Path -Parent $PSScriptRoot) 'app'
foreach ($module in @('Engine','YouTube','Whisper','Moments')) { . (Join-Path $app ($module + '.ps1')) }
$tools = Get-FFTools $app
if (-not $FFmpeg) { $FFmpeg = $tools.FFmpeg }
if (-not $FFProbe) { $FFProbe = $tools.FFProbe }
if (-not $FFmpeg -or -not $FFProbe) { throw 'Supply -FFmpeg and -FFProbe or install the app video engine.' }

function Assert-True($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

# Load the real event-handler functions without opening the main window.
$ui = [Management.Automation.Language.Parser]::ParseFile((Join-Path $app 'VideoSplitter.ps1'), [ref]$null, [ref]$null)
foreach ($fn in @('Complete-Run','Save-MoResults','Start-MoCut','Get-MoCutVideos','Set-MomentEdge','Move-PipeNext')) {
    $node = $ui.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fn }, $true)
    . ([ScriptBlock]::Create($node.Extent.Text))
}
Add-Type -AssemblyName System.Windows.Forms
function Show-Finished { param($Lines,$Ok,$HeadOk,$HeadBad,$Tail,$HasFiles) $script:verified = $Ok }
function Show-Problem { param($Message) $script:lastProblem = $Message }
function Get-MoChecked { return $script:picks }
function Get-MoOutput { return 'video' }
function Set-MoBusy { param($Phase) $script:MoPhase = $Phase }
function Test-RoomOnDisk { return $true }
function Get-MoTranscript { return $script:testTranscript }
function Update-PlayerLabel {}
function Add-PipeLog {}
function Start-PipeMoments { $script:skipped = $true }
function Set-PipeStatus {}
function Set-TrSource { param($files) $script:TrFiles = $files }
function Start-TrRun { $script:started = $true; return $true }

$tmpRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$work = Join-Path $tmpRoot ('vsplit-tests-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
try {
    $src = Join-Path $work 'Test 50% [abcdefghijk].mp4'
    & $FFmpeg -v error -f lavfi -i 'color=white:size=720x576:rate=12' -f lavfi -i 'sine=frequency=440' -vf 'setsar=64/45' -t 4 -g 12 -c:v libx264 -c:a aac $src
    Assert-True ($LASTEXITCODE -eq 0) 'Could not generate input'
    $script:Info = Get-VideoInfo $FFProbe $src
    $script:Tools = @{ FFprobe=$FFProbe; FFmpeg=$FFmpeg }
    $script:WorkDir = $work
    $timer = [Diagnostics.Stopwatch]::new()
    $moTimer = $timer
    $form = New-Object PSObject
    $form | Add-Member ScriptMethod Refresh {}
    $status = @{}; $outBox = @{}; $cancel = @{}
    $destination = Join-Path $work 'Pieces'
    foreach ($count in @(3,2)) {
        $script:Job = New-SplitProcess $FFmpeg $script:Info $destination $count $work both
        $script:Job.Process.WaitForExit()
        Complete-Run
        Assert-True $script:verified "Split into $count pieces failed: $lastProblem"
        Assert-True (@(Get-ChildItem -LiteralPath $script:OutDir -Filter '*.m4a').Count -eq $count) 'Missing split audio'
        Remove-SplitJob $script:Job
    }
    $originalPiece = (Get-ChildItem -LiteralPath $destination -Filter '*part03.mp4').FullName
    $hash = (Get-FileHash -LiteralPath $originalPiece).Hash
    $bad = $script:Info.PSObject.Copy()
    $bad.Path = Join-Path $work 'missing.mp4'
    $script:Job = New-SplitProcess $FFmpeg $bad $destination 2 $work
    $failedStage = $script:Job.StagingDir
    $script:Job.Process.WaitForExit()
    Complete-Run
    Assert-True ((-not $script:verified) -and -not [IO.Directory]::Exists($failedStage)) 'Failed split was published or left staged'
    Assert-True ((Get-FileHash -LiteralPath $originalPiece).Hash -eq $hash) 'Failed rerun changed previous pieces'
    $interrupted = New-SplitProcess $FFmpeg $script:Info $destination 2 $work
    Stop-SplitJob $interrupted -CleanUp
    Assert-True (-not [IO.Directory]::Exists($interrupted.StagingDir) -and
        (Get-FileHash -LiteralPath $originalPiece).Hash -eq $hash) 'Cancelled split damaged a completed set'
    Write-Output 'PASS even splits, audio verification, reruns, failure and cancellation'

    $script:MoOutDir = Join-Path $work 'Moments'
    $script:MoInfo = $script:Info
    $script:MoWeightsUsed = @{}
    $script:MoSignalsUsed = @('search')
    $script:testTranscript = @{ Segments=@(@{Start=0.; End=1.; Text='opening'},@{Start=2.; End=3.; Text='ending'}); Source='test' }
    $script:picks = @(Search-TranscriptMoments -Transcript $script:testTranscript -Query opening -Info $script:Info)
    $moBar = @{}; $moStatus = @{}; $moList = @{Items=@()}
    foreach ($end in @(3,1)) {
        $script:MoPhase='idle'
        $script:picks[0].ClipEnd = $end
        Assert-True (Start-MoCut) 'Moment cut did not start'
        $cut = $script:MoClipJob
        $cut.Process.WaitForExit()
        Complete-Clip $cut $FFProbe
        Assert-True $cut.Results[0].Ok 'Moment failed verification'
        Save-MoResults $cut
        Assert-True ([IO.File]::Exists((Join-Path $cut.OutDir 'best moments.csv'))) "Missing report in $($cut.OutDir): $($cut.Failures)"
        if ($end -eq 3) { $first = $script:picks[0].SavedPath; $firstHash = (Get-FileHash -LiteralPath $first).Hash }
    }
    Assert-True ($first -ne $script:picks[0].SavedPath -and (Get-FileHash -LiteralPath $first).Hash -eq $firstHash) 'Moment overwritten'
    $script:MoPhase='idle'
    $staleMoment = $script:picks[0].PSObject.Copy()
    $script:MoMoments = $script:picks
    $script:MoInfo = @{Duration=20.; Path=$src}
    $script:MoMoments[0].ClipEnd = 10.
    Set-MomentEdge -Moment $staleMoment -Edge start -At 4
    Assert-True ($script:MoMoments[0].ClipStart -eq 0) 'A stale player edited the current list'
    Set-MomentEdge -Moment $script:picks[0] -Edge start -At 2
    Assert-True ($script:picks[0].ClipStart -eq 2 -and $script:picks[0].Text.Count -eq 1 -and $script:picks[0].Text[0] -like '*ending') 'Incorrect trimmed excerpt'
    Write-Output 'PASS highlight versions, reports and player edits'

    $vertical = @{}
    foreach ($style in @('crop','bars','blur')) {
        $vertical[$style] = New-VerticalJob -FFmpeg $FFmpeg -FFProbe $FFProbe -Inputs $src -End 0.5 -Style $style -WorkDir $work
        [void](Start-NextVertical $vertical[$style])
    }
    $names = foreach ($style in @('crop','bars','blur')) {
        $job = $vertical[$style]
        $job.Process.WaitForExit()
        Complete-Vertical $job
        Assert-True $job.Items[0].Ok "Vertical $style failed: $($job.Items[0].Error)"
        $job.Items[0].Out
    }
    Assert-True (@($names | Select-Object -Unique).Count -eq 3) 'Vertical jobs overwrote each other'
    $raw = Join-Path $work 'bars.gray'
    & $FFmpeg -v error -i $vertical['bars'].Items[0].Out -frames:v 1 -pix_fmt gray -f rawvideo $raw
    Assert-True ($LASTEXITCODE -eq 0) 'Could not decode exported frame'
    $pixels = [IO.File]::ReadAllBytes($raw)
    $whiteRows = @(0..1919 | Where-Object { $pixels[$_ * 1080 + 540] -gt 128 }).Count
    Assert-True ([math]::Abs($whiteRows - 608) -le 2) "Distorted picture, height $whiteRows"
    $oldVideo = $names[0]
    $oldHash = (Get-FileHash -LiteralPath $oldVideo).Hash
    $interrupted = New-VerticalJob -FFmpeg $FFmpeg -FFProbe $FFProbe -Inputs $src -End 0.5 -WorkDir $work
    [void](Start-NextVertical $interrupted)
    Stop-VerticalJob $interrupted
    Assert-True (-not [IO.File]::Exists($interrupted.Items[0].Pending) -and
        (Get-FileHash -LiteralPath $oldVideo).Hash -eq $oldHash) 'Vertical cancellation damaged a completed export'
    Write-Output 'PASS concurrent vertical exports, cancellation, all styles and anamorphic framing'

    $other = [IO.Path]::ChangeExtension($src, '.mov')
    [IO.File]::Copy($src, $other)
    $segments = @([pscustomobject]@{Start=0.; End=1.; Text='first'})
    $a = Write-TranscriptFiles $segments $src
    $segments[0].Text = 'second'
    $b = Write-TranscriptFiles $segments $other
    Assert-True ($a.Json -ne $b.Json -and (Read-Transcript $src).Segments[0].Text -eq 'first') 'Transcript collision'
    [IO.File]::WriteAllText($b.Srt, 'damaged')
    Assert-True ($null -eq (Read-SavedTranscript $other -RequireOutputs)) 'Damaged subtitle file accepted'
    [IO.File]::AppendAllText($other, 'changed')
    Assert-True ($null -eq (Read-SavedTranscript $other)) 'Transcript reused after input replacement'
    $legacy = Get-TranscriptPaths ([IO.Path]::ChangeExtension($src, $null).TrimEnd('.'))
    foreach ($ext in @('Json','Srt','Txt')) { [IO.File]::Move($a.$ext,$legacy.$ext) }
    # Re-create the actual legacy schema, which predates media fingerprints.
    $legacyJson = @{media=[IO.Path]::GetFileName($src);source='test';segments=@(@{text='first';start=0;end=1})} | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText($legacy.Json, $legacyJson)
    Assert-True ((Read-SavedTranscript $src -RequireOutputs).Segments[0].Text -eq 'first') 'Legacy transcript lost'
    foreach ($ext in @('Json','Srt','Txt')) { [IO.File]::Delete($b.$ext) }
    Assert-True ($null -eq (Read-SavedTranscript $other)) 'Reused another media file legacy transcript'
    $script:Pipe = @{Files=@($src);Index=-1;DoTr=$true;Stage='';Model='balanced'}
    $main=@{}; $script:started=$false; $script:skipped=$false
    Move-PipeNext
    Assert-True ($script:skipped -and -not $script:started) 'Valid transcript was ignored'
    [IO.File]::WriteAllText($legacy.Json,'{')
    $script:Pipe.Index=-1; $script:skipped=$false
    Move-PipeNext
    Assert-True ($script:started -and -not $script:skipped) 'Batch accepted an incomplete transcript'
    $vtt=[IO.Path]::ChangeExtension($src,'.en.vtt')
    @('WEBVTT','','00:00:01.000 --> 00:00:04.000','hello','','00:00:03.000 --> 00:00:05.000','hello','again','','00:01:01.000 --> 00:01:03.000','hello','','00:03:21.000 --> 00:03:23.000','hello','') | Set-Content -LiteralPath $vtt
    $captions=ConvertFrom-Vtt $vtt
    Assert-True (($captions.Text -join '|') -eq 'hello|again|hello|hello') 'Caption repetition or rolling cue lost'
    @('WEBVTT','','00:00:00.000 --> 00:00:02.000',' ','first','','00:00:02.000 --> 00:00:02.010','first',' ','','00:00:02.010 --> 00:00:04.000','first','second','','00:01:00.000 --> 00:01:01.000','hello','','00:01:01.000 --> 00:01:02.000','hello') | Set-Content -LiteralPath $vtt
    Assert-True (((ConvertFrom-Vtt $vtt).Text -join '|') -eq 'first|second|hello|hello') 'Adjacent rolling captions or adjacent utterances lost'
    Write-Output 'PASS transcript identity, legacy files, batch validation and caption timing'

    $url = 'https://youtu.be/abcdefghijk'
    $record = @{FinalPath=''}
    Update-YtDlpState $record ('VS-FINAL:' + $src)
    Assert-True ((Find-DownloadedVideo $work $url $record.FinalPath) -eq $src) 'Reported download lost'
    Assert-True ($null -eq (Find-DownloadedVideo $work 'https://youtu.be/ABCDEFGHIJK' $src)) 'Wrong video selected by name'
    Assert-True ($null -eq (Find-DownloadedVideo $work 'https://example.org/unknown')) 'Unrelated file selected by time'
    Assert-True ((Find-DownloadedVideo $work 'https://example.org/unknown' $src) -eq $src) 'Reported unknown-ID download lost'
    $digest=(Get-FileHash -LiteralPath $src).Hash
    Test-Sha256 $src $digest 'test'
    foreach ($invalid in @('', 'bad', ('0' * 64))) {
        $rejected=$false
        try { Test-Sha256 $src $invalid 'test' } catch { $rejected=$true }
        Assert-True $rejected 'Unverified file accepted'
    }
    $download = Join-Path $work 'download.bin'
    $localSource = [uri]::new($src).AbsoluteUri
    # Exercise both first install and replacement on Windows PowerShell 5.1.
    [void](Save-WebFile -Url $localSource -Target $download -Sha256 $digest)
    [void](Save-WebFile -Url $localSource -Target $download -Sha256 $digest)
    foreach ($untrusted in @('', ('0' * 64))) {
        $rejected = $false
        try { [void](Save-WebFile -Url $localSource -Target $download -Sha256 $untrusted) } catch { $rejected = $true }
        Assert-True ($rejected -and (Get-FileHash -LiteralPath $download).Hash -eq $digest) 'Unverified update replaced installed file'
    }
    Write-Output 'PASS download identity and checksum verification'
} finally {
    $actual=[IO.Path]::GetFullPath($work)
    if ([IO.Path]::GetDirectoryName($actual).TrimEnd('\') -eq $tmpRoot.TrimEnd('\') -and
        [IO.Path]::GetFileName($actual) -match '^vsplit-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $actual -Recurse -Force
    }
}
