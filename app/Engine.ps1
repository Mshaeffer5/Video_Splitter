# ============================================================================
#  Engine.ps1 - all the video work, no user interface.
#  Kept separate from the window so it can be tested on its own.
#  Written for Windows PowerShell 5.1 (built into Windows) - nothing newer.
# ============================================================================

# --- FFmpeg download sources, tried in order -------------------------------
$script:FFmpegSources = @(
    'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip',
    'https://github.com/GyanD/codexffmpeg/releases/download/8.1.1/ffmpeg-8.1.1-essentials_build.zip'
)

# ---------------------------------------------------------------------------
#  Formatting helpers
# ---------------------------------------------------------------------------

function Format-HMS {
    param([double]$Seconds)
    if ($Seconds -lt 0) { $Seconds = 0 }
    $t = [TimeSpan]::FromSeconds([Math]::Round($Seconds))
    if ($t.TotalHours -ge 1) {
        return ('{0}:{1:00}:{2:00}' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds)
    }
    return ('{0}:{1:00}' -f $t.Minutes, $t.Seconds)
}

function Format-Size {
    param([double]$Bytes)
    $units = @('B', 'KB', 'MB', 'GB', 'TB')
    $i = 0
    while ($Bytes -ge 1024 -and $i -lt ($units.Count - 1)) {
        $Bytes = $Bytes / 1024
        $i++
    }
    return ('{0:N1} {1}' -f $Bytes, $units[$i])
}

function Format-Approx {
    param([double]$Seconds)
    if ($Seconds -le 0) { return 'almost done' }
    if ($Seconds -lt 60) { return 'less than a minute left' }
    $mins = [int][Math]::Ceiling($Seconds / 60)
    if ($mins -eq 1) { return 'about a minute left' }
    if ($mins -lt 60) { return "about $mins minutes left" }
    $hrs = [Math]::Round($Seconds / 3600, 1)
    return "about $hrs hours left"
}

# ---------------------------------------------------------------------------
#  Building a command line by hand.
#  Windows PowerShell 5.1 runs on .NET Framework, where ProcessStartInfo has
#  no ArgumentList - only a single Arguments string - so each argument has to
#  be quoted the way the Windows C runtime expects.
# ---------------------------------------------------------------------------

function ConvertTo-ArgString {
    param([string[]]$Arguments)
    $parts = @()
    foreach ($a in $Arguments) {
        if ($a.Length -gt 0 -and $a -notmatch '[\s"]') {
            $parts += $a
            continue
        }
        $esc = [regex]::Replace($a, '(\\*)"', '$1$1\"')
        $esc = [regex]::Replace($esc, '(\\+)$', '$1$1')
        $parts += '"' + $esc + '"'
    }
    return ($parts -join ' ')
}

# ---------------------------------------------------------------------------
#  Finding ffmpeg / ffprobe
# ---------------------------------------------------------------------------

function Get-ToolExeName {
    param([string]$Name)
    if ([System.IO.Path]::DirectorySeparatorChar -eq '\') { return "$Name.exe" }
    return $Name
}

function Find-FFTool {
    <#  Looks in the app's own ffmpeg folder first, then beside the scripts,
        then anywhere on PATH. Returns a full path or $null.  #>
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$AppRoot
    )

    $exe = Get-ToolExeName $Name
    $candidates = @(
        (Join-Path (Join-Path (Join-Path $AppRoot 'ffmpeg') 'bin') $exe),
        (Join-Path (Join-Path $AppRoot 'ffmpeg') $exe),
        (Join-Path $AppRoot $exe)
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c -PathType Leaf) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }

    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($cmd) { return $cmd.Source }

    return $null
}

function Get-FFTools {
    param([Parameter(Mandatory = $true)][string]$AppRoot)

    $ff = Find-FFTool -Name 'ffmpeg' -AppRoot $AppRoot
    $fp = Find-FFTool -Name 'ffprobe' -AppRoot $AppRoot
    $ready = $false
    if ($ff -and $fp) { $ready = $true }

    return [PSCustomObject]@{
        FFmpeg  = $ff
        FFProbe = $fp
        Ready   = $ready
    }
}

# ---------------------------------------------------------------------------
#  Reading a video's details
# ---------------------------------------------------------------------------

function Get-JsonProp {
    <#  Safe property read off a ConvertFrom-Json object.  #>
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $Default }
    if ($null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function ConvertTo-Seconds {
    param($Value)
    $d = 0.0
    if ($null -eq $Value) { return 0.0 }
    $ok = [double]::TryParse([string]$Value,
        [Globalization.NumberStyles]::Float,
        [Globalization.CultureInfo]::InvariantCulture, [ref]$d)
    if ($ok) { return $d }
    return 0.0
}

function Get-VideoInfo {
    <#  Reads duration / size / codecs. Throws a plain-English message if the
        file can't be read as a video.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFProbe,
        [Parameter(Mandatory = $true)][string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "That file no longer exists:`r`n$Path"
    }

    $probeArgs = @(
        '-v', 'error',
        '-print_format', 'json',
        '-show_format', '-show_streams',
        $Path
    )

    $raw = $null
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = & $FFProbe @probeArgs 2>$null
    } finally {
        $ErrorActionPreference = $prevPref
    }
    if ($LASTEXITCODE -ne 0 -or -not $raw) {
        throw "This file couldn't be read as a video. It may be corrupt, still copying, or not a video at all."
    }

    $data = $null
    try { $data = ($raw -join "`n") | ConvertFrom-Json } catch { }
    if ($null -eq $data) { throw "This file couldn't be read as a video." }

    $video = $null
    $audio = $null
    $subCount = 0
    $subsFitMp4 = $true
    $streams = Get-JsonProp $data 'streams' @()
    foreach ($s in $streams) {
        $kind = [string](Get-JsonProp $s 'codec_type' '')
        if (-not $video -and $kind -eq 'video') { $video = $s }
        if (-not $audio -and $kind -eq 'audio') { $audio = $s }
        if ($kind -eq 'subtitle') {
            $subCount++
            if ([string](Get-JsonProp $s 'codec_name' '') -ne 'mov_text') { $subsFitMp4 = $false }
        }
    }

    $format = Get-JsonProp $data 'format' $null
    $duration = ConvertTo-Seconds (Get-JsonProp $format 'duration' $null)
    if ($duration -le 0) {
        $duration = ConvertTo-Seconds (Get-JsonProp $video 'duration' $null)
    }
    if ($duration -le 0) {
        throw "Couldn't work out how long this video is, so it can't be split evenly."
    }

    $width = 0
    $height = 0
    $vcodec = 'none'
    if ($video) {
        $width = [int](Get-JsonProp $video 'width' 0)
        $height = [int](Get-JsonProp $video 'height' 0)
        $vcodec = [string](Get-JsonProp $video 'codec_name' '?')
    }
    $acodec = 'none'
    $hasAudio = $false
    $abitrate = 0.0
    if ($audio) {
        $acodec = [string](Get-JsonProp $audio 'codec_name' '?')
        $hasAudio = $true
        $abitrate = ConvertTo-Seconds (Get-JsonProp $audio 'bit_rate' $null)
    }
    # Used only to estimate disk space for audio files; 192 kbps is a typical
    # soundtrack when the file doesn't say.
    if ($abitrate -le 0) { $abitrate = 192000.0 }

    $item = Get-Item -LiteralPath $Path

    return [PSCustomObject]@{
        Path         = $item.FullName
        Name         = $item.Name
        Stem         = [System.IO.Path]::GetFileNameWithoutExtension($item.Name)
        SizeBytes    = [int64]$item.Length
        Duration     = $duration
        Width        = $width
        Height       = $height
        VideoCodec   = $vcodec
        AudioCodec   = $acodec
        HasAudio     = $hasAudio
        AudioExt     = (Get-AudioExtension $acodec)
        AudioBitRate = $abitrate
        KeepSubs     = ($subCount -gt 0 -and $subsFitMp4)
    }
}

function Get-AudioExtension {
    <#  The file type an audio track can be copied into untouched. AAC - what
        nearly every MP4 and MOV carries - goes into .m4a, which plays
        everywhere. Anything unusual goes into .mka, which accepts any codec.  #>
    param([string]$Codec)
    switch ($Codec) {
        'aac'       { return 'm4a' }
        'alac'      { return 'm4a' }
        'mp3'       { return 'mp3' }
        'flac'      { return 'flac' }
        'opus'      { return 'opus' }
        'vorbis'    { return 'ogg' }
        'pcm_s16le' { return 'wav' }
        'pcm_s24le' { return 'wav' }
        'pcm_s32le' { return 'wav' }
        'pcm_f32le' { return 'wav' }
        'pcm_u8'    { return 'wav' }
    }
    return 'mka'
}

function Get-StreamMaps {
    <#  Which streams go into the output.

        Video files get the picture and every soundtrack. Not "-map 0": phones
        and cameras add timecode and metadata tracks, and MKVs often carry
        text subtitles, none of which an MP4 can hold - asking for them makes
        the whole cut fail before it starts. Subtitles are kept only when they
        are already in MP4's own format.

        Audio files get the first soundtrack and nothing else.  #>
    param([Parameter(Mandatory = $true)]$Info, [string]$Kind = 'video')
    if ($Kind -eq 'audio') { return @('-map', '0:a:0', '-vn') }
    $maps = @('-map', '0:V?', '-map', '0:a?')
    if ($Info.KeepSubs) { $maps += @('-map', '0:s?') }
    return $maps
}

