# ============================================================================
#  Moments.ps1 - finding a video's best moments from signals alone. No AI,
#  no UI. The heavy number crunching is C# in Moments.cs (compiled on first
#  use); this file gathers the signals, weighs them and writes the reports.
#
#  Signals, each scored per half second and turned into a z-score:
#    Hype          the voice getting louder than the last few minutes, and
#                  brighter / more agitated (spectral centroid and flux)
#    Laughter      a 4-7 Hz rhythm in the loudness ("ha-ha-ha"). Heuristic.
#    Chat          chat replay: activity, laughing, hype, "clip it"
#    Most-replayed YouTube's most-replayed graph, plus timestamps people
#                  wrote in the top comments (weighted by likes)
#    Transcript    laughter tags, exclamations, shouting, sudden fast talk
#
#  Two rules work on top of the signals:
#    - the laugh rhythm only counts where the transcript has few words, so
#      fast talking ("yep, yep, yep") isn't mistaken for laughing
#    - menus, the lobby and loading screens (a picture that hardly changes
#      for 24 s or more) are scored down. A grey death screen never counts
#      as a menu - it can be good content.
#
#  The picture is read in the same ffmpeg pass as the sound, one keyframe
#  every few seconds, so it costs almost nothing extra.
#
#  Written for Windows PowerShell 5.1.
# ============================================================================

$script:MomentsReady = $false
$script:MomentBin = 0.5
$script:ClipMinSec = 30.0        # every cut clip, padding included, is at least
$script:ClipMaxSec = 120.0       # this long and at most this long
$script:ChatDelay = 7.0          # chat types this many seconds after the moment

# Sub-signals: which slider each belongs to, its share within that slider,
# and the words used for it in the "why" column.
$script:MomentSubs = @(
    [PSCustomObject]@{ Key = 'loud';     Group = 'hype';       Share = 0.6;  Label = 'Voice spike';       Why = 'voice spike' }
    [PSCustomObject]@{ Key = 'bright';   Group = 'hype';       Share = 0.4;  Label = 'Excited tone';      Why = 'excited tone' }
    [PSCustomObject]@{ Key = 'laugh';    Group = 'laughter';   Share = 1.0;  Label = 'Laugh rhythm';      Why = 'laugh-like rhythm (heuristic)' }
    [PSCustomObject]@{ Key = 'chatmsgs'; Group = 'chat';       Share = 0.25; Label = 'Chat busy';         Why = 'busy chat' }
    [PSCustomObject]@{ Key = 'chatlol';  Group = 'chat';       Share = 0.35; Label = 'Chat laughing';     Why = 'chat laughing' }
    [PSCustomObject]@{ Key = 'chathype'; Group = 'chat';       Share = 0.25; Label = 'Chat hype';         Why = 'chat hype' }
    [PSCustomObject]@{ Key = 'chatclip'; Group = 'chat';       Share = 0.15; Label = 'Chat says clip';    Why = 'chat says "clip it"' }
    [PSCustomObject]@{ Key = 'replay';   Group = 'replay';     Share = 0.75; Label = 'Most replayed';     Why = 'most-replayed' }
    [PSCustomObject]@{ Key = 'comments'; Group = 'replay';     Share = 0.25; Label = 'Comment mentions';  Why = 'mentioned in comments' }
    [PSCustomObject]@{ Key = 'trlaugh';  Group = 'transcript'; Share = 0.4;  Label = 'Said: laughter';    Why = 'laughter in transcript' }
    [PSCustomObject]@{ Key = 'trexcl';   Group = 'transcript'; Share = 0.4;  Label = 'Said: exclamations'; Why = 'exclamations in transcript' }
    [PSCustomObject]@{ Key = 'trfast';   Group = 'transcript'; Share = 0.2;  Label = 'Fast talking';      Why = 'sudden fast talking' }
)

$script:MenuFactor = 0.15        # menus / lobby / loading screens score x this

function Initialize-MomentsEngine {
    param([Parameter(Mandatory = $true)][string]$AppRoot)
    if ($script:MomentsReady -or ('VsScore' -as [type])) { $script:MomentsReady = $true; return }
    $src = Join-Path $AppRoot 'Moments.cs'
    if (-not (Test-Path -LiteralPath $src)) { throw "Moments.cs is missing from the app folder." }
    Add-Type -TypeDefinition ([System.IO.File]::ReadAllText($src)) -Language CSharp -ErrorAction Stop
    $script:MomentsReady = $true
}

function Get-SidecarPath {
    <#  A data file saved beside the video by the Download tab.  #>
    param([Parameter(Mandatory = $true)]$Info, [Parameter(Mandatory = $true)][string]$Suffix)
    return (Join-Path (Split-Path -Parent $Info.Path) ($Info.Stem + $Suffix))
}

