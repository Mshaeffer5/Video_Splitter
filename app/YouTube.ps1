# ============================================================================
#  YouTube.ps1 - downloading a video with yt-dlp, plus the stream's data
#  (stats, "most replayed" graph, chat replay, captions, top comments), and
#  turning that data into a readable summary and a minute-by-minute sheet.
#  No user interface here. Needs Engine.ps1 loaded first.
#  Written for Windows PowerShell 5.1 - nothing newer.
# ============================================================================

$script:YtDlpSource = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe'
$script:YtDlpSums = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS'

# Saved beside the video. Same names yt-dlp itself uses, so a video that was
# downloaded by hand with yt-dlp is picked up the same way.
$script:YtTemplate = '%(title).150B [%(id)s].%(ext)s'

# ---------------------------------------------------------------------------
#  Finding / fetching yt-dlp
# ---------------------------------------------------------------------------

function Find-YtDlp {
    <#  The app's own copy first, then a yt-dlp folder in Videos (where people
        usually keep it), then anywhere on PATH. Returns a path or $null.  #>
    param([Parameter(Mandatory = $true)][string]$AppRoot)

    $exe = Get-ToolExeName 'yt-dlp'
    $candidates = @(
        (Join-Path (Join-Path $AppRoot 'yt-dlp') $exe),
        (Join-Path $AppRoot $exe)
    )
    $videos = ''
    try { $videos = [Environment]::GetFolderPath('MyVideos') } catch { }
    if ($videos) { $candidates += (Join-Path (Join-Path $videos 'yt-dlp') $exe) }
    if ($env:USERPROFILE) {
        $candidates += (Join-Path (Join-Path (Join-Path $env:USERPROFILE 'Videos') 'yt-dlp') $exe)
    }
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { return (Resolve-Path -LiteralPath $c).Path }
    }
    $cmd = Get-Command 'yt-dlp' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

function Install-YtDlp {
    <#  Downloads the official yt-dlp.exe (about 18 MB) into <AppRoot>\yt-dlp.
        $OnProgress is called as { param($percent, $status) }.  #>
    param(
        [Parameter(Mandatory = $true)][string]$AppRoot,
        [scriptblock]$OnProgress = $null
    )

    $dir = Join-Path $AppRoot 'yt-dlp'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $target = Join-Path $dir (Get-ToolExeName 'yt-dlp')
    $tmp = $target + '.part'

    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11
    } catch { }

    $client = $null
    $response = $null
    $out = $null
    try {
        $client = New-Object System.Net.WebClient
        $client.Headers.Add('User-Agent', 'VideoSplitter')
        $response = $client.OpenRead($script:YtDlpSource)
        $length = 0
        try { $length = [int64]$client.ResponseHeaders['Content-Length'] } catch { $length = 0 }
        $out = [System.IO.File]::Create($tmp)
        $buffer = New-Object byte[] 262144
        $sofar = [int64]0
        $nextReport = [int64]0
        while ($true) {
            $read = $response.Read($buffer, 0, $buffer.Length)
            if ($read -le 0) { break }
            $out.Write($buffer, 0, $read)
            $sofar += $read
            if ($OnProgress -and $sofar -ge $nextReport) {
                $nextReport = $sofar + 524288
                $pct = 30.0
                if ($length -gt 0) { $pct = ($sofar / $length) * 100.0 }
                & $OnProgress $pct ('Getting the YouTube downloader (yt-dlp)   {0}' -f (Format-Size $sofar))
            }
        }
    } catch {
        throw ("Couldn't download yt-dlp, the free tool that fetches YouTube videos. " +
               "Check your internet connection and try again.`r`n`r`nDetails: " + $_.Exception.Message)
    } finally {
        if ($out) { $out.Dispose() }
        if ($response) { $response.Dispose() }
        if ($client) { $client.Dispose() }
    }

    if (-not (Test-Path -LiteralPath $tmp) -or (Get-Item -LiteralPath $tmp).Length -lt 1MB) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        throw 'The yt-dlp download came back incomplete. Please try again.'
    }
    # yt-dlp publishes the checksum of every file in each release.
    try {
        $sum = Find-Sha256 (Get-WebText $script:YtDlpSums) (Split-Path -Leaf $script:YtDlpSource)
        Test-Sha256 -Path $tmp -Expected $sum -What 'yt-dlp'
    } catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        throw
    }
    Move-Item -LiteralPath $tmp -Destination $target -Force
    $script:YtDlpCheckedAt = [DateTime]::UtcNow       # brand new - no need to update it
    return $target
}