function Get-OutputExts {
    <#  The file extensions a run writes: video, audio, or both.  #>
    param([Parameter(Mandatory = $true)]$Info, [string]$Output = 'video')
    switch ($Output) {
        'audio' { return @($Info.AudioExt) }
        'both'  { return @('mp4', $Info.AudioExt) }
    }
    return @('mp4')
}

function Get-InfoLine {
    <#  One-line human summary for the window.  #>
    param([Parameter(Mandatory = $true)]$Info)
    $bits = @()
    if ($Info.Width -gt 0) { $bits += ('{0} x {1}' -f $Info.Width, $Info.Height) }
    $bits += (Format-HMS $Info.Duration)
    $bits += (Format-Size $Info.SizeBytes)
    if ($Info.HasAudio) {
        $bits += ('{0} video / {1} audio' -f $Info.VideoCodec, $Info.AudioCodec)
    } else {
        $bits += ('{0} video / no audio' -f $Info.VideoCodec)
    }
    return ($bits -join '     ')
}

# ---------------------------------------------------------------------------
#  The split
# ---------------------------------------------------------------------------

function Get-SafeStem {
    <#  Strips everything Windows won't allow in a filename. The list is
        spelled out rather than taken from GetInvalidFileNameChars() so it
        behaves identically wherever this runs.  #>
    param([string]$Stem, [string]$Fallback = 'video')

    if ($null -eq $Stem) { return $Fallback }
    $clean = ''
    foreach ($ch in $Stem.ToCharArray()) {
        if ([int]$ch -lt 32) { continue }
        if ('<>:"/\|?*'.IndexOf($ch) -ge 0) { continue }
        $clean += $ch
    }
    # Collapse the gaps left behind, then trim what Windows silently drops.
    while ($clean.Contains('  ')) { $clean = $clean.Replace('  ', ' ') }
    $clean = $clean.Trim().TrimEnd('.').Trim()

    # Device names are not usable as filenames on Windows, even with a suffix.
    $reserved = @('CON','PRN','AUX','NUL','COM1','COM2','COM3','COM4','COM5',
                  'COM6','COM7','COM8','COM9','LPT1','LPT2','LPT3','LPT4',
                  'LPT5','LPT6','LPT7','LPT8','LPT9')
    if ($reserved -contains $clean.ToUpperInvariant()) { $clean = $clean + '_' }

    if (-not $clean) { return $Fallback }
    return $clean
}

function Get-TextHead {
    <#  The first $Length characters, never splitting an emoji or other
        two-part character down the middle.  #>
    param([string]$Text, [int]$Length)
    if ($Text.Length -le $Length) { return $Text }
    $cut = [Math]::Max(1, $Length)
    if ([char]::IsHighSurrogate($Text[$cut - 1])) { $cut-- }
    return $Text.Substring(0, $cut)
}

function Get-YouTubeTag {
    <#  The " [videoid]" yt-dlp puts at the end of a name, or ''.  #>
    param([string]$Stem)
    if (-not $Stem) { return '' }
    $m = [regex]::Match($Stem, '\[[A-Za-z0-9_-]{11}\]$')
    if ($m.Success) { return $m.Value }
    return ''
}

function Get-ShortFolderName {
    <#  The folder each run is saved in: the first 20 characters of the video's
        name, made safe for Windows. "I Am Not Responsible For Any Slurs..."
        becomes "I Am Not Responsible".

        Streams often share a long title prefix ("Doublelift | Ranked Day 1",
        "... Day 2"), and two of them must never land in one folder, so a
        shortened name gets a tag that tells them apart: the YouTube id when
        the name has one, otherwise a short code made from the full name.  #>
    param([string]$Stem, [int]$Length = 20)
    $safe = Get-SafeStem $Stem
    if ($safe.Length -le $Length) { return $safe }
    # Round brackets, not the square ones in the file names: PowerShell
    # reads [ ] in a folder path as a wildcard.
    $tag = (Get-YouTubeTag $safe).Replace('[', '(').Replace(']', ')')
    if (-not $tag) {
        $md5 = [System.Security.Cryptography.MD5]::Create()
        try {
            $hash = $md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($safe))
        } finally { $md5.Dispose() }
        $tag = '~' + (($hash[0..2] | ForEach-Object { $_.ToString('x2') }) -join '')
    }
    # Trimming can expose a trailing space or dot, which Windows drops.
    $head = Get-SafeStem (Get-TextHead $safe $Length)
    return ($head + ' ' + $tag)
}

function Get-OutputStem {
    <#  The video's name as used at the front of every file the app writes.
        A YouTube title can run to 150 characters, and Windows refuses paths
        past 260 - so a long name is cut to 80, keeping its [videoid].  #>
    param([string]$Stem, [int]$Length = 80)
    $safe = Get-SafeStem $Stem
    if ($safe.Length -le $Length) { return $safe }
    $tag = Get-YouTubeTag $safe
    if ($tag) {
        $head = Get-SafeStem (Get-TextHead $safe ($Length - $tag.Length - 1))
        return ($head + ' ' + $tag)
    }
    return (Get-SafeStem (Get-TextHead $safe $Length))
}

function Get-PieceFiles {
    <#  The pieces this app writes are named exactly <stem>_partNN.mp4.
        A loose "<stem>_part*.mp4" wildcard would also sweep up a user's own
        "Wedding_part2_edited.mp4" - and these lists get deleted - so match
        the exact shape and nothing else.

        -After only counts files written since the run began, so survivors of
        an earlier, longer run are never mistaken for this run's output.  #>
    param(
        [Parameter(Mandatory = $true)][string]$OutDir,
        [Parameter(Mandatory = $true)][string]$Stem,
        [Nullable[DateTime]]$After = $null,
        [string]$Ext = 'mp4'
    )
    $rx = '^' + [regex]::Escape($Stem) + '_part\d{2}\.' + [regex]::Escape($Ext) + '$'
    $hits = @(Get-ChildItem -LiteralPath $OutDir -Filter ($Stem + '_part*.' + $Ext) -ErrorAction SilentlyContinue |
        Where-Object { -not $_.PSIsContainer -and $_.Name -match $rx })
    if ($null -ne $After) {
        $hits = @($hits | Where-Object { $_.LastWriteTimeUtc -ge $After })
    }
    return @($hits | Sort-Object Name)
}

function New-ExportStagingDirectory {
    param([string]$Parent)
    $path = Join-Path $Parent ('.vsplit-' + [Guid]::NewGuid().ToString('N'))
    return (New-Item -ItemType Directory -Path $path -ErrorAction Stop).FullName
}

function Publish-Export {
    <# Move a file or directory on the same volume. Move is exclusive even
       when two windows try to publish the same name at the same instant. #>
    param([string]$Source, [string]$Destination, [switch]$Directory)
    $parent = Split-Path -Parent $Destination
    $name = [IO.Path]::GetFileName($Destination)
    $ext = ''
    if (-not $Directory) {
        $ext = [IO.Path]::GetExtension($name)
        $name = [IO.Path]::GetFileNameWithoutExtension($name)
    }
    $candidate = $Destination
    for ($n = 2; ; $n++) {
        try {
            if ($Directory) { [IO.Directory]::Move($Source, $candidate) }
            else { [IO.File]::Move($Source, $candidate) }
            return $candidate
        } catch [IO.IOException] {
            if (-not (Test-Path -LiteralPath $candidate) -or -not (Test-Path -LiteralPath $Source)) { throw }
        }
        $candidate = Join-Path $parent ('{0} ({1}){2}' -f $name, $n, $ext)
    }
}