function Get-MomentSources {
    <#  What data this video has. Reads the .info.json for the most-replayed
        graph and comment timestamps (small, quick).  #>
    param([Parameter(Mandatory = $true)]$Info)
    $chat = Get-SidecarPath $Info '.live_chat.json'
    $infoJson = Get-SidecarPath $Info '.info.json'
    $heat = @()
    $mentions = @()
    $channel = ''
    if (Test-Path -LiteralPath $infoJson -PathType Leaf) {
        try {
            $data = Read-JsonFile $infoJson
            $channel = [string](Get-D $data 'channel' '')
            if (-not $channel) { $channel = [string](Get-D $data 'uploader' '') }
            foreach ($h in @(Get-D $data 'heatmap' @())) {
                $heat += [PSCustomObject]@{
                    Start = [double](Get-D $h 'start_time' 0)
                    End   = [double](Get-D $h 'end_time' 0)
                    Value = [double](Get-D $h 'value' 0) }
            }
            $timeRx = New-Object regex '(?<![\d:])(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?![\d:])'
            foreach ($c in @(Get-D $data 'comments' @())) {
                $text = [string](Get-D $c 'text' '')
                if (-not $text) { continue }
                $likes = 0
                try { $likes = [int](Get-D $c 'like_count' 0) } catch { $likes = 0 }
                foreach ($t in $timeRx.Matches($text)) {
                    $hh = 0
                    if ($t.Groups[1].Success) { $hh = [int]$t.Groups[1].Value }
                    $mm = [int]$t.Groups[2].Value
                    $ss = [int]$t.Groups[3].Value
                    if ($ss -ge 60 -or ($t.Groups[1].Success -and $mm -ge 60)) { continue }
                    $sec = $hh * 3600 + $mm * 60 + $ss
                    if ($sec -gt $Info.Duration) { continue }
                    $mentions += [PSCustomObject]@{ Time = [double]$sec; Likes = $likes }
                }
            }
        } catch { }
    }
    return [PSCustomObject]@{
        ChatPath   = $chat
        HasChat    = (Test-Path -LiteralPath $chat -PathType Leaf)
        Heatmap    = $heat
        Mentions   = $mentions
        HasReplay  = ($heat.Count -gt 0 -or $mentions.Count -gt 0)
        HasAudio   = [bool]$Info.HasAudio
        HasVideo   = ($Info.Width -gt 0)
        HasTranscript = (Test-HasTranscript $Info.Path)
        # Whose stream it is, for ratings and tuned weights.
        Channel    = $(if ($channel) { $channel } else { 'Any streamer' })
    }
}

function Start-SignalJob {
    <#  Starts reading the sound and chat in the background. Poll the returned
        object's State (1 running, 2 done, 3 failed, 4 cancelled), Percent
        and Status.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFmpeg,
        [Parameter(Mandatory = $true)]$Info,
        [Parameter(Mandatory = $true)]$Sources,
        [Parameter(Mandatory = $true)][string]$WorkDir
    )
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    # One ffmpeg pass: the sound goes to stdout as 8 kHz mono, and every
    # keyframe of the picture (-skip_frame nokey: no other frame is even
    # decoded) is shrunk and measured by signalstats into a small text file.
    $video = $Sources.HasVideo
    $stats = ''
    $argList = @('-hide_banner', '-nostdin', '-v', 'error')
    if ($video) { $argList += @('-skip_frame', 'nokey') }
    $argList += @('-i', $Info.Path)
    if ($Info.HasAudio) { $argList += @('-map', '0:a:0', '-ac', '1', '-ar', '8000', '-f', 's16le', 'pipe:1') }
    if ($video) {
        $stats = 'vs_stats_' + [Guid]::NewGuid().ToString('N') + '.txt'
        $argList += @('-map', '0:v:0', '-an', '-vf', ('scale=160:90,signalstats,metadata=mode=print:file=' + $stats),
            '-f', 'null', '-')
    }
    $ffArgs = ''
    if ($Info.HasAudio -or $video) { $ffArgs = ConvertTo-ArgString $argList }
    $chat = ''
    if ($Sources.HasChat) { $chat = $Sources.ChatPath }
    $job = New-Object VsSignalJob
    $job.BinSec = $script:MomentBin
    $job.Start($FFmpeg, $ffArgs, [bool]$Info.HasAudio, $WorkDir, $stats, $Info.Duration, $chat, $script:ChatDelay)
    return $job
}

function Get-TranscriptSignals {
    <#  Turns transcript segments into three per-bin arrays.  #>
    param($Segments, [int]$Bins)
    $bin = $script:MomentBin
    $lol = New-Object double[] $Bins
    $exc = New-Object double[] $Bins
    $wps = New-Object double[] $Bins
    $laughRx = New-Object regex ('(?i)\[(?:laugh|laughs|laughter|laughing)[^\]]*\]|\((?:laugh|laughs|laughter|laughing)[^\)]*\)|' +
        '(?<![a-z])(?:ha){2,}h?(?![a-z])|(?<![a-z])(?:lol|lmao|haha\w*)(?![a-z])')
    $excRx = New-Object regex ("(?i)(?<![a-z])(?:let'?s+ go+|no way|oh my god|oh my gosh|omg|what+|bro+|holy|" +
        "wtf|dude|yo+|oh no|are you serious|no no+|yes+|insane|crazy)(?![a-z])")
    $capsRx = New-Object regex '(?<![A-Za-z])[A-Z]{3,}(?![A-Za-z])'
    foreach ($s in $Segments) {
        $text = [string]$s.Text
        $a = [double]$s.Start
        $b = [double]$s.End
        if ($b -le $a) { $b = $a + 1.0 }
        $n1 = $laughRx.Matches($text).Count
        $n2 = $excRx.Matches($text).Count + $capsRx.Matches($text).Count + ($text.Split('!').Count - 1)
        if ($n1 -gt 0) { [VsScore]::FillAdd($lol, $a, $b, [double]$n1, $bin) }
        if ($n2 -gt 0) { [VsScore]::FillAdd($exc, $a, $b, [double]$n2, $bin) }
        $words = @($text.Split(@(' '), [StringSplitOptions]::RemoveEmptyEntries)).Count
        [VsScore]::FillMax($wps, $a, $b, ($words / [Math]::Max(0.5, $b - $a)), $bin)
    }
    return [PSCustomObject]@{ Laugh = $lol; Excl = $exc; Fast = $wps }
}