$script:YtDlpCheckedAt = [DateTime]::MinValue

function Update-YtDlp {
    <#  Runs "yt-dlp -U", which swaps in the newest yt-dlp if there is one.
        YouTube changes things often and an old yt-dlp is the usual reason a
        download fails, so this runs before each download - at most once
        every 30 minutes, so a batch doesn't ask over and over.

        Never stops a download: offline, or a copy that can't update itself
        (one installed with pip or winget), it just carries on with the copy
        there is. $OnWait is called about every 100 ms to keep the window
        painting. Returns a short line for the status, or ''.  #>
    param([Parameter(Mandatory = $true)][string]$YtDlp, [scriptblock]$OnWait = $null, [int]$TimeoutSec = 90)
    if (([DateTime]::UtcNow - $script:YtDlpCheckedAt).TotalMinutes -lt 30) { return '' }
    $script:YtDlpCheckedAt = [DateTime]::UtcNow
    $proc = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $YtDlp
        $psi.Arguments = '-U --no-colors'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
        $psi.WorkingDirectory = Split-Path -Parent $YtDlp
        $proc = [System.Diagnostics.Process]::Start($psi)
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $until = [DateTime]::UtcNow.AddSeconds($TimeoutSec)
        while (-not $proc.WaitForExit(100)) {
            if ($OnWait) { & $OnWait }
            if ([DateTime]::UtcNow -gt $until) {
                try { $proc.Kill() } catch { }
                return 'Skipped the yt-dlp update check (no answer).'
            }
        }
        $text = ''
        try { if ($outTask.Wait(2000)) { $text += [string]$outTask.Result } } catch { }
        try { if ($errTask.Wait(2000)) { $text += "`n" + [string]$errTask.Result } } catch { }
        $m = [regex]::Match($text, '(?i)Updated yt-dlp to\s+(\S+)')
        if ($m.Success) { return ('Updated yt-dlp to {0}.' -f $m.Groups[1].Value) }
        return ''
    } catch {
        return ''
    } finally {
        if ($proc) { try { $proc.Dispose() } catch { } }
    }
}

# ---------------------------------------------------------------------------
#  Links
# ---------------------------------------------------------------------------

function Test-VideoUrl {
    <#  The trimmed link if it looks like a web address, otherwise $null.  #>
    param([string]$Text)
    if (-not $Text) { return $null }
    $t = $Text.Trim()
    if ($t -match '^https?://\S+$') { return $t }
    return $null
}