function New-SplitProcess {
    <#  Starts ffmpeg and returns immediately; the caller polls
        Read-SplitProgress against the returned job.

        Nothing is re-encoded. "-c copy" moves the original video and audio
        packets into fresh containers, and the segment muxer snaps each
        requested cut to the next keyframe so pieces butt together with no
        gap and no overlap.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFmpeg,
        [Parameter(Mandatory = $true)]$Info,
        [Parameter(Mandatory = $true)][string]$OutDir,
        [Parameter(Mandatory = $true)][int]$Pieces,
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [ValidateSet('video', 'audio', 'both')][string]$Output = 'video'
    )

    if ($Pieces -lt 2) { throw 'Choose at least 2 pieces.' }
    if ($Output -ne 'video' -and -not $Info.HasAudio) {
        throw "This video has no sound, so there is no audio to save."
    }

    # Audio-only runs segment the soundtrack straight from the source. Audio
    # can be cut anywhere, so those pieces come out exactly even. "Both" cuts
    # the video here and takes each piece's audio out of it afterwards
    # (Export-PieceAudio), so the two sets line up exactly.
    $ext = 'mp4'
    $kind = 'video'
    if ($Output -eq 'audio') { $ext = $Info.AudioExt; $kind = 'audio' }

    $parent = Split-Path -Parent ([IO.Path]::GetFullPath($OutDir))
    [void][IO.Directory]::CreateDirectory($parent)
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

    # A run that was killed leaves its progress file behind; sweep old ones.
    $cutoff = [DateTime]::UtcNow.AddDays(-1)
    Get-ChildItem -LiteralPath $WorkDir -Filter 'progress_*.txt' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTimeUtc -lt $cutoff } |
        Remove-Item -Force -ErrorAction SilentlyContinue

    if (-not (Test-Path -LiteralPath $FFmpeg -PathType Leaf)) {
        throw "The video engine has gone missing. Close the app and open it again to reinstall it."
    }

    $stem = Get-OutputStem $Info.Stem
    # ffmpeg's segment muxer reads '%' in the output name as a format
    # specifier, so a file called "50% off promo.mp4" would make it refuse to
    # start. Doubling it up gives a single literal '%' in the real filename.
    # The pattern is only the file name - ffmpeg runs inside $OutDir - because
    # the folder is named after the video too, and may hold a '%' of its own.
    $pattern = $stem.Replace('%', '%%') + '_part%02d.' + $ext

    $cuts = @()
    for ($i = 1; $i -lt $Pieces; $i++) {
        $cuts += ([string]::Format([Globalization.CultureInfo]::InvariantCulture,
            '{0:F3}', ($Info.Duration * $i / $Pieces)))
    }

    # A per-run progress file, so two copies of the app never collide.
    $progressFile = Join-Path $WorkDir ('progress_' + [Guid]::NewGuid().ToString('N') + '.txt')

    $argList = @(
        '-hide_banner', '-nostdin', '-y',
        '-i', $Info.Path) + (Get-StreamMaps -Info $Info -Kind $kind) + @(
        '-c', 'copy',
        '-f', 'segment',
        '-segment_times', ($cuts -join ','),
        '-segment_start_number', '1',
        '-reset_timestamps', '1',
        '-avoid_negative_ts', 'make_zero',
        '-progress', $progressFile,
        '-loglevel', 'error',
        $pattern
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FFmpeg
    $psi.Arguments = ConvertTo-ArgString $argList
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $stage = New-ExportStagingDirectory $parent
    $psi.WorkingDirectory = $stage
    try { $proc = [System.Diagnostics.Process]::Start($psi) }
    catch { [IO.Directory]::Delete($stage); throw }

    # Drain stderr on a background task so a chatty ffmpeg can never fill the
    # pipe buffer and wedge itself.
    $errTask = $proc.StandardError.ReadToEndAsync()

    return [PSCustomObject]@{
        Process      = $proc
        ErrorTask    = $errTask
        ProgressFile = $progressFile
        OutDir       = $stage
        Destination  = $OutDir
        StagingDir   = $stage
        Stem         = $stem
        Pieces       = $Pieces
        Duration     = $Info.Duration
        StartedAt    = [DateTime]::UtcNow
        Output       = $Output
        Ext          = $ext                       # what ffmpeg is writing now
        AudioExt     = $Info.AudioExt
    }
}

function Read-SplitProgress {
    <#  How far ffmpeg has got. Safe to call while it is still writing.  #>
    param([Parameter(Mandatory = $true)]$Job)

    $seconds = 0.0
    if (Test-Path -LiteralPath $Job.ProgressFile) {
        try {
            $stream = [System.IO.File]::Open($Job.ProgressFile, 'Open', 'Read', 'ReadWrite')
            try {
                if ($stream.Length -gt 8192) {
                    [void]$stream.Seek(-8192, [System.IO.SeekOrigin]::End)
                }
                $reader = New-Object System.IO.StreamReader($stream)
                $text = $reader.ReadToEnd()
            } finally {
                $stream.Dispose()
            }
            $hits = [regex]::Matches($text, 'out_time_ms=(\d+)')
            if ($hits.Count -gt 0) {
                $seconds = [double]$hits[$hits.Count - 1].Groups[1].Value / 1000000.0
            }
        } catch {
            # Caught it mid-write; the next poll will pick it up.
        }
    }

    $pct = 0.0
    if ($Job.Duration -gt 0) {
        $pct = [Math]::Min(100.0, [Math]::Max(0.0, ($seconds / $Job.Duration) * 100.0))
    }

    $elapsed = ([DateTime]::UtcNow - $Job.StartedAt).TotalSeconds
    $eta = 0.0
    if ($pct -gt 1.0 -and $pct -lt 100.0) { $eta = ($elapsed / $pct) * (100.0 - $pct) }

    $piece = 1
    if ($Job.Duration -gt 0) {
        $per = $Job.Duration / $Job.Pieces
        $piece = [int][Math]::Min($Job.Pieces, [Math]::Floor($seconds / $per) + 1)
    }

    $running = $true
    try { $running = -not $Job.Process.HasExited } catch { $running = $false }

    return [PSCustomObject]@{
        Seconds = $seconds
        Percent = $pct
        Eta     = $eta
        Piece   = $piece
        Running = $running
    }
}

function Stop-SplitJob {
    param([Parameter(Mandatory = $true)]$Job, [switch]$CleanUp)
    try { if (-not $Job.Process.HasExited) { $Job.Process.Kill() } } catch { }
    try { $Job.Process.WaitForExit(5000) | Out-Null } catch { }
    Remove-SplitJob -Job $Job
}

function Remove-SplitJob {
    param([Parameter(Mandatory = $true)]$Job)
    if ($Job.StagingDir -and (Test-Path -LiteralPath $Job.StagingDir)) {
        foreach ($ext in @($Job.Ext, $Job.AudioExt) | Select-Object -Unique) {
            Get-PieceFiles -OutDir $Job.StagingDir -Stem $Job.Stem -Ext $ext |
                Remove-Item -Force -ErrorAction SilentlyContinue
        }
        try { [IO.Directory]::Delete($Job.StagingDir) } catch { }
    }
    try { Remove-Item -LiteralPath $Job.ProgressFile -Force -ErrorAction SilentlyContinue } catch { }
    try { $Job.Process.Dispose() } catch { }
}

function Get-SplitError {
    <#  Never blocks the window for long: if ffmpeg left a stderr handle open
        in a child process the task can hang forever, so it is given 3s.  #>
    param([Parameter(Mandatory = $true)]$Job)
    try {
        if ($Job.ErrorTask.Wait(3000)) { return ([string]$Job.ErrorTask.Result).Trim() }
        return ''
    } catch { return '' }
}

# ---------------------------------------------------------------------------
#  Checking the result
# ---------------------------------------------------------------------------

function Test-SplitResult {
    <#  Confirms every piece exists, is readable, and that together they add
        up to the original length.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFProbe,
        [Parameter(Mandatory = $true)]$Job,
        [scriptblock]$OnProgress = $null,
        [string]$Ext = ''
    )

    if (-not $Ext) { $Ext = $Job.Ext }
    $files = @(Get-PieceFiles -OutDir $Job.OutDir -Stem $Job.Stem -After $Job.StartedAt.AddSeconds(-5) -Ext $Ext)

    $rows = @()
    $total = 0.0
    $ok = $true

    $seen = 0
    foreach ($f in $files) {
        $seen++
        if ($OnProgress) { & $OnProgress $seen $files.Count }
        $d = 0.0
        try {
            $pieceInfo = Get-VideoInfo -FFProbe $FFProbe -Path $f.FullName
            $d = $pieceInfo.Duration
            $total += $d
        } catch {
            $ok = $false
        }
        $rows += [PSCustomObject]@{
            Name     = $f.Name
            Duration = $d
            Bytes    = [int64]$f.Length
            Text     = ('{0,-36}{1,10}{2,13}' -f $f.Name, (Format-HMS $d), (Format-Size $f.Length))
        }
    }

    $problems = @()
    if ($files.Count -ne $Job.Pieces) {
        $ok = $false
        $problems += ('Expected {0} .{1} pieces but found {2}.' -f $Job.Pieces, $Ext, $files.Count)
    }
    $drift = [Math]::Abs($total - $Job.Duration)
    if ($drift -gt 2.0) {
        $ok = $false
        $problems += ('The .{0} pieces add up to {1} but the original is {2}.' -f `
            $Ext, (Format-HMS $total), (Format-HMS $Job.Duration))
    }

    return [PSCustomObject]@{
        Ok       = $ok
        Rows     = $rows
        Count    = $files.Count
        Total    = $total
        Drift    = $drift
        Problems = $problems
    }
}

function Export-PieceAudio {
    <#  "Video + audio" on the Even pieces tab: copies the soundtrack out of
        each finished video piece into a matching audio file, so part03.m4a
        is exactly the sound of part03.mp4. Nothing is re-encoded and only the
        audio is read, so it is quick.

        Runs to completion, calling $OnProgress { param($n, $total) } often
        enough for the caller to keep its window painting. Returns a list of
        problems - empty when every piece worked.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFmpeg,
        [Parameter(Mandatory = $true)]$Job,
        [scriptblock]$OnProgress = $null
    )

    $files = @(Get-PieceFiles -OutDir $Job.OutDir -Stem $Job.Stem -After $Job.StartedAt.AddSeconds(-5) -Ext 'mp4')
    $problems = @()
    $n = 0
    foreach ($f in $files) {
        $n++
        if ($OnProgress) { & $OnProgress $n $files.Count }
        $out = Join-Path $Job.OutDir ([System.IO.Path]::GetFileNameWithoutExtension($f.Name) + '.' + $Job.AudioExt)
        $argList = @(
            '-hide_banner', '-nostdin', '-y',
            '-i', $f.FullName,
            '-map', '0:a:0', '-vn',
            '-c', 'copy',
            '-loglevel', 'error',
            $out
        )

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $FFmpeg
        $psi.Arguments = ConvertTo-ArgString $argList
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardError = $true
        $psi.WorkingDirectory = $Job.OutDir

        $proc = $null
        try {
            $proc = [System.Diagnostics.Process]::Start($psi)
            $errTask = $proc.StandardError.ReadToEndAsync()
            while (-not $proc.WaitForExit(100)) {
                if ($OnProgress) { & $OnProgress $n $files.Count }
            }
            $proc.WaitForExit()
            if ($proc.ExitCode -ne 0) {
                $why = ''
                try { if ($errTask.Wait(3000)) { $why = ([string]$errTask.Result).Trim() } } catch { }
                $line = ('Audio for {0} could not be saved.' -f $f.Name)
                if ($why) { $line = $line + ' ' + (($why -split "`r`n|`n")[0]) }
                $problems += $line
            }
        } catch {
            $problems += ('Audio for {0} could not be saved. {1}' -f $f.Name, $_.Exception.Message)
        } finally {
            if ($proc) { try { $proc.Dispose() } catch { } }
        }
    }
    return $problems
}