function Get-MomentSignals {
    <#  Every sub-signal as a z-score array, keyed by sub-signal name. Only
        the ones this video has.  #>
    param(
        [Parameter(Mandatory = $true)]$Job,          # a finished VsSignalJob
        [Parameter(Mandatory = $true)]$Info,
        [Parameter(Mandatory = $true)]$Sources,
        $Transcript = $null
    )
    $bin = $script:MomentBin
    $n = $Job.Bins
    $twoMin = [int](120 / $bin)
    $fiveMin = [int](300 / $bin)
    $z = @{}

    $tr = $null
    if ($Transcript -and $Transcript.Segments.Count -gt 0) {
        $tr = Get-TranscriptSignals -Segments $Transcript.Segments -Bins $n
    }

    if ($Job.HasAudio) {
        $z['loud'] = [VsScore]::RobustZ([VsScore]::RelativeToLocal([VsScore]::Smooth($Job.LoudDb, 2), $twoMin))
        $c = [VsScore]::RobustZ([VsScore]::RelativeToLocal([VsScore]::Smooth($Job.Centroid, 2), $twoMin))
        $f = [VsScore]::RobustZ([VsScore]::RelativeToLocal([VsScore]::Smooth($Job.Flux, 2), $twoMin))
        $bright = New-Object double[] $n
        [VsScore]::Add($bright, $c, 0.5)
        [VsScore]::Add($bright, $f, 0.5)
        $z['bright'] = $bright
        $lm = [VsScore]::Smooth($Job.LaughMod, 2)
        if ($tr) {
            # Laughing comes out as few or no words; "yep, yep, yep" is words.
            # Under 1 word a second the rhythm counts fully, over 2.5 it
            # counts a fifth.
            $lm = [VsScore]::WordGate($lm, [VsScore]::Smooth($tr.Fast, 2), 1.0, 2.5, 0.2)
        }
        $z['laugh'] = [VsScore]::RobustZ($lm)
    }
    if ($Job.HasChat) {
        # Chat is bursty: smooth over ~10 s, compare with the last few minutes.
        $z['chatmsgs'] = [VsScore]::RobustZ([VsScore]::RelativeToLocal([VsScore]::Smooth($Job.ChatMsgs, 10), $fiveMin))
        $z['chatlol']  = [VsScore]::RobustZ([VsScore]::RelativeToLocal([VsScore]::Smooth($Job.ChatLaugh, 10), $fiveMin))
        $z['chathype'] = [VsScore]::RobustZ([VsScore]::RelativeToLocal([VsScore]::Smooth($Job.ChatHype, 10), $fiveMin))
        $z['chatclip'] = [VsScore]::RobustZ([VsScore]::Smooth($Job.ChatClip, 10))
    }
    if ($Sources.Heatmap.Count -gt 0) {
        $heat = New-Object double[] $n
        foreach ($h in $Sources.Heatmap) { [VsScore]::FillMax($heat, $h.Start, $h.End, $h.Value, $bin) }
        $z['replay'] = [VsScore]::RobustZ($heat)
    }
    if ($Sources.Mentions.Count -gt 0) {
        # People round the time they write down, so spread each over +/-10 s.
        $men = New-Object double[] $n
        foreach ($m in $Sources.Mentions) {
            [VsScore]::FillAdd($men, $m.Time - 10, $m.Time + 10, (1.0 + [Math]::Log(1.0 + [Math]::Max(0, $m.Likes))), $bin)
        }
        $z['comments'] = [VsScore]::RobustZ($men)
    }
    if ($tr) {
        $z['trlaugh'] = [VsScore]::RobustZ([VsScore]::Smooth($tr.Laugh, 4))
        $z['trexcl']  = [VsScore]::RobustZ([VsScore]::Smooth($tr.Excl, 4))
        $z['trfast']  = [VsScore]::RobustZ([VsScore]::RelativeToLocal([VsScore]::Smooth($tr.Fast, 4), $twoMin))
    }
    return $z
}