function Get-YouTubeId {
    <#  The 11-character video id from any of YouTube's link styles, or ''.  #>
    param([string]$Url)
    if (-not $Url) { return '' }
    $m = [regex]::Match($Url, '(?:[?&]v=|youtu\.be/|/shorts/|/live/|/embed/)([A-Za-z0-9_-]{11})')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

# ---------------------------------------------------------------------------
#  Running yt-dlp
# ---------------------------------------------------------------------------

function Start-YtDlp {
    <#  Starts yt-dlp and returns at once; poll Read-YtDlpProgress.

        Phase 'video' gets the video as an MP4 that plays everywhere - the
        same choice as "yt-dlp -t mp4" (H.264 picture, AAC sound), spelled
        out so it works with older copies of yt-dlp too.

        Phase 'data' downloads no video, only the stream's data. It is run
        separately so a hiccup fetching chat or comments can never cost the
        video itself.  #>
    param(
        [Parameter(Mandatory = $true)][string]$YtDlp,
        [string]$FFmpeg = '',
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$OutDir,
        [ValidateSet('video', 'data')][string]$Phase = 'video'
    )

    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

    $argList = @(
        '--newline', '--no-colors', '--no-playlist',
        '--encoding', 'utf-8',
        '--windows-filenames',
        '-P', $OutDir,
        '-o', $script:YtTemplate
    )
    if ($FFmpeg) { $argList += @('--ffmpeg-location', (Split-Path -Parent $FFmpeg)) }

    if ($Phase -eq 'video') {
        $argList += @(
            '--print', 'after_move:VS-FINAL:%(filepath)s', '--no-simulate', '--progress',
            '--merge-output-format', 'mp4',
            '--remux-video', 'mp4',
            '-S', 'vcodec:h264,lang,quality,res,fps,hdr:12,acodec:aac'
        )
    } else {
        $argList += @(
            '--skip-download', '--ignore-errors',
            '--write-info-json',                       # views, likes, chapters, most-replayed
            '--write-description',
            '--write-thumbnail',
            '--write-subs', '--write-auto-subs',       # captions = a free transcript
            '--sub-langs', 'en,en-orig,en-US,live_chat',
            '--write-comments',                        # top comments go into the .info.json
            '--extractor-args', 'youtube:comment_sort=top;max_comments=2000,2000,0,0'
        )
    }
    $argList += @('--', $Url)

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $YtDlp
    $psi.Arguments = ConvertTo-ArgString $argList
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $psi.WorkingDirectory = $OutDir

    $proc = [System.Diagnostics.Process]::Start($psi)

    return [PSCustomObject]@{
        Process    = $proc
        Phase      = $Phase
        FinalPath  = ''
        Url        = $Url
        OutDir     = $OutDir
        StartedAt  = [DateTime]::UtcNow
        LineTask   = $proc.StandardOutput.ReadLineAsync()
        ErrTask    = $proc.StandardError.ReadToEndAsync()
        Parts      = 0                 # files yt-dlp has started (video, then sound)
        FilePct    = 0.0
        Percent    = 0.0
        Status     = 'Contacting YouTube...'
        Merging    = $false
        Tail       = New-Object System.Collections.ArrayList
    }
}

function Update-YtDlpState {
    <#  Reads one line of yt-dlp's output into the job's progress.  #>
    param($Job, [string]$Line)

    $text = $Line.Trim()
    if (-not $text) { return }
    if ($text.StartsWith('VS-FINAL:', [StringComparison]::Ordinal)) {
        $Job.FinalPath = $text.Substring(9)
        return
    }
    [void]$Job.Tail.Add($text)
    while ($Job.Tail.Count -gt 30) { $Job.Tail.RemoveAt(0) }

    if ($Job.Phase -eq 'video') {
        if ($text -match '^\[download\]\s+Destination:') {
            $Job.Parts = $Job.Parts + 1
            $Job.FilePct = 0.0
        } elseif ($text -match '^\[download\]\s+(\d+(?:\.\d+)?)%(.*)$') {
            $p = 0.0
            [void][double]::TryParse($Matches[1], [Globalization.NumberStyles]::Float,
                [Globalization.CultureInfo]::InvariantCulture, [ref]$p)
            $rest = $Matches[2].Trim()
            $Job.FilePct = $p
            # The picture is ~95% of the bytes; the sound is the rest.
            if ($Job.Parts -le 1) {
                $Job.Percent = $p * 0.95
                $what = 'Downloading the video'
            } else {
                $Job.Percent = 95.0 + ($p * 0.04)
                $what = 'Downloading the sound'
            }
            $Job.Status = ('{0}   {1:N0}%   {2}' -f $what, $p, ($rest -replace '\s+', ' '))
        } elseif ($text -match 'has already been downloaded') {
            $Job.Percent = 99.0
            $Job.Status = 'Already downloaded - using the copy that is there.'
        } elseif ($text -match '^\[(Merger|VideoRemuxer|FixupM3u8|FixupM4a)\]') {
            $Job.Merging = $true
            $Job.Percent = 99.0
            $Job.Status = 'Joining the picture and sound into one file - a minute or two for a long video...'
        } elseif ($text -match '^\[youtube\]|^\[info\]') {
            if ($Job.Parts -eq 0) { $Job.Status = 'Contacting YouTube...' }
        }
        return
    }

    # Data phase: no meaningful percentage overall, so say what it is doing.
    if ($text -match '(?i)comment') {
        $m = [regex]::Match($text, '\((\d+)/~?(\d+)\)')
        if ($m.Success) {
            $Job.Status = ('Collecting top comments   {0} of about {1}' -f $m.Groups[1].Value, $m.Groups[2].Value)
        } else {
            $Job.Status = 'Collecting top comments...'
        }
    } elseif ($text -match '(?i)live_chat|live chat') {
        $Job.Status = 'Saving the chat replay - long streams can take several minutes...'
    } elseif ($text -match '^\[download\]\s+(\d+(?:\.\d+)?)%' -and $Job.Status -like 'Saving the chat*') {
        $Job.Status = ('Saving the chat replay   {0}%' -f $Matches[1])
    } elseif ($text -match '(?i)subtitle') {
        $Job.Status = 'Saving captions...'
    } elseif ($text -match '(?i)thumbnail') {
        $Job.Status = 'Saving the thumbnail...'
    } elseif ($text -match '(?i)metadata|info json|description') {
        $Job.Status = 'Saving views, likes, chapters and the most-replayed graph...'
    }
}

function Read-YtDlpProgress {
    <#  Takes in whatever yt-dlp has printed since the last call. Never waits.
        Running stays true until yt-dlp has exited AND every line is read.  #>
    param([Parameter(Mandatory = $true)]$Job)

    $guard = 0
    while ($Job.LineTask -and $Job.LineTask.IsCompleted -and $guard -lt 400) {
        $guard++
        $line = $null
        try { $line = $Job.LineTask.Result } catch { $line = $null }
        if ($null -eq $line) {
            $Job.LineTask = $null          # end of output
            break
        }
        $Job.LineTask = $Job.Process.StandardOutput.ReadLineAsync()
        Update-YtDlpState -Job $Job -Line $line
    }

    $exited = $true
    try { $exited = $Job.Process.HasExited } catch { $exited = $true }

    return [PSCustomObject]@{
        Percent = $Job.Percent
        Status  = $Job.Status
        Running = (-not $exited) -or ($null -ne $Job.LineTask)
    }
}

function Get-YtDlpExitCode {
    param([Parameter(Mandatory = $true)]$Job)
    try { $Job.Process.WaitForExit(5000) | Out-Null; return $Job.Process.ExitCode } catch { return -1 }
}

function Get-YtDlpError {
    <#  The most useful lines of what went wrong, for a message box.  #>
    param([Parameter(Mandatory = $true)]$Job)
    $err = ''
    try { if ($Job.ErrTask -and $Job.ErrTask.Wait(3000)) { $err = [string]$Job.ErrTask.Result } } catch { }
    $lines = @($err -split "`r`n|`n" | Where-Object { $_.Trim() })
    $errors = @($lines | Where-Object { $_ -match 'ERROR' })
    if ($errors.Count -gt 0) { return (($errors | Select-Object -Last 3) -join "`r`n") }
    if ($lines.Count -gt 0) { return (($lines | Select-Object -Last 3) -join "`r`n") }
    return (($Job.Tail | Select-Object -Last 3) -join "`r`n")
}

function Stop-YtDlp {
    <#  Ends yt-dlp and anything it started (it runs ffmpeg to join files).
        Half-finished downloads are left as .part files, which yt-dlp
        resumes from if the same link is downloaded again.  #>
    param([Parameter(Mandatory = $true)]$Job)
    try {
        if (-not $Job.Process.HasExited) {
            $tk = Join-Path $env:SystemRoot 'System32\taskkill.exe'
            if (Test-Path -LiteralPath $tk) {
                Start-Process -FilePath $tk -ArgumentList @('/T', '/F', '/PID', [string]$Job.Process.Id) `
                    -WindowStyle Hidden -Wait -ErrorAction SilentlyContinue
            }
            if (-not $Job.Process.HasExited) { $Job.Process.Kill() }
        }
    } catch { }
    try { $Job.Process.WaitForExit(5000) | Out-Null } catch { }
    try { $Job.Process.Dispose() } catch { }
}

function Find-DownloadedVideo {
    param([string]$OutDir, [string]$Url, [string]$ReportedPath = '')
    $id = Get-YouTubeId $Url
    $tag = '[' + $id + '].mp4'
    if ($ReportedPath) {
        if (-not [IO.Path]::IsPathRooted($ReportedPath)) { $ReportedPath = Join-Path $OutDir $ReportedPath }
        $f = Get-Item -LiteralPath $ReportedPath -ErrorAction SilentlyContinue
        if ($f -is [IO.FileInfo] -and $f.Length -gt 0 -and $f.Extension -ieq '.mp4' -and
            $f.DirectoryName.TrimEnd('\') -ieq [IO.Path]::GetFullPath($OutDir).TrimEnd('\') -and
            (-not $id -or $f.Name.EndsWith($tag, [StringComparison]::Ordinal))) { return $f.FullName }
    }
    if ($id) {
        $hit = @(Get-ChildItem -LiteralPath $OutDir -Filter '*.mp4' -File |
            Where-Object { $_.Length -gt 0 -and $_.Name.EndsWith($tag, [StringComparison]::Ordinal) })
        if ($hit.Count -eq 1) { return $hit[0].FullName }
    }
    return $null
}

# ---------------------------------------------------------------------------
#  Turning the stream data into something readable
# ---------------------------------------------------------------------------

function Get-D {
    <#  Safe lookup in a parsed-JSON dictionary.  #>
    param($Dict, [string]$Key, $Default = $null)
    if ($null -eq $Dict) { return $Default }
    if (-not ($Dict -is [System.Collections.IDictionary])) { return $Default }
    # The JSON serializer hands back Dictionary[string,object], whose
    # Contains() PowerShell can't call with a key - ContainsKey() works on it
    # and on hashtables. Anything else goes through the IDictionary interface.
    $has = $false
    if ($Dict.PSObject.Methods['ContainsKey']) { $has = $Dict.ContainsKey($Key) }
    else { $has = ([System.Collections.IDictionary]$Dict).Contains($Key) }
    if (-not $has) { return $Default }
    $v = $Dict[$Key]
    if ($null -eq $v) { return $Default }
    return $v
}

function Read-JsonFile {
    <#  Parses a JSON file of any size. Windows PowerShell's own
        ConvertFrom-Json chokes on big files, so this uses the serializer
        directly with its size limit lifted.  #>
    param([Parameter(Mandatory = $true)][string]$Path)
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = [int]::MaxValue
    $ser.RecursionLimit = 1000
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    return $ser.DeserializeObject($text)
}

function Format-Count {
    param($Value)
    if ($null -eq $Value) { return 'unknown' }
    try { return ('{0:N0}' -f [double]$Value) } catch { return [string]$Value }
}

function Select-TopMinutes {
    <#  The $Count minutes with the highest score, at least $Gap minutes
        apart, so one long moment doesn't fill the whole list.  #>
    param([hashtable]$Scores, [int]$Count = 10, [int]$Gap = 3)
    $picked = @()
    foreach ($k in ($Scores.Keys | Sort-Object { $Scores[$_] } -Descending)) {
        if ($Scores[$k] -le 0) { break }
        $near = $false
        foreach ($p in $picked) { if ([Math]::Abs($p - $k) -lt $Gap) { $near = $true; break } }
        if ($near) { continue }
        $picked += [int]$k
        if ($picked.Count -ge $Count) { break }
    }
    return $picked
}

function Export-StreamSummary {
    <#  Reads the .info.json and .live_chat.json saved beside a video and
        writes two files next to them:

          <video> - stream stats.txt     a readable summary
          <video> - minute stats.csv     one row per minute, for Excel or
                                         for finding the best moments

        Returns the summary's path, or $null if there was no data to read.
        $OnProgress is called as { param($status) } to keep a window alive.  #>
    param(
        [Parameter(Mandatory = $true)][string]$VideoPath,
        [scriptblock]$OnProgress = $null
    )

    $dir = Split-Path -Parent $VideoPath
    $base = [System.IO.Path]::GetFileNameWithoutExtension($VideoPath)
    $infoPath = Join-Path $dir ($base + '.info.json')
    $chatPath = Join-Path $dir ($base + '.live_chat.json')
    $hasInfo = Test-Path -LiteralPath $infoPath -PathType Leaf
    $hasChat = Test-Path -LiteralPath $chatPath -PathType Leaf
    if (-not $hasInfo -and -not $hasChat) { return $null }

    $say = { param([string]$s) if ($OnProgress) { & $OnProgress $s } }
    $inv = [Globalization.CultureInfo]::InvariantCulture

    # ---- the basics ----
    $info = $null
    if ($hasInfo) {
        & $say 'Reading the video stats...'
        try { $info = Read-JsonFile $infoPath } catch { $info = $null }
    }
    $duration = [double](Get-D $info 'duration' 0)

    # Per-minute tallies, keyed by minute number.
    $chatMsgs = @{}; $chatLaugh = @{}; $chatHype = @{}; $chatClip = @{}
    $replay = @{}; $mentions = @{}; $mentionBest = @{}

    # ---- most replayed (YouTube's "heatmap": ~100 slices, values 0..1) ----
    $heat = @(Get-D $info 'heatmap' @())
    foreach ($h in $heat) {
        $s = [double](Get-D $h 'start_time' 0)
        $e = [double](Get-D $h 'end_time' $s)
        $v = [double](Get-D $h 'value' 0)
        for ($m = [int][Math]::Floor($s / 60); $m -le [int][Math]::Floor([Math]::Max($s, $e - 0.001) / 60); $m++) {
            $pct = [Math]::Round($v * 100)
            if (-not $replay.ContainsKey($m) -or $replay[$m] -lt $pct) { $replay[$m] = $pct }
        }
    }

    # ---- chat replay ----
    # One JSON object per line. Read with patterns rather than a full parse:
    # a busy six-hour chat is hundreds of thousands of lines.
    $chatLines = 0
    $chatTotal = 0
    if ($hasChat) {
        & $say 'Reading the chat replay...'
        $offsetRx = New-Object regex '"videoOffsetTimeMsec"\s*:\s*"?(-?\d+)'
        $textRx   = New-Object regex '"text"\s*:\s*"((?:[^"\\]|\\.)*)"'
        $emojiRx  = New-Object regex '"shortcuts"\s*:\s*\[\s*"([^"]*)"'
        $laughRx  = New-Object regex ('(?i)(?<![a-z])(lol+|lmf?ao+|rofl|kekw?|omegalul|lulw?|icant|i cant|' +
            'ha(?:ha)+h?|a?ha(?:ha)+|xd+|dead|crying|face.with.tears.of.joy|:joy:|rolling.on.the.floor.laughing|' +
            ':skull:|skull)(?![a-z])')
        $hypeRx   = New-Object regex ('(?i)(?<![a-z])(pog\w*|w+|lets+ go+|let.s go+|gg+|clutch|insane|' +
            'holy|omg|no way|wtf|what+|goated|cracked|nutty|fire|!!+)(?![a-z])')
        $clipRx   = New-Object regex '(?i)(?<![a-z])(clip(?: ?it| that)?|clipped)(?![a-z])'

        foreach ($line in [System.IO.File]::ReadLines($chatPath, [System.Text.Encoding]::UTF8)) {
            $chatLines++
            if (($chatLines % 5000) -eq 0) { & $say ('Reading the chat replay...   {0:N0} lines' -f $chatLines) }
            if ($line.IndexOf('liveChatTextMessageRenderer') -lt 0 -and
                $line.IndexOf('liveChatPaidMessageRenderer') -lt 0) { continue }
            $om = $offsetRx.Match($line)
            if (-not $om.Success) { continue }
            $ms = [double]::Parse($om.Groups[1].Value, $inv)
            if ($ms -lt 0) { continue }
            $minute = [int][Math]::Floor($ms / 60000.0)

            $words = ''
            foreach ($t in $textRx.Matches($line)) { $words += ' ' + $t.Groups[1].Value }
            foreach ($t in $emojiRx.Matches($line)) { $words += ' ' + $t.Groups[1].Value }

            $chatTotal++
            $chatMsgs[$minute] = 1 + [int]$chatMsgs[$minute]
            if ($laughRx.IsMatch($words)) { $chatLaugh[$minute] = 1 + [int]$chatLaugh[$minute] }
            if ($hypeRx.IsMatch($words))  { $chatHype[$minute]  = 1 + [int]$chatHype[$minute] }
            if ($clipRx.IsMatch($words))  { $chatClip[$minute]  = 1 + [int]$chatClip[$minute] }
        }
    }

    # ---- comments that point at a moment ("1:23:45 lmao") ----
    $comments = @(Get-D $info 'comments' @())
    if ($comments.Count -gt 0) {
        & $say 'Reading the top comments...'
        $timeRx = New-Object regex '(?<![\d:])(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?![\d:])'
        foreach ($c in $comments) {
            $text = [string](Get-D $c 'text' '')
            if (-not $text) { continue }
            $likes = 0
            try { $likes = [int](Get-D $c 'like_count' 0) } catch { $likes = 0 }
            $seen = @{}
            foreach ($t in $timeRx.Matches($text)) {
                $hh = 0
                if ($t.Groups[1].Success) { $hh = [int]$t.Groups[1].Value }
                $mm = [int]$t.Groups[2].Value
                $ss = [int]$t.Groups[3].Value
                if ($ss -ge 60 -or ($t.Groups[1].Success -and $mm -ge 60)) { continue }
                $sec = $hh * 3600 + $mm * 60 + $ss
                if ($duration -gt 0 -and $sec -gt $duration) { continue }
                $minute = [int][Math]::Floor($sec / 60)
                if ($seen.ContainsKey($minute)) { continue }
                $seen[$minute] = $true
                $mentions[$minute] = 1 + $likes + [int]$mentions[$minute]
                $best = $mentionBest[$minute]
                if ($null -eq $best -or $likes -gt $best.Likes) {
                    $snippet = ($text -replace '\s+', ' ').Trim()
                    if ($snippet.Length -gt 90) { $snippet = $snippet.Substring(0, 87) + '...' }
                    $mentionBest[$minute] = [PSCustomObject]@{ Likes = $likes; Text = $snippet }
                }
            }
        }
    }

    # ---- write the minute-by-minute sheet ----
    & $say 'Writing the summary...'
    $lastMinute = 0
    if ($duration -gt 0) { $lastMinute = [int][Math]::Floor($duration / 60) }
    foreach ($tbl in @($chatMsgs, $replay, $mentions)) {
        foreach ($k in $tbl.Keys) { if ([int]$k -gt $lastMinute) { $lastMinute = [int]$k } }
    }

    $utf8Bom = New-Object System.Text.UTF8Encoding($true)
    $csvPath = Join-Path $dir ($base + ' - minute stats.csv')
    $csv = New-Object System.Collections.Generic.List[string]
    $csv.Add('Minute,Starts at,Chat messages,Chat laughing,Chat hype,Chat says clip,Most replayed (0-100),Comment mentions')
    for ($m = 0; $m -le $lastMinute; $m++) {
        $r = ''
        if ($replay.ContainsKey($m)) { $r = [string]$replay[$m] }
        $csv.Add(('{0},{1},{2},{3},{4},{5},{6},{7}' -f $m, (Format-HMS ($m * 60)),
            [int]$chatMsgs[$m], [int]$chatLaugh[$m], [int]$chatHype[$m], [int]$chatClip[$m], $r, [int]$mentions[$m]))
    }
    [System.IO.File]::WriteAllLines($csvPath, $csv, $utf8Bom)

    # ---- write the readable summary ----
    $out = New-Object System.Collections.Generic.List[string]
    $title = [string](Get-D $info 'title' $base)
    $out.Add($title)
    $out.Add(('=' * [Math]::Min(78, [Math]::Max(10, $title.Length))))
    if ($info) {
        $up = [string](Get-D $info 'upload_date' '')
        if ($up -match '^(\d{4})(\d{2})(\d{2})$') { $up = '{0}-{1}-{2}' -f $Matches[1], $Matches[2], $Matches[3] }
        $out.Add(('Channel        {0}' -f (Get-D $info 'channel' (Get-D $info 'uploader' 'unknown'))))
        $out.Add(('Uploaded       {0}' -f $up))
        if ($duration -gt 0) { $out.Add(('Length         {0}' -f (Format-HMS $duration))) }
        $out.Add(('Views          {0}' -f (Format-Count (Get-D $info 'view_count'))))
        $out.Add(('Likes          {0}' -f (Format-Count (Get-D $info 'like_count'))))
        $out.Add(('Comments       {0}' -f (Format-Count (Get-D $info 'comment_count'))))
        $live = [string](Get-D $info 'live_status' '')
        if ($live -eq 'was_live') { $out.Add('Type           recorded live stream') }
        $out.Add(('Link           {0}' -f (Get-D $info 'webpage_url' '')))
    }

    $chapters = @(Get-D $info 'chapters' @())
    if ($chapters.Count -gt 0) {
        $out.Add(''); $out.Add('CHAPTERS'); $out.Add('--------')
        foreach ($ch in $chapters) {
            $out.Add(('  {0,9}   {1}' -f (Format-HMS ([double](Get-D $ch 'start_time' 0))), (Get-D $ch 'title' '')))
        }
    }

    $out.Add(''); $out.Add('MOST REPLAYED   (where YouTube viewers rewound and rewatched)'); $out.Add('-------------')
    if ($replay.Count -gt 0) {
        foreach ($m in (Select-TopMinutes -Scores $replay -Count 10 -Gap 3)) {
            $out.Add(('  {0,9}   {1,3}%   {2}' -f (Format-HMS ($m * 60)), $replay[$m], ('#' * [int]($replay[$m] / 5))))
        }
    } else {
        $out.Add('  Not available - YouTube only shows this graph once a video has enough views.')
    }

    $out.Add(''); $out.Add('CHAT REPLAY'); $out.Add('-----------')
    if ($chatTotal -gt 0) {
        $out.Add(('  {0:N0} messages in total.' -f $chatTotal))
        $sections = @(
            @{ Name = 'Busiest minutes';                       Scores = $chatMsgs  },
            @{ Name = 'Most laughing  (lol, lmao, KEKW, crying emoji...)'; Scores = $chatLaugh },
            @{ Name = 'Most hype  (W, Pog, lets go, no way...)';           Scores = $chatHype  },
            @{ Name = 'Chat asking for a clip';                 Scores = $chatClip  }
        )
        foreach ($sec in $sections) {
            $out.Add(''); $out.Add('  ' + $sec.Name)
            $top = @(Select-TopMinutes -Scores $sec.Scores -Count 10 -Gap 3)
            if ($top.Count -eq 0) { $out.Add('     none'); continue }
            foreach ($m in $top) {
                $out.Add(('  {0,9}   {1,4} in that minute' -f (Format-HMS ($m * 60)), $sec.Scores[$m]))
            }
        }
    } elseif ($hasChat) {
        $out.Add('  The chat file had no messages in it.')
    } else {
        $out.Add('  Not available - only videos that were streamed live keep a chat replay.')
    }

    $out.Add(''); $out.Add('MOMENTS MENTIONED IN THE TOP COMMENTS'); $out.Add('-------------------------------------')
    if ($mentions.Count -gt 0) {
        foreach ($m in (Select-TopMinutes -Scores $mentions -Count 12 -Gap 2)) {
            $b = $mentionBest[$m]
            $out.Add(('  {0,9}   {1,5} likes   {2}' -f (Format-HMS ($m * 60)), $b.Likes, $b.Text))
        }
    } elseif ($comments.Count -gt 0) {
        $out.Add(('  None of the {0:N0} comments read mention a time.' -f $comments.Count))
    } else {
        $out.Add('  No comments were saved.')
    }

    $out.Add('')
    $out.Add('Files saved beside the video:')
    $out.Add('  .info.json         every stat above, plus the top comments')
    if ($hasChat) { $out.Add('  .live_chat.json    the full chat replay') }
    if (@(Get-ChildItem -LiteralPath $dir -Filter ($base + '*.vtt') -ErrorAction SilentlyContinue).Count -gt 0) {
        $out.Add('  .vtt               captions - a ready-made transcript with timestamps')
    }
    $out.Add('  - minute stats.csv one row per minute, opens in Excel')

    $txtPath = Join-Path $dir ($base + ' - stream stats.txt')
    [System.IO.File]::WriteAllLines($txtPath, $out, $utf8Bom)
    return $txtPath
}

# ---------------------------------------------------------------------------
#  Bringing the data along when a video is split
# ---------------------------------------------------------------------------

function Copy-SidecarFiles {
    <#  Copies a video's data files (stats, chat, captions, summary) into the
        folder its pieces went to, so everything about the video sits
        together. Only small data files (25 MB at most) whose names start
        with the video's name are copied - never other videos. Returns how
        many were copied.  #>
    param(
        [Parameter(Mandatory = $true)]$Info,
        [Parameter(Mandatory = $true)][string]$OutDir
    )
    $srcDir = Split-Path -Parent $Info.Path
    if (-not (Test-Path -LiteralPath $OutDir)) { return 0 }
    $same = $false
    try {
        $same = ((Resolve-Path -LiteralPath $srcDir).Path.TrimEnd('\') -eq (Resolve-Path -LiteralPath $OutDir).Path.TrimEnd('\'))
    } catch { }
    if ($same) { return 0 }

    $stem = $Info.Stem
    $okExt = @('.json', '.vtt', '.srt', '.ttml', '.description', '.txt', '.csv', '.jpg', '.jpeg', '.webp', '.png')
    $n = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $srcDir -ErrorAction SilentlyContinue)) {
        if ($f.PSIsContainer) { continue }
        if ($f.FullName -eq $Info.Path) { continue }
        $name = $f.Name
        $mine = $name.StartsWith($stem + '.', [StringComparison]::OrdinalIgnoreCase) -or
                $name.StartsWith($stem + ' - ', [StringComparison]::OrdinalIgnoreCase)
        if (-not $mine) { continue }
        if ($okExt -notcontains $f.Extension.ToLowerInvariant()) { continue }
        # The chat replay of a long stream runs to hundreds of MB, and its
        # times belong to the whole video, not to the pieces - so big files
        # stay where they are.
        if ($f.Length -gt 25MB) { continue }
        try {
            Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $OutDir $name) -Force
            $n++
        } catch { }
    }
    return $n
}