# ---------------------------------------------------------------------------
#  Checking downloads against their published SHA-256 checksums
# ---------------------------------------------------------------------------

function Get-WebText {
    <#  A small text file off the web, or '' if it can't be had.  #>
    param([string]$Url)
    $client = $null
    try {
        try {
            [Net.ServicePointManager]::SecurityProtocol =
                [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        } catch { }
        $client = New-Object System.Net.WebClient
        $client.Headers.Add('User-Agent', 'VideoSplitter')
        $client.Encoding = [System.Text.Encoding]::UTF8
        try { return [string]$client.DownloadString($Url) }
        catch [Net.WebException] { return [string]$client.DownloadString($Url) }
    } catch {
        return ''
    } finally {
        if ($client) { $client.Dispose() }
    }
}

function Find-Sha256 {
    <#  The SHA-256 for $FileName in a checksum list ("<hash>  <name>" per
        line), or a bare hash when $FileName is ''. '' if it isn't there.  #>
    param([string]$Text, [string]$FileName = '')
    if (-not $Text) { return '' }
    foreach ($line in ($Text -split "`r?`n")) {
        $m = [regex]::Match($line, '^\s*(?:sha256:)?([0-9a-fA-F]{64})(?:\s+\*?(.*))?\s*$')
        if (-not $m.Success) { continue }
        $name = $m.Groups[2].Value.Trim()
        if (-not $FileName -or -not $name -or $name -ieq $FileName -or $name.EndsWith('/' + $FileName)) {
            return $m.Groups[1].Value.ToLowerInvariant()
        }
    }
    return ''
}

function Test-Sha256 {
    <# Require a published digest before installing a downloaded dependency. #>
    param([string]$Path, [string]$Expected, [string]$What)
    if ($Expected -notmatch '^[0-9a-fA-F]{64}$') {
        throw ("Could not obtain a published SHA-256 checksum for {0}. Try again when the checksum service is available." -f $What)
    }
    $got = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($got -ne $Expected.ToLowerInvariant()) {
        throw ("The {0} download didn't match its published checksum, so it wasn't used. Please try again later." -f $What)
    }
}

# ---------------------------------------------------------------------------
#  First-run FFmpeg install
# ---------------------------------------------------------------------------