function Get-CombinedScore {
    <#  Weighted sum of the clamped z-scores. $Weights is a hashtable of the
        five slider values (0-100) keyed hype / laughter / chat / replay /
        transcript. Returns @{ Score; Factor } where Factor[sub] is each
        sub-signal's effective weight.  #>
    param([Parameter(Mandatory = $true)][hashtable]$Z, [Parameter(Mandatory = $true)][hashtable]$Weights, [int]$Bins,
          $MenuMask = $null)
    $groupShare = @{}
    foreach ($s in $script:MomentSubs) {
        if (-not $Z.ContainsKey($s.Key)) { continue }
        $groupShare[$s.Group] = $s.Share + [double]$groupShare[$s.Group]
    }
    $wTotal = 0.0
    foreach ($g in $groupShare.Keys) { $wTotal += [double]$Weights[$g] }
    $acc = New-Object double[] $Bins
    $factor = @{}
    if ($wTotal -le 0) { return [PSCustomObject]@{ Score = $acc; Factor = $factor } }
    foreach ($s in $script:MomentSubs) {
        if (-not $Z.ContainsKey($s.Key)) { continue }
        $w = ([double]$Weights[$s.Group] / $wTotal) * ($s.Share / $groupShare[$s.Group])
        $factor[$s.Key] = $w
        if ($w -gt 0) { [VsScore]::AddScaled($acc, $Z[$s.Key], $w) }
    }
    $score = [VsScore]::Smooth($acc, 2)
    if ($MenuMask) { [VsScore]::ApplyMask($score, $MenuMask, $script:MenuFactor) }
    return [PSCustomObject]@{ Score = $score; Factor = $factor }
}

function Format-MomentStamp {
    <#  3825 -> 1h03m45s, for filenames.  #>
    param([double]$Seconds)
    $t = [TimeSpan]::FromSeconds([Math]::Floor([Math]::Max(0, $Seconds)))
    return ('{0}h{1:00}m{2:00}s' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds)
}

function Get-ClipRange {
    <#  The stretch to cut for one moment: padded by Before / After, then
        held between ClipMinSec and ClipMaxSec. Short clips grow (and long
        ones shrink) on both sides in the same before:after proportion, and
        never past either end of the video.  #>
    param([double]$Start, [double]$End, [double]$Before, [double]$After, [double]$Duration)
    $len = ($End - $Start) + $Before + $After
    $target = [Math]::Min($script:ClipMaxSec, [Math]::Max($script:ClipMinSec, $len))
    $target = [Math]::Min($target, $Duration)
    $pad = $Before + $After
    $share = 2.0 / 3.0
    if ($pad -gt 0) { $share = $Before / $pad }
    $extra = $target - ($End - $Start)                  # total padding to use
    if ($extra -ge 0) {
        $cs = $Start - $extra * $share
        $ce = $End + $extra * (1.0 - $share)
    } else {
        # Moment longer than the cap (only with no padding): keep its middle.
        $mid = ($Start + $End) / 2.0
        $cs = $mid - $target / 2.0
        $ce = $mid + $target / 2.0
    }
    # Slide back inside the video, keeping the length.
    if ($cs -lt 0) { $ce = [Math]::Min($Duration, $ce - $cs); $cs = 0.0 }
    if ($ce -gt $Duration) { $cs = [Math]::Max(0.0, $cs - ($ce - $Duration)); $ce = $Duration }
    return @($cs, $ce)
}

function Find-SegmentAt {
    <#  Index of the transcript segment playing at $T, or -1. $Starts is
        the segments' start times in order.  #>
    param([double[]]$Starts, $Segments, [double]$T)
    $i = [Array]::BinarySearch($Starts, $T)
    if ($i -lt 0) { $i = (-bnot $i) - 1 }
    if ($i -lt 0 -or $i -ge $Segments.Count) { return -1 }
    if ($Segments[$i].End -gt $T) { return $i }
    return -1
}

function Set-SpeechEdges {
    <#  Moves each clip's start back to the start of the sentence it would
        cut into, and its end on to the end of that sentence - by at most
        $MaxShift seconds, never past the video or the 2-minute cap.  #>
    param($Moments, $Transcript, [double]$Duration, [double]$MaxShift = 6.0)
    if (-not $Transcript -or $Transcript.Segments.Count -eq 0) { return }
    $segs = $Transcript.Segments
    $starts = New-Object double[] $segs.Count
    for ($i = 0; $i -lt $segs.Count; $i++) { $starts[$i] = [double]$segs[$i].Start }
    foreach ($m in $Moments) {
        $i = Find-SegmentAt $starts $segs $m.ClipStart
        # Either edge only moves if the clip still fits the 2-minute cap.
        if ($i -ge 0) {
            $s0 = [Math]::Max(0.0, [double]$segs[$i].Start)
            if ($s0 -lt $m.ClipStart -and $m.ClipStart - $s0 -le $MaxShift -and
                ($m.ClipEnd - $s0) -le $script:ClipMaxSec) { $m.ClipStart = $s0 }
        }
        $j = Find-SegmentAt $starts $segs ($m.ClipEnd - 0.05)
        if ($j -ge 0) {
            $e0 = [Math]::Min($Duration, [double]$segs[$j].End)
            if ($e0 -gt $m.ClipEnd -and $e0 - $m.ClipEnd -le $MaxShift -and
                ($e0 - $m.ClipStart) -le $script:ClipMaxSec) {
                $m.ClipEnd = $e0
            }
        }
    }
}

function Repair-MomentOverlaps {
    <#  Growing clips (to the minimum length, or out to a sentence) can make
        neighbours overlap; where that happens they meet halfway between the
        two moments. A clip that ends up under the 30-second minimum then
        grows on its free side, as far as the room there allows.  #>
    param($Moments, [double]$Duration = [double]::MaxValue)
    $byTime = @($Moments | Sort-Object ClipStart)
    for ($i = 0; $i -lt $byTime.Count - 1; $i++) {
        $a = $byTime[$i]; $b = $byTime[$i + 1]
        if ($a.ClipEnd -gt $b.ClipStart) {
            $cut = ($a.End + $b.Start) / 2.0
            $a.ClipEnd = [Math]::Max($a.End, $cut)
            $b.ClipStart = [Math]::Min($b.Start, $cut)
            if (($a.ClipEnd - $a.ClipStart) -lt $script:ClipMinSec) {
                $floor = 0.0
                if ($i -gt 0) { $floor = $byTime[$i - 1].ClipEnd }
                $a.ClipStart = [Math]::Max($floor, $a.ClipEnd - $script:ClipMinSec)
            }
            if (($b.ClipEnd - $b.ClipStart) -lt $script:ClipMinSec) {
                $ceiling = $Duration
                if ($i + 2 -lt $byTime.Count) { $ceiling = [Math]::Min($ceiling, [Math]::Max($b.ClipEnd, $byTime[$i + 2].ClipStart)) }
                $b.ClipEnd = [Math]::Min($ceiling, $b.ClipStart + $script:ClipMinSec)
            }
        }
    }
}

function Set-MomentText {
    <#  What was said during each clip, as "[h:mm:ss] text" lines.  #>
    param($Moments, $Transcript)
    if (-not $Transcript) { return }
    foreach ($m in $Moments) {
        $text = @()
        foreach ($s in $Transcript.Segments) {
            if ($s.End -le $m.ClipStart) { continue }
            if ($s.Start -ge $m.ClipEnd) { break }
            $text += ('[{0}] {1}' -f (Format-HMS ([Math]::Floor($s.Start))), $s.Text)
        }
        $m.Text = $text
    }
}

function Find-BestMoments {
    <#  The top $Count moments, best first, each padded by $Before / $After
        seconds and clamped to the video. Moments under 15 s apart are one
        moment, merged before padding; padded clips that would overlap are
        merged too. With -Snap and a transcript, clips don't start or end
        mid-sentence.  #>
    param(
        [Parameter(Mandatory = $true)][hashtable]$Z,
        [Parameter(Mandatory = $true)]$Combined,      # from Get-CombinedScore
        [Parameter(Mandatory = $true)]$Info,
        [int]$Count = 5,
        [double]$Before = 20,
        [double]$After = 10,
        $Transcript = $null,
        [switch]$Snap
    )
    $bin = $script:MomentBin
    $gap = [Math]::Max(15.0, $Before + $After)
    # A merged moment may only grow so long that, padded, it still fits the
    # longest clip allowed.
    $maxMoment = [Math]::Max(3.0, $script:ClipMaxSec - $Before - $After)
    $picked = [VsScore]::Pick($Combined.Score, $bin, $Count, $gap, 20.0, $maxMoment)
    $out = @()
    $rank = 0
    foreach ($m in $picked) {
        $rank++
        $values = [ordered]@{}
        $contrib = @()
        $gSum = @{}
        $gShare = @{}
        foreach ($s in $script:MomentSubs) {
            if (-not $Z.ContainsKey($s.Key)) { $values[$s.Key] = $null; continue }
            $v = [VsScore]::MaxIn($Z[$s.Key], $m.FirstBin, $m.LastBin)
            $values[$s.Key] = [Math]::Round($v, 1)
            $gSum[$s.Group] = [double]$gSum[$s.Group] + $s.Share * [Math]::Max(0.0, [Math]::Min(6.0, $v))
            $gShare[$s.Group] = [double]$gShare[$s.Group] + $s.Share
            $w = [double]$Combined.Factor[$s.Key]
            if ($v -ge 1.5 -and $w -gt 0) {
                $contrib += [PSCustomObject]@{ Why = $s.Why; Weight = $w * [Math]::Min(6.0, $v) }
            }
        }
        # Each slider's strength at this moment (0-6), kept for ratings.
        $groups = @{}
        foreach ($g in $gSum.Keys) { $groups[$g] = [Math]::Round($gSum[$g] / $gShare[$g], 2) }
        $why = @($contrib | Sort-Object Weight -Descending | Select-Object -First 3 | ForEach-Object { $_.Why })
        $reason = 'several signals rise together'
        if ($why.Count -gt 0) { $reason = $why -join ' + ' }

        $range = Get-ClipRange -Start $m.Start -End $m.End -Before $Before -After $After -Duration $Info.Duration
        $out += [PSCustomObject]@{
            Rank      = $rank
            Start     = $m.Start
            End       = $m.End
            Peak      = $m.Peak
            ClipStart = $range[0]
            ClipEnd   = $range[1]
            Score     = [Math]::Round($m.Score, 2)
            Reason    = $reason
            Values    = $values
            Groups    = $groups
            Rating    = 0
            Text      = @()
            File      = ''
            Audio     = ''
        }
    }
    if ($Snap) { Set-SpeechEdges -Moments $out -Transcript $Transcript -Duration $Info.Duration }
    Repair-MomentOverlaps -Moments $out -Duration $Info.Duration
    Set-MomentText -Moments $out -Transcript $Transcript
    return $out
}