function Install-FFmpeg {
    <#  Downloads a small FFmpeg build into <AppRoot>\ffmpeg\bin.
        $OnProgress is invoked as { param($percent, $status) } so the caller
        can keep its window painting.  #>
    param(
        [Parameter(Mandatory = $true)][string]$AppRoot,
        [scriptblock]$OnProgress = $null
    )

    $report = {
        param([double]$p, [string]$s)
        if ($OnProgress) { & $OnProgress $p $s }
    }

    $target = Join-Path $AppRoot 'ffmpeg'
    $binDir = Join-Path $target 'bin'
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('vsplit_' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $zip = Join-Path $tmp 'ffmpeg.zip'

    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11
    } catch { }

    $downloaded = $false
    $lastError = ''

    foreach ($url in $script:FFmpegSources) {
        $client = $null
        $response = $null
        $out = $null
        try {
            & $report 0 'Connecting...'
            $client = New-Object System.Net.WebClient
            $client.Headers.Add('User-Agent', 'VideoSplitter')
            $response = $client.OpenRead($url)

            $length = 0
            try { $length = [int64]$client.ResponseHeaders['Content-Length'] } catch { $length = 0 }

            $out = [System.IO.File]::Create($zip)
            $buffer = New-Object byte[] 262144
            $sofar = [int64]0
            $nextReport = [int64]0
            while ($true) {
                $read = $response.Read($buffer, 0, $buffer.Length)
                if ($read -le 0) { break }
                $out.Write($buffer, 0, $read)
                $sofar += $read
                # The socket hands back small chunks, so report at most every
                # 512 KB - the caller repaints its window on each one.
                if ($sofar -ge $nextReport) {
                    $nextReport = $sofar + 524288
                    if ($length -gt 0) {
                        & $report (($sofar / $length) * 85.0) `
                            ('Downloading the video engine   {0} of {1}' -f (Format-Size $sofar), (Format-Size $length))
                    } else {
                        & $report 40 ('Downloading the video engine   {0}' -f (Format-Size $sofar))
                    }
                }
            }
            $out.Dispose(); $out = $null
            # gyan.dev publishes a .sha256 beside each build.
            if ($url -eq 'https://github.com/GyanD/codexffmpeg/releases/download/8.1.1/ffmpeg-8.1.1-essentials_build.zip') {
                # SHA-256 from the fixed 8.1.1 GitHub release asset.
                $sum = '6f58ce889f59c311410f7d2b18895b33c03456463486f3b1ebc93d97a0f54541'
            } else {
                $sum = Find-Sha256 (Get-WebText ($url + '.sha256'))
            }
            Test-Sha256 -Path $zip -Expected $sum -What 'video engine'
            $downloaded = $true
        } catch {
            $lastError = $_.Exception.Message
        } finally {
            if ($out) { $out.Dispose() }
            if ($response) { $response.Dispose() }
            if ($client) { $client.Dispose() }
        }
        if ($downloaded) { break }
    }

    if (-not $downloaded) {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        throw ("Couldn't download the video engine. Check your internet connection and try again." +
               "`r`n`r`nDetails: $lastError")
    }

    $copied = 0
    try {
        & $report 88 'Unpacking...'
        $extract = Join-Path $tmp 'x'
        New-Item -ItemType Directory -Force -Path $extract | Out-Null
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
            [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $extract)
        } catch {
            Expand-Archive -LiteralPath $zip -DestinationPath $extract -Force
        }

        & $report 95 'Installing...'
        New-Item -ItemType Directory -Force -Path $binDir | Out-Null
        foreach ($want in @((Get-ToolExeName 'ffmpeg'), (Get-ToolExeName 'ffprobe'))) {
            $hit = Get-ChildItem -LiteralPath $extract -Filter $want -Recurse -ErrorAction SilentlyContinue |
                Where-Object { -not $_.PSIsContainer } | Select-Object -First 1
            if ($hit) {
                Copy-Item -LiteralPath $hit.FullName -Destination (Join-Path $binDir $want) -Force
                $copied++
            }
        }
    } finally {
        # A failed unpack must not leave 100+ MB behind in the temp folder.
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    if ($copied -lt 2) {
        throw ("The download finished but didn't contain what was expected." +
               "`r`nTry again, or put ffmpeg.exe and ffprobe.exe into the app\ffmpeg\bin folder yourself.")
    }

    & $report 100 'Ready.'
    return (Get-FFTools -AppRoot $AppRoot)
}

# ===========================================================================
#  Cutting out ranges by timestamp
# ===========================================================================

function ConvertFrom-TimeText {
    <#  Turns what a person types into seconds. Accepts 90, 90.5, 1:30,
        1:02:03, 01:02:03.250 and 01:02:03,250. Returns $null if it can't
        make sense of it, so the caller can point at the offending row.  #>
    param([string]$Text)

    if ($null -eq $Text) { return $null }
    $t = $Text.Trim()
    if (-not $t) { return $null }

    # A comma is a decimal separator only where the rest of the text makes
    # that unambiguous: "1:02:03,250" yes, bare "1,30" no - that is somebody
    # writing a minute and a half, and guessing at it would be worse than
    # asking them to retype it.
    if ($t.Contains(':')) {
        $t = $t -replace ',(\d{1,3})$', '.$1'
    } elseif ($t.Contains(',')) {
        return $null
    }
    $t = $t -replace '(?i)\s*(sec|secs|seconds|s)$', ''
    $t = $t.Trim()
    if (-not $t) { return $null }

    if ($t.StartsWith('-')) { return $null }

    $parts = $t.Split(':')
    if ($parts.Count -gt 3) { return $null }

    $total = 0.0
    $inv = [Globalization.CultureInfo]::InvariantCulture
    for ($i = 0; $i -lt $parts.Count; $i++) {
        $piece = $parts[$i].Trim()
        if (-not $piece) { return $null }
        $val = 0.0
        if (-not [double]::TryParse($piece, [Globalization.NumberStyles]::AllowDecimalPoint, $inv, [ref]$val)) {
            return $null
        }
        if ($val -lt 0) { return $null }
        # Minutes and seconds may only run to 59 when a larger field follows.
        if ($i -lt ($parts.Count - 1) -and $i -gt 0 -and $val -ge 60) { return $null }
        if ($parts.Count -gt 1 -and $i -eq ($parts.Count - 1) -and $val -ge 60) { return $null }
        $total = ($total * 60) + $val
    }
    return $total
}

function Format-TimeText {
    <#  Seconds back to h:mm:ss or h:mm:ss.f for display.  #>
    param([double]$Seconds)
    if ($Seconds -lt 0) { $Seconds = 0 }

    # Round to a tenth first, so 3723.25 can't render as both ...03.2 and
    # ...03.3 depending on which half of the calculation you look at.
    $tenths = [int][Math]::Round($Seconds * 10, [MidpointRounding]::AwayFromZero)
    $whole = [int][Math]::Floor($tenths / 10)
    $frac = $tenths - ($whole * 10)

    $t = [TimeSpan]::FromSeconds($whole)
    $text = '{0}:{1:00}:{2:00}' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds
    if ($frac -gt 0) { $text += '.' + [string]$frac }
    return $text
}

function Get-KeyframeSpacing {
    <#  Roughly how far apart this file's keyframes are, from a sample of the
        first two minutes. That distance is the most lead-in a clip can carry.
        Returns $null when it can't tell.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFProbe,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $probeArgs = @(
        '-v', 'error',
        '-select_streams', 'v:0',
        '-skip_frame', 'nokey',
        '-show_entries', 'frame=pts_time,pkt_pts_time',
        '-of', 'csv=p=0',
        '-read_intervals', '%+120',
        $Path
    )

    $raw = $null
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $raw = & $FFProbe @probeArgs 2>$null } catch { } finally { $ErrorActionPreference = $prevPref }
    if (-not $raw) { return $null }

    $inv = [Globalization.CultureInfo]::InvariantCulture
    $times = @()
    foreach ($line in $raw) {
        foreach ($field in ([string]$line).Split(',')) {
            $v = 0.0
            if ([double]::TryParse($field.Trim(), [Globalization.NumberStyles]::Float, $inv, [ref]$v)) {
                $times += $v
                break
            }
        }
    }
    $times = @($times | Sort-Object)
    if ($times.Count -lt 3) { return $null }

    $gaps = @()
    for ($i = 1; $i -lt $times.Count; $i++) {
        $g = $times[$i] - $times[$i - 1]
        if ($g -gt 0.01) { $gaps += $g }
    }
    if ($gaps.Count -lt 2) { return $null }

    $sorted = @($gaps | Sort-Object)
    return $sorted[[int][Math]::Floor($sorted.Count / 2)]      # median
}

function New-ClipPlan {
    <#  Validates the rows the user typed and turns them into a work list.
        Returns @{ Clips = @(...); Errors = @(...) } - the caller shows the
        errors rather than starting a doomed run.  #>
    param(
        [Parameter(Mandatory = $true)]$Rows,        # objects with Start / End / Name
        [Parameter(Mandatory = $true)]$Info,
        [ValidateSet('video', 'audio', 'both')][string]$Output = 'video',
        [int]$StartNumber = 1
    )
    if ($StartNumber -lt 1) { $StartNumber = 1 }

    $clips = @()
    $errors = @()
    $n = 0
    $index = 0

    foreach ($row in $Rows) {
        $index++
        $startText = [string]$row.Start
        $endText = [string]$row.End
        $name = ''
        if ($row.PSObject.Properties['Name']) { $name = [string]$row.Name }

        if (-not $startText.Trim() -and -not $endText.Trim() -and -not $name.Trim()) { continue }

        $start = ConvertFrom-TimeText $startText
        $end = ConvertFrom-TimeText $endText

        if ($null -eq $start) {
            $errors += ("Row {0}: '{1}' isn't a time I understand." -f $index, $startText.Trim())
            continue
        }
        if ($null -eq $end) {
            $errors += ("Row {0}: '{1}' isn't a time I understand." -f $index, $endText.Trim())
            continue
        }
        if ($end -le $start) {
            $errors += ("Row {0}: the end time has to come after the start." -f $index)
            continue
        }
        if ($start -ge $Info.Duration) {
            $errors += ("Row {0}: {1} is past the end of the video ({2})." -f `
                $index, (Format-TimeText $start), (Format-TimeText $Info.Duration))
            continue
        }

        $trimmed = $false
        if ($end -gt $Info.Duration) { $end = $Info.Duration; $trimmed = $true }

        $n++
        $clips += [PSCustomObject]@{
            Number   = $n
            Row      = $index
            Start    = $start
            End      = $end
            Duration = $end - $start
            Label    = (Get-SafeStem -Stem (Get-TextHead $name.Trim() 40) -Fallback '')
            Trimmed  = $trimmed
            File     = ''              # the main file: .mp4, or audio when audio-only
            Audio    = ''              # the matching audio file, "both" only
        }
    }

    if ($clips.Count -eq 0 -and $errors.Count -eq 0) {
        $errors += 'Add at least one start and end time.'
    }
    if ($Output -ne 'video' -and -not $Info.HasAudio) {
        $errors = @('This video has no sound, so there is no audio to save.') + $errors
    }

    # Give every clip its filename now, so names are stable and unique.
    # -StartNumber carries on from clips an earlier run left in the folder.
    $stem = Get-OutputStem $Info.Stem
    foreach ($c in $clips) {
        $c.Number = $c.Number + $StartNumber - 1
        $base = '{0}_clip{1:00}' -f $stem, $c.Number
        if ($c.Label) { $base = $base + '_' + $c.Label }
        if ($Output -eq 'audio') {
            $c.File = $base + '.' + $Info.AudioExt
        } else {
            $c.File = $base + '.mp4'
        }
        if ($Output -eq 'both') { $c.Audio = $base + '.' + $Info.AudioExt }
    }

    return [PSCustomObject]@{ Clips = @($clips); Errors = @($errors) }
}

function Get-ClipConflicts {
    <#  The files a clip plan would write that are already in $OutDir.  #>
    param([Parameter(Mandatory = $true)]$Plan, [Parameter(Mandatory = $true)][string]$OutDir)
    $hits = @()
    if (-not (Test-Path -LiteralPath $OutDir -PathType Container)) { return $hits }
    foreach ($c in $Plan.Clips) {
        foreach ($name in @($c.File, $c.Audio)) {
            if ($name -and (Test-Path -LiteralPath (Join-Path $OutDir $name) -PathType Leaf)) { $hits += $name }
        }
    }
    return $hits
}

function Get-NextClipNumber {
    <#  One past the highest clip number already in $OutDir for this video,
        so a new run can be saved alongside an earlier one.  #>
    param([Parameter(Mandatory = $true)][string]$OutDir, [Parameter(Mandatory = $true)]$Info)
    $stem = Get-OutputStem $Info.Stem
    $rx = '^' + [regex]::Escape($stem) + '_clip(\d{2,})'
    $top = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $OutDir -Filter ($stem + '_clip*') -ErrorAction SilentlyContinue)) {
        $m = [regex]::Match($f.Name, $rx)
        if ($m.Success) { $top = [Math]::Max($top, [int]$m.Groups[1].Value) }
    }
    return ($top + 1)
}

function New-ClipJob {
    <#  Sets up a run. Clips are cut one at a time, so this holds the plan and
        the caller drives it with Start-NextClip / Read-ClipProgress.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFmpeg,
        [Parameter(Mandatory = $true)]$Info,
        [Parameter(Mandatory = $true)][string]$OutDir,
        [Parameter(Mandatory = $true)]$Clips,
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [ValidateSet('video', 'audio', 'both')][string]$Output = 'video'
    )

    if ($Output -ne 'video' -and -not $Info.HasAudio) {
        throw "This video has no sound, so there is no audio to save."
    }
    if (-not (Test-Path -LiteralPath $FFmpeg -PathType Leaf)) {
        throw "The video engine has gone missing. Close the app and open it again to reinstall it."
    }

    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

    $probe = Join-Path $OutDir ('.write_test_' + [Guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($probe, 'x')
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    } catch {
        throw "That folder can't be written to. Pick a different one:`r`n$OutDir"
    }

    $totalSeconds = 0.0
    foreach ($c in $Clips) { $totalSeconds += $c.Duration }

    # Clips from an earlier run are never swept away: each one is checked on
    # its own, so they can't confuse this run, and they are somebody's work.
    # (The window asks before a run would overwrite any of them.)
    $stale = @()

    return [PSCustomObject]@{
        Output       = $Output
        Stale        = $stale
        FFmpeg       = $FFmpeg
        Info         = $Info
        OutDir       = $OutDir
        WorkDir      = $WorkDir
        Clips        = @($Clips)
        Total        = @($Clips).Count
        TotalSeconds = $totalSeconds
        DoneSeconds  = 0.0
        Index        = -1                # index of the clip being cut
        Process      = $null
        ErrorTask    = $null
        ProgressFile = ''
        Results      = @()
        Failures     = @()
        StartedAt    = [DateTime]::UtcNow
        Cancelled    = $false
    }
}