function Search-TranscriptMoments {
    <#  Every place the transcript says one of the words or phrases in
        $Query (comma-separated, any case), as moments in time order, padded
        and merged by the same rules as Find-BestMoments. At most 100.  #>
    param(
        [Parameter(Mandatory = $true)]$Transcript,
        [Parameter(Mandatory = $true)][string]$Query,
        [Parameter(Mandatory = $true)]$Info,
        [double]$Before = 20,
        [double]$After = 10,
        [switch]$Snap
    )
    $terms = @($Query.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_.TrimEnd('*') })
    if ($terms.Count -eq 0) { return @() }
    # Whole words only: "no" must not match "know" or "nothing". Spaces in a
    # phrase match any run of spaces, and a term ending in "*" matches any
    # ending ("laugh*" finds laughing, laughed).
    $rxs = @{}
    foreach ($t in $terms) {
        $body = [regex]::Escape($t.TrimEnd('*')) -replace '(\\ )+', '\s+'
        if ($t.EndsWith('*')) { $body += '\w*' }
        $rxs[$t] = [regex]::new('(?<!\w)' + $body + '(?!\w)', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    $hits = New-Object System.Collections.Generic.List[object]
    foreach ($seg in $Transcript.Segments) {
        $text = [string]$seg.Text
        foreach ($t in $terms) {
            if ($rxs[$t].IsMatch($text)) {
                $hits.Add([PSCustomObject]@{ Start = [double]$seg.Start; End = [double]$seg.End; Term = $t })
                break
            }
        }
    }
    $gap = [Math]::Max(15.0, $Before + $After)
    $maxMoment = [Math]::Max(3.0, $script:ClipMaxSec - $Before - $After)
    $groups = @()
    $cur = $null
    foreach ($h in $hits) {
        if ($cur -and ($h.Start - $cur.End) -lt $gap -and ($h.End - $cur.Start) -le $maxMoment) {
            $cur.End = [Math]::Max($cur.End, $h.End)
            $cur.Count++
            if ($cur.Terms -notcontains $h.Term) { $cur.Terms += $h.Term }
            continue
        }
        if ($groups.Count -ge 100) { break }
        $cur = [PSCustomObject]@{ Start = $h.Start; End = $h.End; Count = 1; Terms = @($h.Term) }
        $groups += $cur
    }
    $out = @()
    $rank = 0
    foreach ($g in $groups) {
        $rank++
        $range = Get-ClipRange -Start $g.Start -End $g.End -Before $Before -After $After -Duration $Info.Duration
        $said = ($g.Terms | ForEach-Object { '"' + $_ + '"' }) -join ', '
        $times = ''
        if ($g.Count -gt 1) { $times = (' ({0} times)' -f $g.Count) }
        $out += [PSCustomObject]@{
            Rank      = $rank
            Start     = $g.Start
            End       = $g.End
            Peak      = $g.Start
            ClipStart = $range[0]
            ClipEnd   = $range[1]
            Score     = [double]$g.Count
            Reason    = ('said ' + $said + $times)
            Values    = [ordered]@{}
            Groups    = $null
            Rating    = 0
            Text      = @()
            File      = ''
            Audio     = ''
        }
    }
    if ($Snap) { Set-SpeechEdges -Moments $out -Transcript $Transcript -Duration $Info.Duration }
    Repair-MomentOverlaps -Moments $out -Duration $Info.Duration
    Set-MomentText -Moments $out -Transcript $Transcript
    return $out
}

# ---------------------------------------------------------------------------
#  Ratings and tuned weights, kept per streamer in %APPDATA%\VideoSplitter
# ---------------------------------------------------------------------------

function Get-VsDataDir {
    $base = $env:APPDATA
    if (-not $base) { $base = [System.IO.Path]::GetTempPath() }
    $dir = Join-Path $base 'VideoSplitter'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    return $dir
}

function Get-ChannelFileName {
    param([string]$Channel, [string]$Prefix)
    $safe = ($Channel -replace '[^A-Za-z0-9 _\-]', '_').Trim()
    if (-not $safe) { $safe = 'Any streamer' }
    if ($safe.Length -gt 60) { $safe = $safe.Substring(0, 60) }
    return (Join-Path (Get-VsDataDir) ('{0} - {1}.json' -f $Prefix, $safe))
}

function Read-JsonList {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    try { return @(Read-JsonFile $Path) } catch { return @() }
}

function Write-JsonData {
    param([string]$Path, $Data)
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = [int]::MaxValue
    [System.IO.File]::WriteAllText($Path, $ser.Serialize($Data), (New-Object System.Text.UTF8Encoding($false)))
}

function Save-MomentRating {
    <#  Records a good (+1) or bad (-1) rating with the moment's signal
        strengths. Rating the same moment again replaces it. Returns how many
        ratings this streamer now has.  #>
    param([string]$Channel, $Info, $Moment, [int]$Rating)
    $path = Get-ChannelFileName $Channel 'ratings'
    $key = '{0}|{1:F1}' -f $Info.Name, $Moment.Peak
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($r in (Read-JsonList $path)) {
        if ([string](Get-D $r 'key' '') -ne $key) { $list.Add($r) }
    }
    $g = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    foreach ($k in $Moment.Groups.Keys) { $g[$k] = [double]$Moment.Groups[$k] }
    $d = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    $d['key'] = $key
    $d['video'] = $Info.Name
    $d['start'] = [Math]::Round($Moment.ClipStart, 1)
    $d['end'] = [Math]::Round($Moment.ClipEnd, 1)
    $d['rating'] = $Rating
    $d['groups'] = $g
    $list.Add($d)
    Write-JsonData $path $list.ToArray()
    return $list.Count
}

function Get-TunedWeights {
    <#  Rules, not AI: for each slider, how much stronger it was on the
        moments rated good than on those rated bad. Stronger on good ones
        -> weight up, stronger on bad ones -> weight down. Needs at least 3
        good and 3 bad ratings.  #>
    param([string]$Channel)
    $all = @(Read-JsonList (Get-ChannelFileName $Channel 'ratings'))
    $good = @($all | Where-Object { [int](Get-D $_ 'rating' 0) -gt 0 })
    $bad = @($all | Where-Object { [int](Get-D $_ 'rating' 0) -lt 0 })
    if ($good.Count -lt 3 -or $bad.Count -lt 3) {
        $msg = ('Rate at least 3 good and 3 bad moments for {0} first (so far: {1} good, {2} bad). ' +
            'Click a moment, then Good or Bad.')
        return [PSCustomObject]@{ Ok = $false; Weights = @{}; Message = ($msg -f $Channel, $good.Count, $bad.Count) }
    }
    $weights = @{}
    $notes = @()
    foreach ($s in ($script:MomentSubs | Select-Object -ExpandProperty Group -Unique)) {
        $gv = @(); $bv = @()
        foreach ($r in $good) { $grp = Get-D $r 'groups' $null; if ($grp -and $grp.ContainsKey($s)) { $gv += [double]$grp[$s] } }
        foreach ($r in $bad) { $grp = Get-D $r 'groups' $null; if ($grp -and $grp.ContainsKey($s)) { $bv += [double]$grp[$s] } }
        if ($gv.Count -lt 2 -or $bv.Count -lt 2) { continue }
        $gm = ($gv | Measure-Object -Average).Average
        $bm = ($bv | Measure-Object -Average).Average
        # A difference of 1 (on the 0-6 strength scale) moves a weight 25.
        $w = [int][Math]::Round([Math]::Max(5, [Math]::Min(100, 50 + 25 * ($gm - $bm))))
        $weights[$s] = $w
        $notes += ('{0} {1}' -f $s, $w)
    }
    if ($weights.Count -eq 0) {
        return [PSCustomObject]@{ Ok = $false; Weights = @{}; Message = 'The rated moments had no signals in common to compare.' }
    }
    return [PSCustomObject]@{ Ok = $true; Weights = $weights; Message = (
        'Tuned from {0} good and {1} bad ratings for {2}: {3}.' -f $good.Count, $bad.Count, $Channel, ($notes -join ', ')) }
}

function Save-ChannelWeights {
    param([string]$Channel, [hashtable]$Weights)
    $d = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    foreach ($k in $Weights.Keys) { $d[$k] = [int]$Weights[$k] }
    Write-JsonData (Get-ChannelFileName $Channel 'weights') $d
}

function Get-ChannelWeights {
    <#  Weights tuned earlier for this streamer, or $null.  #>
    param([string]$Channel)
    $path = Get-ChannelFileName $Channel 'weights'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $data = Read-JsonFile $path
        $w = @{}
        foreach ($k in $data.Keys) { $w[[string]$k] = [int]$data[$k] }
        return $w
    } catch { return $null }
}