function Start-NextClip {
    <#  Kicks off the next clip. Returns $false when there are none left.

        The recipe matters: "-ss <start>" before "-i" seeks fast, and because
        no -avoid_negative_ts is given, ffmpeg records where playback should
        really begin. The copied packets start at the keyframe before the
        requested point, but the clip PLAYS from the requested point, frame
        accurate, with nothing re-encoded. Adding -avoid_negative_ts make_zero
        here would throw that away and expose the lead-in.

        Audio files are cut differently. Many music players ignore that start
        marker, so audio is trimmed for real instead: a fast seek to a few
        seconds before the start, then a second "-ss" after the input that
        drops everything up to the exact start. Audio can be cut anywhere, so
        the file begins on the requested moment with nothing hidden in front.
        In "both" mode the same source is opened twice in one ffmpeg run - once
        for each recipe - so a clip and its audio come from a single pass.  #>
    param([Parameter(Mandatory = $true)]$Job)

    $Job.Index = $Job.Index + 1
    if ($Job.Index -ge $Job.Total) { return $false }

    $clip = $Job.Clips[$Job.Index]
    $out = Join-Path $Job.OutDir $clip.File
    # No pre-delete here: '-y' below overwrites anyway, and removing the file
    # first would destroy an earlier run's clip if ffmpeg failed to start.

    $progressFile = Join-Path $Job.WorkDir ('clip_' + [Guid]::NewGuid().ToString('N') + '.txt')
    $inv = [Globalization.CultureInfo]::InvariantCulture

    $start = [string]::Format($inv, '{0:F3}', $clip.Start)
    $length = [string]::Format($inv, '{0:F3}', $clip.Duration)
    # Audio recipe: land up to 5s early, then trim forward to the exact start.
    $preRoll = [Math]::Min(5.0, $clip.Start)
    $audioSeek = [string]::Format($inv, '{0:F3}', ($clip.Start - $preRoll))
    $audioTrim = [string]::Format($inv, '{0:F3}', $preRoll)

    $argList = @('-hide_banner', '-nostdin', '-y')
    if ($Job.Output -eq 'audio') {
        $argList += @(
            '-ss', $audioSeek, '-i', $Job.Info.Path,
            '-ss', $audioTrim, '-t', $length) + (Get-StreamMaps -Info $Job.Info -Kind 'audio') + @(
            '-c', 'copy',
            '-progress', $progressFile, '-loglevel', 'error',
            $out)
    } else {
        $argList += @('-ss', $start, '-i', $Job.Info.Path)
        if ($Job.Output -eq 'both') { $argList += @('-ss', $audioSeek, '-i', $Job.Info.Path) }
        $argList += @('-t', $length) + (Get-StreamMaps -Info $Job.Info -Kind 'video') + @(
            '-c', 'copy',
            '-progress', $progressFile, '-loglevel', 'error',
            $out)
        if ($Job.Output -eq 'both') {
            # Second output takes its audio from the second input (1:a:0).
            $argList += @(
                '-ss', $audioTrim, '-t', $length,
                '-map', '1:a:0', '-vn', '-c', 'copy',
                (Join-Path $Job.OutDir $clip.Audio))
        }
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Job.FFmpeg
    $psi.Arguments = ConvertTo-ArgString $argList
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $Job.OutDir

    $Job.Process = [System.Diagnostics.Process]::Start($psi)
    $Job.ErrorTask = $Job.Process.StandardError.ReadToEndAsync()
    $Job.ProgressFile = $progressFile

    # ffmpeg is definitely running now, so the leftovers noted when the job was
    # created can safely go.
    if ($Job.Index -eq 0) {
        foreach ($old in $Job.Stale) {
            Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue
        }
    }
    return $true
}

function Read-ClipProgress {
    <#  Progress across the whole run, weighted by clip length.  #>
    param([Parameter(Mandatory = $true)]$Job)

    $inClip = 0.0
    if ($Job.ProgressFile -and (Test-Path -LiteralPath $Job.ProgressFile)) {
        try {
            $stream = [System.IO.File]::Open($Job.ProgressFile, 'Open', 'Read', 'ReadWrite')
            try {
                if ($stream.Length -gt 8192) { [void]$stream.Seek(-8192, [System.IO.SeekOrigin]::End) }
                $reader = New-Object System.IO.StreamReader($stream)
                $text = $reader.ReadToEnd()
            } finally { $stream.Dispose() }
            $hits = [regex]::Matches($text, 'out_time_ms=(\d+)')
            if ($hits.Count -gt 0) {
                $inClip = [double]$hits[$hits.Count - 1].Groups[1].Value / 1000000.0
            }
        } catch { }
    }

    $clip = $null
    if ($Job.Index -ge 0 -and $Job.Index -lt $Job.Total) { $clip = $Job.Clips[$Job.Index] }
    if ($clip -and $inClip -gt $clip.Duration) { $inClip = $clip.Duration }

    $pct = 0.0
    if ($Job.TotalSeconds -gt 0) {
        $pct = [Math]::Min(100.0, [Math]::Max(0.0,
            (($Job.DoneSeconds + $inClip) / $Job.TotalSeconds) * 100.0))
    }

    $elapsed = ([DateTime]::UtcNow - $Job.StartedAt).TotalSeconds
    $eta = 0.0
    if ($pct -gt 1.0 -and $pct -lt 100.0) { $eta = ($elapsed / $pct) * (100.0 - $pct) }

    $running = $false
    if ($Job.Process) {
        try { $running = -not $Job.Process.HasExited } catch { $running = $false }
    }

    return [PSCustomObject]@{
        Percent = $pct
        Eta     = $eta
        Number  = [Math]::Min($Job.Total, $Job.Index + 1)
        Running = $running
    }
}

function Get-ClipLeadIn {
    <#  How much footage sits in front of the point the clip plays from -
        copied so the first frame has something to build on, and normally
        hidden by the file's own start marker.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFProbe,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $probeArgs = @(
        '-v', 'error', '-select_streams', 'v:0',
        '-show_entries', 'packet=pts_time',
        '-of', 'csv=p=0', '-read_intervals', '%+1', $Path
    )
    $raw = $null
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $raw = & $FFProbe @probeArgs 2>$null } catch { } finally { $ErrorActionPreference = $prevPref }
    if (-not $raw) { return 0.0 }

    $inv = [Globalization.CultureInfo]::InvariantCulture
    $lowest = 0.0
    foreach ($line in $raw) {
        $v = 0.0
        if ([double]::TryParse(([string]$line).Trim(), [Globalization.NumberStyles]::Float, $inv, [ref]$v)) {
            if ($v -lt $lowest) { $lowest = $v }
        }
    }
    return [Math]::Round([Math]::Abs($lowest), 2)
}

function Complete-Clip {
    <#  Records how the clip that just finished turned out, and rolls the
        progress bookkeeping forward.  #>
    param(
        [Parameter(Mandatory = $true)]$Job,
        [Parameter(Mandatory = $true)][string]$FFProbe
    )

    if ($Job.Index -lt 0 -or $Job.Index -ge $Job.Total) { return }
    $clip = $Job.Clips[$Job.Index]
    $path = Join-Path $Job.OutDir $clip.File

    $exit = -1
    try { $Job.Process.WaitForExit(10000) | Out-Null; $exit = $Job.Process.ExitCode } catch { }

    # Read THIS clip's stderr now. The single ErrorTask slot gets overwritten
    # by the next clip, so leaving it to the end would report the wrong one.
    $stderr = ''
    try {
        if ($Job.ErrorTask -and $Job.ErrorTask.Wait(3000)) {
            $stderr = ([string]$Job.ErrorTask.Result).Trim()
        }
    } catch { }

    $ok = $false
    $actual = 0.0
    $bytes = 0
    $lead = 0.0

    if ($exit -eq 0 -and (Test-Path -LiteralPath $path -PathType Leaf)) {
        try {
            $pieceInfo = Get-VideoInfo -FFProbe $FFProbe -Path $path
            $actual = $pieceInfo.Duration
            $bytes = $pieceInfo.SizeBytes
            $lead = Get-ClipLeadIn -FFProbe $FFProbe -Path $path
            # Half a second of slack: the last frame lands where it lands.
            $ok = ([Math]::Abs($actual - $clip.Duration) -le 0.5)
        } catch { $ok = $false }
    }

    # "Both": the matching audio file has to be there and the right length too.
    $audioActual = 0.0
    $audioBytes = 0
    if ($ok -and $clip.Audio) {
        $audioPath = Join-Path $Job.OutDir $clip.Audio
        $ok = $false
        if (Test-Path -LiteralPath $audioPath -PathType Leaf) {
            try {
                $audioInfo = Get-VideoInfo -FFProbe $FFProbe -Path $audioPath
                $audioActual = $audioInfo.Duration
                $audioBytes = $audioInfo.SizeBytes
                $ok = ([Math]::Abs($audioActual - $clip.Duration) -le 0.5)
            } catch { $ok = $false }
        }
        if (-not $ok) { $actual = $audioActual }
    }

    if (-not $ok) {
        $why = "the video engine reported an error"
        if ($exit -eq 0 -and $actual -gt 0) {
            $why = ('it came out {0} instead of {1}' -f (Format-HMS $actual), (Format-HMS $clip.Duration))
        } elseif ($exit -eq 0) {
            $why = 'nothing was written'
        }
        $line = ('Clip {0} ({1} to {2}): {3}.' -f `
            $clip.Number, (Format-TimeText $clip.Start), (Format-TimeText $clip.End), $why)
        if ($stderr) { $line = $line + ' ' + (($stderr -split "`r`n|`n")[0]) }
        $Job.Failures += $line
    }

    $Job.Results += [PSCustomObject]@{
        Number   = $clip.Number
        Name     = $clip.File
        Start    = $clip.Start
        End      = $clip.End
        Asked    = $clip.Duration
        Actual   = $actual
        Bytes    = $bytes
        LeadIn   = $lead
        Trimmed  = $clip.Trimmed
        Ok       = $ok
        Audio    = $clip.Audio
        AudioLen = $audioActual
        AudioBytes = $audioBytes
    }

    $Job.DoneSeconds = $Job.DoneSeconds + $clip.Duration

    try { Remove-Item -LiteralPath $Job.ProgressFile -Force -ErrorAction SilentlyContinue } catch { }
    try { $Job.Process.Dispose() } catch { }
    $Job.Process = $null
    $Job.ErrorTask = $null
    $Job.ProgressFile = ''
}

function Format-Fit {
    <#  Trims a name to a fixed width so the columns stay lined up.  #>
    param([string]$Text, [int]$Width)
    if ($null -eq $Text) { $Text = '' }
    if ($Text.Length -le $Width) { return $Text }
    return $Text.Substring(0, $Width - 3) + '...'
}

function Format-ClipRow {
    param([Parameter(Mandatory = $true)]$Result)
    $range = '{0} - {1}' -f (Format-TimeText $Result.Start), (Format-TimeText $Result.End)
    $note = ''
    if (-not $Result.Ok) { $note = '   FAILED' }
    elseif ($Result.Trimmed) { $note = '   (end of video)' }
    elseif ($Result.LeadIn -ge 0.05) { $note = ('   +{0:N1}s lead-in' -f $Result.LeadIn) }
    $lines = @(('{0,-40}{1,-22}{2,7}{3,11}{4}' -f `
        (Format-FileFit $Result.Name 39), $range, (Format-HMS $Result.Actual),
        (Format-Size $Result.Bytes), $note))
    # "Both": the audio file gets its own line under its clip.
    if ($Result.Ok -and $Result.Audio) {
        $lines += ('{0,-40}{1,-22}{2,7}{3,11}' -f `
            (Format-FileFit $Result.Audio 39), $range, (Format-HMS $Result.AudioLen),
            (Format-Size $Result.AudioBytes))
    }
    return $lines
}

function Format-FileFit {
    <#  Like Format-Fit, but a shortened filename keeps its extension, so a
        clip's .mp4 and .m4a can still be told apart.  #>
    param([string]$Name, [int]$Width)
    if ($null -eq $Name) { $Name = '' }
    if ($Name.Length -le $Width) { return $Name }
    $ext = [System.IO.Path]::GetExtension($Name)
    if ($ext.Length -ge ($Width - 6)) { return (Format-Fit $Name $Width) }
    return $Name.Substring(0, $Width - 3 - $ext.Length) + '...' + $ext
}

function ConvertFrom-PastedRows {
    <#  Turns whatever is on the clipboard into Start / End / Name rows.
        Copes with Excel columns (tabs), CSV, and plain lines like
        "0:10 - 0:25 Opening remarks" or "0:10 to 0:25".  #>
    param([string]$Text, [double]$Duration = 0)

    $rows = @()
    $script:LastPasteSkipped = 0
    if (-not $Text) { return $rows }

    foreach ($rawLine in ($Text -split "`r`n|`n|`r")) {
        # Word processors and YouTube descriptions turn "-" into an en or em
        # dash (or a minus sign); all of them mean "to" here.
        $line = ($rawLine -replace '[\u2010-\u2015\u2212]', '-').Trim()
        if (-not $line) { continue }

        $fields = $null
        if ($line.Contains("`t")) {
            $fields = @($line -split "`t")
        } elseif ($line.Contains(',') -and (ConvertFrom-TimeText ($line -split ',')[0]) -ne $null) {
            $fields = @($line -split ',')
        }

        if ($null -eq $fields) {
            # "0:10 - 0:25 Opening"  /  "0:10 to 0:25"  /  "0:10 0:25 Opening"
            $m = [regex]::Match($line,
                '^\s*(\S+?)\s*(?:-|to|until|through|\s)\s*(\S+)\s*(.*)$',
                [Text.RegularExpressions.RegexOptions]::IgnoreCase)
            if (-not $m.Success) { $script:LastPasteSkipped++; continue }
            $fields = @($m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value)
        }

        $get = {
            param($i)
            if ($fields.Count -gt $i) { return ([string]$fields[$i]).Trim() }
            return ''
        }

        $start = & $get 0
        $end = & $get 1
        $name = & $get 2
        if ($fields.Count -gt 3) {
            $name = (($fields[2..($fields.Count - 1)]) -join ' ').Trim()
        }

        # Skip a header row like "Start | End | Name"
        $startOk = $null -ne (ConvertFrom-TimeText $start)
        $endOk = $null -ne (ConvertFrom-TimeText $end)
        if (-not $startOk -and -not $endOk) {
            continue
        }

        # A chapter line - "1:23 Baron fight", or "1:23 - Baron fight" - has a
        # start and a name but no end. Its end is filled in below.
        $open = $false
        if ($startOk -and -not $endOk -and $end -notmatch '^[\d:.,]+$') {
            $name = (($end + ' ' + $name).Trim() -replace '^[-|:]\s*', '').Trim()
            $end = ''
            $open = $true
        }

        $rows += [PSCustomObject]@{ Start = $start; End = $end; Name = $name; Open = $open }
    }

    # Chapters run until the next one starts, the last one to the end.
    for ($i = 0; $i -lt $rows.Count; $i++) {
        if (-not $rows[$i].Open) { continue }
        if ($i + 1 -lt $rows.Count) {
            $rows[$i].End = $rows[$i + 1].Start
        } elseif ($Duration -gt 0) {
            $rows[$i].End = Format-TimeText $Duration
        }
    }
    return @($rows | ForEach-Object { [PSCustomObject]@{ Start = $_.Start; End = $_.End; Name = $_.Name } })
}

function Stop-ClipJob {
    <#  -CleanUp removes only the clip that was mid-write. Clips that already
        finished are perfectly good files and are left where they are.  #>
    param([Parameter(Mandatory = $true)]$Job, [switch]$CleanUp)
    $Job.Cancelled = $true
    try { if ($Job.Process -and -not $Job.Process.HasExited) { $Job.Process.Kill() } } catch { }
    try { if ($Job.Process) { $Job.Process.WaitForExit(5000) | Out-Null } } catch { }
    if ($CleanUp -and $Job.Index -ge 0 -and $Job.Index -lt $Job.Total) {
        $current = $Job.Clips[$Job.Index]
        foreach ($name in @($current.File, $current.Audio)) {
            if (-not $name) { continue }
            $partial = Join-Path $Job.OutDir $name
            if (Test-Path -LiteralPath $partial) {
                Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
            }
        }
    }
    Remove-ClipJob -Job $Job
}

function Remove-ClipJob {
    param([Parameter(Mandatory = $true)]$Job)
    try {
        if ($Job.ProgressFile) {
            Remove-Item -LiteralPath $Job.ProgressFile -Force -ErrorAction SilentlyContinue
        }
    } catch { }
    try { if ($Job.Process) { $Job.Process.Dispose() } } catch { }
    $Job.Process = $null
}

function Get-ClipError {
    param([Parameter(Mandatory = $true)]$Job)
    try {
        if ($Job.ErrorTask -and $Job.ErrorTask.Wait(3000)) {
            return ([string]$Job.ErrorTask.Result).Trim()
        }
        return ''
    } catch { return '' }
}

# ===========================================================================
#  Vertical 9:16 copies, for Shorts, TikTok and Reels
#  The one feature that re-encodes: turning a wide picture tall can't be
#  done by copying. 1080 x 1920 H.264 + AAC, which every phone app takes.
#    crop   fills the frame by cutting the sides (choose which part to keep)
#    blur   the whole picture, on a blurred, zoomed copy of itself
#    bars   the whole picture, with black above and below
# ===========================================================================

function Get-VerticalGraph {
    <#  The ffmpeg filter graph for a style. $Position is where the crop
        sits, 0 (left edge) to 1 (right edge).  #>
    param([string]$Style = 'crop', [double]$Position = 0.5)
    $pos = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.###}',
        [Math]::Max(0.0, [Math]::Min(1.0, $Position)))
    # Convert non-square pixels to display geometry before cropping or fitting.
    $inputFilter = "[0:v:0]scale=w='max(2,2*round(iw*if(gt(sar,0),sar,1)/2))':h=ih,setsar=1,"
    switch ($Style) {
        'blur' {
            # The background is blurred small, then scaled up: same look, a
            # fraction of the work.
            return ($inputFilter + 'split=2[bg][fg];' +
                '[bg]scale=270:480:force_original_aspect_ratio=increase,crop=270:480,boxblur=10:2,scale=1080:1920[bgb];' +
                '[fg]scale=1080:1920:force_original_aspect_ratio=decrease:force_divisible_by=2[fgs];' +
                '[bgb][fgs]overlay=(W-w)/2:(H-h)/2,setsar=1[v]')
        }
        'bars' {
            return ($inputFilter + 'scale=1080:1920:force_original_aspect_ratio=decrease:force_divisible_by=2,' +
                'pad=1080:1920:(ow-iw)/2:(oh-ih)/2:color=black,setsar=1[v]')
        }
    }
    return ($inputFilter + "crop=w='min(iw,ih*9/16)':h='min(ih,iw*16/9)':x='(iw-ow)*" + $pos +
        "':y='(ih-oh)/2',scale=1080:1920,setsar=1[v]")
}