function New-MomentClipPlan {
    <#  The chosen moments as a clip plan for the Split tab's clip engine
        (New-ClipJob / Start-NextClip), named <stem>_moment01_1h23m45s.  #>
    param(
        [Parameter(Mandatory = $true)]$Moments,
        [Parameter(Mandatory = $true)]$Info,
        [ValidateSet('video', 'audio', 'both')][string]$Output = 'video'
    )
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $rows = @()
    foreach ($m in $Moments) {
        $rows += [PSCustomObject]@{
            Start = [string]::Format($inv, '{0:F3}', $m.ClipStart)
            End   = [string]::Format($inv, '{0:F3}', $m.ClipEnd)
            Name  = '' }
    }
    $plan = New-ClipPlan -Rows $rows -Info $Info -Output $Output
    $stem = Get-OutputStem $Info.Stem
    $i = 0
    foreach ($c in $plan.Clips) {
        $m = @($Moments)[$c.Row - 1]
        $base = '{0}_moment{1:00}_{2}' -f $stem, $m.Rank, (Format-MomentStamp $m.ClipStart)
        if ($Output -eq 'audio') { $c.File = $base + '.' + $Info.AudioExt } else { $c.File = $base + '.mp4' }
        if ($Output -eq 'both') { $c.Audio = $base + '.' + $Info.AudioExt } else { $c.Audio = '' }
        $c.Number = $m.Rank
        $m.File = $c.File
        $m.Audio = $c.Audio
        $i++
    }
    return $plan
}

function ConvertTo-CsvField {
    param($Value)
    if ($null -eq $Value) { return '' }
    $s = [string]$Value
    if ($s -match '[",\r\n]') { return '"' + $s.Replace('"', '""') + '"' }
    return $s
}