function Read-ProgressSeconds {
    <#  How far an ffmpeg run has got, from its -progress file. 0 if unknown.  #>
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return 0.0 }
    try {
        $stream = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        try {
            if ($stream.Length -gt 8192) { [void]$stream.Seek(-8192, [System.IO.SeekOrigin]::End) }
            $text = (New-Object System.IO.StreamReader($stream)).ReadToEnd()
        } finally { $stream.Dispose() }
        $hits = [regex]::Matches($text, 'out_time_ms=(\d+)')
        if ($hits.Count -gt 0) { return [double]$hits[$hits.Count - 1].Groups[1].Value / 1000000.0 }
    } catch { }
    return 0.0
}

function New-VerticalJob {
    <#  Plans a run over one or more videos. $OutDir '' saves each copy next
        to its video. $Start / $End (seconds, $End 0 = to the end) only apply
        to a single video. $Quality: 'fast' or 'best'.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFmpeg,
        [Parameter(Mandatory = $true)][string]$FFProbe,
        [Parameter(Mandatory = $true)][string[]]$Inputs,
        [ValidateSet('crop', 'blur', 'bars')][string]$Style = 'crop',
        [double]$Position = 0.5,
        [ValidateSet('fast', 'best')][string]$Quality = 'fast',
        [string]$OutDir = '',
        [double]$Start = 0,
        [double]$End = 0,
        [Parameter(Mandatory = $true)][string]$WorkDir
    )
    if (-not (Test-Path -LiteralPath $FFmpeg -PathType Leaf)) {
        throw "The video engine has gone missing. Close the app and open it again to reinstall it."
    }
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    if ($OutDir) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }
    $items = @()
    $total = 0.0
    foreach ($p in $Inputs) {
        $info = Get-VideoInfo -FFProbe $FFProbe -Path $p
        if ($info.Width -le 0) { throw ("This file has no picture to turn vertical:`r`n" + $info.Name) }
        $s = 0.0
        $len = $info.Duration
        if ($Inputs.Count -eq 1 -and ($Start -gt 0 -or $End -gt 0)) {
            $e = $info.Duration
            if ($End -gt 0) { $e = [Math]::Min($End, $info.Duration) }
            if ($Start -ge $e) { throw 'The end time has to come after the start, inside the video.' }
            $s = $Start
            $len = $e - $s
        }
        $dir = $OutDir
        if (-not $dir) { $dir = Split-Path -Parent $info.Path }
        $base = (Get-OutputStem $info.Stem) + '_vertical'
        if ($s -gt 0 -or $len -lt $info.Duration - 0.5) { $base += '_' + (Format-MomentStamp $s) }
        $out = Join-Path $dir ($base + '.mp4')
        $items += [PSCustomObject]@{ Info = $info; Start = $s; Length = $len; Out = $out; Pending = ''; Ok = $false; Actual = 0.0; Bytes = 0; Error = '' }
        $total += $len
    }
    $crf = '21'; $preset = 'veryfast'
    if ($Quality -eq 'best') { $crf = '18'; $preset = 'slow' }
    return [PSCustomObject]@{
        FFmpeg = $FFmpeg; FFProbe = $FFProbe; WorkDir = $WorkDir
        Graph = (Get-VerticalGraph -Style $Style -Position $Position); Crf = $crf; Preset = $preset
        Items = $items; Total = $items.Count; TotalSeconds = $total; DoneSeconds = 0.0
        Index = -1; Process = $null; ErrorTask = $null; ProgressFile = ''
        StartedAt = [DateTime]::UtcNow
    }
}

function Start-NextVertical {
    <#  Starts the next video. Returns $false when there are none left.  #>
    param([Parameter(Mandatory = $true)]$Job)
    $Job.Index = $Job.Index + 1
    if ($Job.Index -ge $Job.Total) { return $false }
    $it = $Job.Items[$Job.Index]
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $Job.ProgressFile = Join-Path $Job.WorkDir ('vertical_' + [Guid]::NewGuid().ToString('N') + '.txt')
    $it.Pending = Join-Path (Split-Path -Parent $it.Out) ('.vsplit-' + [Guid]::NewGuid().ToString('N') + '.mp4')
    $argList = @('-hide_banner', '-nostdin', '-n')
    # Seeking before the input is exact when the picture is re-encoded.
    if ($it.Start -gt 0) { $argList += @('-ss', [string]::Format($inv, '{0:F3}', $it.Start)) }
    $argList += @('-i', $it.Info.Path,
        '-t', [string]::Format($inv, '{0:F3}', $it.Length),
        '-filter_complex', $Job.Graph,
        '-map', '[v]')
    if ($it.Info.HasAudio) { $argList += @('-map', '0:a:0', '-c:a', 'aac', '-b:a', '192k') }
    $argList += @('-c:v', 'libx264', '-preset', $Job.Preset, '-crf', $Job.Crf, '-pix_fmt', 'yuv420p',
        '-movflags', '+faststart',
        '-progress', $Job.ProgressFile, '-loglevel', 'error', $it.Pending)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Job.FFmpeg
    $psi.Arguments = ConvertTo-ArgString $argList
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $Job.WorkDir
    $Job.Process = [System.Diagnostics.Process]::Start($psi)
    $Job.ErrorTask = $Job.Process.StandardError.ReadToEndAsync()
    return $true
}

function Read-VerticalProgress {
    param([Parameter(Mandatory = $true)]$Job)
    $inItem = Read-ProgressSeconds $Job.ProgressFile
    if ($Job.Index -ge 0 -and $Job.Index -lt $Job.Total) {
        $inItem = [Math]::Min($inItem, $Job.Items[$Job.Index].Length)
    }
    $pct = 0.0
    if ($Job.TotalSeconds -gt 0) {
        $pct = [Math]::Min(100.0, [Math]::Max(0.0, (($Job.DoneSeconds + $inItem) / $Job.TotalSeconds) * 100.0))
    }
    $elapsed = ([DateTime]::UtcNow - $Job.StartedAt).TotalSeconds
    $eta = 0.0
    if ($pct -gt 1.0 -and $pct -lt 100.0) { $eta = ($elapsed / $pct) * (100.0 - $pct) }
    $running = $false
    if ($Job.Process) { try { $running = -not $Job.Process.HasExited } catch { $running = $false } }
    return [PSCustomObject]@{ Percent = $pct; Eta = $eta; Number = [Math]::Min($Job.Total, $Job.Index + 1); Running = $running }
}

function Complete-Vertical {
    <#  Records how the video that just finished turned out.  #>
    param([Parameter(Mandatory = $true)]$Job)
    if ($Job.Index -lt 0 -or $Job.Index -ge $Job.Total) { return }
    $it = $Job.Items[$Job.Index]
    $exit = -1
    try { $Job.Process.WaitForExit(10000) | Out-Null; $exit = $Job.Process.ExitCode } catch { }
    $err = ''
    try { if ($Job.ErrorTask -and $Job.ErrorTask.Wait(3000)) { $err = ([string]$Job.ErrorTask.Result).Trim() } } catch { }
    if ($exit -eq 0 -and (Test-Path -LiteralPath $it.Pending -PathType Leaf)) {
        try {
            $vi = Get-VideoInfo -FFProbe $Job.FFProbe -Path $it.Pending
            $it.Actual = $vi.Duration
            $it.Bytes = $vi.SizeBytes
            $it.Ok = ([Math]::Abs($vi.Duration - $it.Length) -le 1.0)
            if (-not $it.Ok) { $it.Error = ('it came out {0} instead of {1}' -f (Format-HMS $vi.Duration), (Format-HMS $it.Length)) }
            if ($it.Ok) { $it.Out = Publish-Export -Source $it.Pending -Destination $it.Out }
        } catch { $it.Ok = $false; $it.Error = $_.Exception.Message }
    } else {
        $it.Error = 'the video engine reported an error'
        if ($err) { $it.Error += ': ' + (($err -split "`r`n|`n")[0]) }
    }
    if (-not $it.Ok) { Remove-Item -LiteralPath $it.Pending -Force -ErrorAction SilentlyContinue }
    $it.Pending = ''
    $Job.DoneSeconds = $Job.DoneSeconds + $it.Length
    Remove-Item -LiteralPath $Job.ProgressFile -Force -ErrorAction SilentlyContinue
    try { $Job.Process.Dispose() } catch { }
    $Job.Process = $null
    $Job.ErrorTask = $null
    $Job.ProgressFile = ''
}

function Stop-VerticalJob {
    <#  Stops the run; the half-made copy is deleted, finished ones kept.  #>
    param([Parameter(Mandatory = $true)]$Job)
    try { if ($Job.Process -and -not $Job.Process.HasExited) { $Job.Process.Kill() } } catch { }
    try { if ($Job.Process) { $Job.Process.WaitForExit(5000) | Out-Null; $Job.Process.Dispose() } } catch { }
    $Job.Process = $null
    if ($Job.Index -ge 0 -and $Job.Index -lt $Job.Total -and $Job.Items[$Job.Index].Pending) {
        Remove-Item -LiteralPath $Job.Items[$Job.Index].Pending -Force -ErrorAction SilentlyContinue
    }
    if ($Job.ProgressFile) { Remove-Item -LiteralPath $Job.ProgressFile -Force -ErrorAction SilentlyContinue }
}