function Export-MomentReport {
    <#  Writes "best moments.csv" and "best moments.txt" into $OutDir. The
        .txt carries each moment's transcript, so the folder can be handed to
        someone (or something) to judge which ones are really the funniest.  #>
    param(
        [Parameter(Mandatory = $true)]$Moments,
        [Parameter(Mandatory = $true)]$Info,
        [Parameter(Mandatory = $true)][string]$OutDir,
        [Parameter(Mandatory = $true)][hashtable]$Weights,
        [string[]]$SignalsUsed = @(),
        [string]$TranscriptSource = ''
    )
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $bom = New-Object System.Text.UTF8Encoding($true)
    $inv = [Globalization.CultureInfo]::InvariantCulture

    # An earlier run's report still describes the clips it cut, which stay in
    # the folder - so it is kept under its own date rather than overwritten.
    foreach ($old in @('best moments.csv', 'best moments.txt')) {
        $p = Join-Path $OutDir $old
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $when = (Get-Item -LiteralPath $p).LastWriteTime.ToString('yyyy-MM-dd HHmm')
            $ext = [System.IO.Path]::GetExtension($old)
            $keep = Join-Path $OutDir ('best moments ({0}){1}' -f $when, $ext)
            $k = 2
            while (Test-Path -LiteralPath $keep) {
                $keep = Join-Path $OutDir ('best moments ({0} {1}){2}' -f $when, $k, $ext); $k++
            }
            Move-Item -LiteralPath $p -Destination $keep
        } catch { }
    }

    $head = @('Rank', 'File', 'Audio file', 'Clip start', 'Clip end', 'Clip length', 'Moment start', 'Moment end',
              'Peak', 'Score', 'Reason')
    foreach ($s in $script:MomentSubs) { $head += ($s.Label + ' (z)') }
    $head += 'Transcript'
    $csv = New-Object System.Collections.Generic.List[string]
    $csv.Add(($head | ForEach-Object { ConvertTo-CsvField $_ }) -join ',')
    foreach ($m in $Moments) {
        $row = @($m.Rank, $m.File, $m.Audio, (Format-TimeText $m.ClipStart), (Format-TimeText $m.ClipEnd),
            (Format-HMS ($m.ClipEnd - $m.ClipStart)), (Format-TimeText $m.Start), (Format-TimeText $m.End),
            (Format-TimeText $m.Peak), [string]::Format($inv, '{0:F2}', $m.Score), $m.Reason)
        foreach ($s in $script:MomentSubs) {
            $v = $m.Values[$s.Key]
            if ($null -eq $v) { $row += '' } else { $row += [string]::Format($inv, '{0:F1}', $v) }
        }
        $row += (($m.Text) -join ' ')
        $csv.Add(($row | ForEach-Object { ConvertTo-CsvField $_ }) -join ',')
    }
    $csvPath = Join-Path $OutDir 'best moments.csv'
    [System.IO.File]::WriteAllLines($csvPath, $csv, $bom)

    $t = New-Object System.Collections.Generic.List[string]
    $t.Add('BEST MOMENTS')
    $t.Add('============')
    $t.Add('Video      ' + $Info.Name)
    $t.Add('Length     ' + (Format-HMS $Info.Duration))
    $t.Add('Made       ' + (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    $t.Add('Signals    ' + ($SignalsUsed -join ', '))
    $t.Add(('Weights    Hype {0}, Laughter {1}, Chat {2}, Most-replayed {3}, Transcript {4}' -f `
        $Weights['hype'], $Weights['laughter'], $Weights['chat'], $Weights['replay'], $Weights['transcript']))
    if ($TranscriptSource) { $t.Add('Transcript ' + $TranscriptSource) }
    $t.Add('')
    $t.Add('Ranked best first. Picked from signals only (sound, chat, most-replayed, transcript) -')
    $t.Add('no AI judged these. Signal values are z-scores: how far above this video''s normal')
    $t.Add('level that signal was (2 = clearly up, 4+ = a big spike). "Laugh rhythm" is a heuristic.')
    foreach ($m in $Moments) {
        $t.Add('')
        $t.Add(('#{0}   {1} - {2}   ({3})   score {4}' -f $m.Rank, (Format-TimeText $m.ClipStart),
            (Format-TimeText $m.ClipEnd), (Format-HMS ($m.ClipEnd - $m.ClipStart)), [string]::Format($inv, '{0:F2}', $m.Score)))
        $t.Add(('    moment    {0} - {1}, peak at {2}' -f (Format-TimeText $m.Start), (Format-TimeText $m.End), (Format-TimeText $m.Peak)))
        if ($m.File) { $t.Add('    file      ' + $m.File) }
        if ($m.Audio) { $t.Add('    audio     ' + $m.Audio) }
        $t.Add('    why       ' + $m.Reason)
        $vals = @()
        foreach ($s in $script:MomentSubs) {
            $v = $m.Values[$s.Key]
            if ($null -ne $v) { $vals += ('{0} {1}' -f $s.Label.ToLowerInvariant(), [string]::Format($inv, '{0:F1}', $v)) }
        }
        if ($vals.Count -gt 0) { $t.Add('    signals   ' + ($vals -join ' | ')) }
        if (@($m.Text).Count -gt 0) {
            $t.Add('    transcript')
            foreach ($line in $m.Text) { $t.Add('      ' + $line) }
        } elseif (-not $TranscriptSource) {
            $t.Add('    transcript  (none yet - use the Transcribe tab, then find moments again)')
        }
    }
    $txtPath = Join-Path $OutDir 'best moments.txt'
    [System.IO.File]::WriteAllLines($txtPath, $t, $bom)
    return [PSCustomObject]@{ Csv = $csvPath; Txt = $txtPath }
}
