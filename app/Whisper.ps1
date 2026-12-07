# ============================================================================
#  Whisper.ps1 - turning speech into text, free and on this PC. No UI.
#
#  Uses whisper.cpp, a standalone Windows program (no Python), downloaded on
#  first use into app\whisper\ along with the chosen speech model.
#
#  The sound is converted to 16 kHz mono WAV in 30-minute chunks, each chunk
#  is transcribed in turn, and the timestamps are shifted back into place.
#  Chunks keep memory use flat on a six-hour stream and give steady progress.
#
#  Output, beside the video or audio file:
#    <name>.transcript.srt     subtitles
#    <name>.transcript.txt     [h:mm:ss] text, one line per segment
#    <name>.transcript.json    segments, read by the Best moments tab
#
#  Written for Windows PowerShell 5.1.
# ============================================================================

# --- where whisper.cpp comes from ------------------------------------------
# The newest release that carries the Windows x64 CPU build is looked up on
# GitHub first. These are the fallbacks if that lookup fails (checked Dec 2026:
# the v1.9.x tags themselves no longer carry Windows binaries, the bNNNN
# builds do).
$script:WhisperZipName = 'whisper-bin-x64.zip'
$script:WhisperReleasesApi = 'https://api.github.com/repos/ggml-org/whisper.cpp/releases?per_page=20'
$script:WhisperZipFallbacks = @(
    'https://github.com/ggml-org/whisper.cpp/releases/download/b5454/whisper-bin-x64.zip',
    'https://github.com/ggml-org/whisper.cpp/releases/download/v1.9.2/whisper-bin-x64.zip'
)
$script:WhisperModelBase = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/'

# Speed factor = rough processing time per second of audio on an 8-thread
# CPU. Balanced works out at about 1-2 hours for 6 hours of audio.
$script:WhisperModels = [ordered]@{
    fast     = [PSCustomObject]@{ Key = 'fast';     Name = 'Fast';     Model = 'base.en';   File = 'ggml-base.en.bin';   SizeMB = 148;  Factor = 0.08 }
    balanced = [PSCustomObject]@{ Key = 'balanced'; Name = 'Balanced'; Model = 'small.en';  File = 'ggml-small.en.bin';  SizeMB = 488;  Factor = 0.25 }
    accurate = [PSCustomObject]@{ Key = 'accurate'; Name = 'Accurate'; Model = 'medium.en'; File = 'ggml-medium.en.bin'; SizeMB = 1530; Factor = 0.70 }
}

$script:WhisperChunkSeconds = 1800

# ---------------------------------------------------------------------------
#  Finding and installing whisper.cpp and its models
# ---------------------------------------------------------------------------

function Get-WhisperDir {
    param([Parameter(Mandatory = $true)][string]$AppRoot)
    return (Join-Path $AppRoot 'whisper')
}

function Find-WhisperCli {
    <#  whisper-cli.exe anywhere under app\whisper, or $null. Its DLLs sit
        beside it, so it is run from where it is.  #>
    param([Parameter(Mandatory = $true)][string]$AppRoot)
    $dir = Get-WhisperDir $AppRoot
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    $hit = Get-ChildItem -LiteralPath $dir -Filter (Get-ToolExeName 'whisper-cli') -Recurse -ErrorAction SilentlyContinue |
        Where-Object { -not $_.PSIsContainer } | Select-Object -First 1
    if ($hit) { return $hit.FullName }
    return $null
}

function Get-WhisperModelPath {
    param([Parameter(Mandatory = $true)][string]$AppRoot, [Parameter(Mandatory = $true)][string]$Key)
    $m = $script:WhisperModels[$Key]
    return (Join-Path (Join-Path (Get-WhisperDir $AppRoot) 'models') $m.File)
}

function Test-WhisperModel {
    param([Parameter(Mandatory = $true)][string]$AppRoot, [Parameter(Mandatory = $true)][string]$Key)
    $p = Get-WhisperModelPath -AppRoot $AppRoot -Key $Key
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
    # A model cut short by a dropped connection is far smaller than it should be.
    $want = $script:WhisperModels[$Key].SizeMB * 1MB * 0.9
    return ((Get-Item -LiteralPath $p).Length -ge $want)
}

function Save-WebFile {
    <#  Downloads $Url to $Target through a .part file. $OnProgress is called
        as { param($sofar, $length) } at most every 512 KB; $ShouldStop is
        asked { } the same often and returning $true abandons the download.
        Returns $true when finished, $false when stopped. Throws on failure.  #>
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$Target,
        [scriptblock]$OnProgress = $null,
        [scriptblock]$ShouldStop = $null
    )
    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11
    } catch { }

    $tmp = $Target + '.part'
    $client = $null; $response = $null; $out = $null
    $stopped = $false
    try {
        $client = New-Object System.Net.WebClient
        $client.Headers.Add('User-Agent', 'VideoSplitter')
        $response = $client.OpenRead($Url)
        $length = [int64]0
        try { $length = [int64]$client.ResponseHeaders['Content-Length'] } catch { $length = 0 }
        $out = [System.IO.File]::Create($tmp)
        $buffer = New-Object byte[] 262144
        $sofar = [int64]0
        $next = [int64]0
        while ($true) {
            $read = $response.Read($buffer, 0, $buffer.Length)
            if ($read -le 0) { break }
            $out.Write($buffer, 0, $read)
            $sofar += $read
            if ($sofar -ge $next) {
                $next = $sofar + 524288
                if ($OnProgress) { & $OnProgress $sofar $length }
                if ($ShouldStop -and (& $ShouldStop)) { $stopped = $true; break }
            }
        }
        if (-not $stopped -and $length -gt 0 -and $sofar -lt $length) {
            throw ('The download stopped early ({0} of {1}).' -f (Format-Size $sofar), (Format-Size $length))
        }
    } finally {
        if ($out) { $out.Dispose() }
        if ($response) { $response.Dispose() }
        if ($client) { $client.Dispose() }
    }
    if ($stopped) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        return $false
    }
    if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue }
    Move-Item -LiteralPath $tmp -Destination $Target -Force
    return $true
}

function Get-WhisperZipUrls {
    <#  Download links for the Windows x64 CPU build, newest first: from
        GitHub's release list when it answers, then the known fallbacks.  #>
    $urls = @()
    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11
    } catch { }
    $client = $null
    try {
        $client = New-Object System.Net.WebClient
        $client.Headers.Add('User-Agent', 'VideoSplitter')
        $client.Encoding = [System.Text.Encoding]::UTF8
        $json = $client.DownloadString($script:WhisperReleasesApi)
        Add-Type -AssemblyName System.Web.Extensions
        $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $ser.MaxJsonLength = [int]::MaxValue
        foreach ($rel in @($ser.DeserializeObject($json))) {
            if ((Get-D $rel 'draft' $false) -or (Get-D $rel 'prerelease' $false)) { continue }
            foreach ($a in @(Get-D $rel 'assets' @())) {
                if ([string](Get-D $a 'name' '') -eq $script:WhisperZipName) {
                    $urls += [string](Get-D $a 'browser_download_url' '')
                }
            }
            if ($urls.Count -gt 0) { break }
        }
    } catch { } finally { if ($client) { $client.Dispose() } }
    foreach ($u in $script:WhisperZipFallbacks) { if ($urls -notcontains $u) { $urls += $u } }
    return @($urls | Where-Object { $_ })
}

function Install-WhisperCli {
    <#  Downloads whisper.cpp's Windows build (about 8 MB) into
        app\whisper\bin. Returns whisper-cli.exe's path, or $null if stopped.
        $OnProgress is called as { param($percent, $status) }.  #>
    param(
        [Parameter(Mandatory = $true)][string]$AppRoot,
        [scriptblock]$OnProgress = $null,
        [scriptblock]$ShouldStop = $null
    )
    # Save-WebFile has its own $OnProgress, and PowerShell looks variables up
    # through the callers, so the window's callback travels under its own name.
    $cliReport = $OnProgress
    $say = { param([double]$p, [string]$s) if ($cliReport) { & $cliReport $p $s } }
    & $say 0 'Finding the newest speech-to-text engine (whisper.cpp)...'

    $dir = Get-WhisperDir $AppRoot
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('vsplit_w_' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $zip = Join-Path $tmp 'whisper.zip'

    $done = $false
    $lastError = ''
    try {
        foreach ($url in (Get-WhisperZipUrls)) {
            try {
                $ok = Save-WebFile -Url $url -Target $zip -ShouldStop $ShouldStop -OnProgress {
                    param($sofar, $length)
                    $pct = 40.0
                    if ($length -gt 0) { $pct = ($sofar / $length) * 90.0 }
                    & $say $pct ('Downloading the speech-to-text engine   {0}' -f (Format-Size $sofar))
                }
                if (-not $ok) { return $null }
                $done = $true
                break
            } catch {
                $lastError = $_.Exception.Message
            }
        }
        if (-not $done) {
            throw ("Couldn't download whisper.cpp, the free speech-to-text engine. Check your internet " +
                   "connection and try again.`r`n`r`nDetails: $lastError")
        }

        & $say 92 'Unpacking...'
        $bin = Join-Path $dir 'bin'
        if (Test-Path -LiteralPath $bin) { Remove-Item -LiteralPath $bin -Recurse -Force -ErrorAction SilentlyContinue }
        New-Item -ItemType Directory -Force -Path $bin | Out-Null
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
            [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $bin)
        } catch {
            Expand-Archive -LiteralPath $zip -DestinationPath $bin -Force
        }
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    $cli = Find-WhisperCli -AppRoot $AppRoot
    if (-not $cli) {
        throw ("The speech-to-text download didn't contain whisper-cli.exe. Try again, or unzip " +
               "whisper-bin-x64.zip from github.com/ggml-org/whisper.cpp/releases into app\whisper\bin yourself.")
    }
    & $say 100 'Speech-to-text engine ready.'
    return $cli
}

function Install-WhisperModel {
    <#  Downloads one speech model into app\whisper\models. Returns its path,
        or $null if stopped.  #>
    param(
        [Parameter(Mandatory = $true)][string]$AppRoot,
        [Parameter(Mandatory = $true)][string]$Key,
        [scriptblock]$OnProgress = $null,
        [scriptblock]$ShouldStop = $null
    )
    $m = $script:WhisperModels[$Key]
    $modelReport = $OnProgress           # see Install-WhisperCli for why
    $target = Get-WhisperModelPath -AppRoot $AppRoot -Key $Key
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
    try {
        $ok = Save-WebFile -Url ($script:WhisperModelBase + $m.File) -Target $target -ShouldStop $ShouldStop -OnProgress {
            param($sofar, $length)
            if ($length -le 0) { $length = [int64]($m.SizeMB * 1MB) }
            if ($modelReport) {
                & $modelReport (($sofar / $length) * 100.0) ('Downloading the {0} speech model ({1})   {2} of {3}' -f `
                    $m.Name, $m.Model, (Format-Size $sofar), (Format-Size $length))
            }
        }
    } catch {
        throw ("Couldn't download the speech model. Check your internet connection and try again." +
               "`r`n`r`nDetails: " + $_.Exception.Message)
    }
    if (-not $ok) { return $null }
    return $target
}

function Get-TranscribeEstimate {
    <#  Rough time to transcribe $Seconds of audio, as text.  #>
    param([double]$Seconds, [string]$Key)
    $threads = [Math]::Max(1, [Environment]::ProcessorCount)
    $speed = [Math]::Min(3.0, [Math]::Max(0.5, 8.0 / $threads))
    $t = $Seconds * $script:WhisperModels[$Key].Factor * $speed
    if ($t -lt 90) { return 'about a minute' }
    if ($t -lt 3600) { return ('about {0}-{1} min' -f [int][Math]::Ceiling($t / 60 * 0.7), [int][Math]::Ceiling($t / 60 * 1.4)) }
    return ('about {0:N1}-{1:N1} hours' -f ($t / 3600 * 0.7), ($t / 3600 * 1.4))
}

# ---------------------------------------------------------------------------
#  Transcript files
# ---------------------------------------------------------------------------

function Get-TranscriptPaths {
    param([Parameter(Mandatory = $true)][string]$MediaPath)
    $dir = Split-Path -Parent $MediaPath
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($MediaPath)
    $base = Join-Path $dir $stem
    return [PSCustomObject]@{
        Srt  = $base + '.transcript.srt'
        Txt  = $base + '.transcript.txt'
        Json = $base + '.transcript.json'
    }
}

function Find-CaptionFile {
    <#  YouTube captions saved beside the video by the Download tab, or $null.
        Prefers plain English, then the other English variants.  #>
    param([Parameter(Mandatory = $true)][string]$MediaPath)
    $dir = Split-Path -Parent $MediaPath
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($MediaPath)
    foreach ($lang in @('en', 'en-US', 'en-GB', 'en-orig')) {
        $p = Join-Path $dir ('{0}.{1}.vtt' -f $stem, $lang)
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    $any = @(Get-ChildItem -LiteralPath $dir -Filter '*.vtt' -ErrorAction SilentlyContinue |
        Where-Object { -not $_.PSIsContainer -and $_.Name.StartsWith($stem + '.', [StringComparison]::OrdinalIgnoreCase) -and
                       $_.Name -notmatch 'live_chat' })
    if ($any.Count -gt 0) { return $any[0].FullName }
    return $null
}

function ConvertFrom-VttTime {
    param([string]$Text)
    $m = [regex]::Match($Text, '^(?:(\d+):)?(\d{1,2}):(\d{2})[\.,](\d{1,3})$')
    if (-not $m.Success) { return $null }
    $h = 0
    if ($m.Groups[1].Success) { $h = [int]$m.Groups[1].Value }
    return ($h * 3600 + [int]$m.Groups[2].Value * 60 + [int]$m.Groups[3].Value +
            [double]('0.' + $m.Groups[4].Value.PadRight(3, '0')))
}

function ConvertFrom-Vtt {
    <#  Reads a .vtt caption file into segments. YouTube's automatic captions
        repeat each line in the next cue while new words scroll in, so a line
        is only kept the first time it appears.  #>
    param([Parameter(Mandatory = $true)][string]$Path)
    $segs = New-Object System.Collections.Generic.List[object]
    $lines = [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)
    $cueRx = New-Object regex '^\s*(\S+)\s+-->\s+(\S+)'
    $tagRx = New-Object regex '<[^>]*>'
    $last = ''; $last2 = ''
    $i = 0
    $n = $lines.Length
    while ($i -lt $n) {
        $m = $cueRx.Match($lines[$i])
        $i++
        if (-not $m.Success) { continue }
        $st = ConvertFrom-VttTime $m.Groups[1].Value
        $en = ConvertFrom-VttTime $m.Groups[2].Value
        if ($null -eq $st -or $null -eq $en) { continue }
        while ($i -lt $n -and $lines[$i].Trim() -ne '') {
            $text = $tagRx.Replace($lines[$i], '')
            $text = [System.Net.WebUtility]::HtmlDecode($text).Trim()
            $i++
            if (-not $text) { continue }
            if ($text -eq $last -or $text -eq $last2) { continue }
            $segs.Add([PSCustomObject]@{ Start = [double]$st; End = [double]$en; Text = $text })
            $last2 = $last
            $last = $text
        }
    }
    # A cue's end often overlaps the next line's start; trim so they follow on.
    for ($k = 0; $k -lt $segs.Count - 1; $k++) {
        if ($segs[$k].End -gt $segs[$k + 1].Start -and $segs[$k + 1].Start -gt $segs[$k].Start) {
            $segs[$k].End = $segs[$k + 1].Start
        }
    }
    return , $segs
}

function Format-SrtTime {
    param([double]$Seconds)
    if ($Seconds -lt 0) { $Seconds = 0 }
    $ms = [int64][Math]::Round($Seconds * 1000)
    $h = [int64][Math]::Floor($ms / 3600000); $ms -= $h * 3600000
    $mi = [int64][Math]::Floor($ms / 60000); $ms -= $mi * 60000
    $s = [int64][Math]::Floor($ms / 1000); $ms -= $s * 1000
    return ('{0:00}:{1:00}:{2:00},{3:000}' -f $h, $mi, $s, $ms)
}

function Write-TranscriptFiles {
    <#  Writes .transcript.srt / .txt / .json beside $MediaPath. Returns the
        paths object.  #>
    param(
        [Parameter(Mandatory = $true)]$Segments,
        [Parameter(Mandatory = $true)][string]$MediaPath,
        [string]$Source = ''
    )
    $paths = Get-TranscriptPaths $MediaPath
    $bom = New-Object System.Text.UTF8Encoding($true)
    $noBom = New-Object System.Text.UTF8Encoding($false)

    $srt = New-Object System.Text.StringBuilder
    $txt = New-Object System.Text.StringBuilder
    $list = New-Object System.Collections.Generic.List[object]
    $n = 0
    foreach ($s in $Segments) {
        $text = ([string]$s.Text).Trim()
        if (-not $text) { continue }
        $n++
        [void]$srt.Append($n).Append("`r`n")
        [void]$srt.Append((Format-SrtTime $s.Start)).Append(' --> ').Append((Format-SrtTime $s.End)).Append("`r`n")
        [void]$srt.Append($text).Append("`r`n`r`n")
        [void]$txt.Append('[').Append((Format-HMS ([Math]::Floor($s.Start)))).Append('] ').Append($text).Append("`r`n")
        $d = New-Object 'System.Collections.Generic.Dictionary[string,object]'
        $d['start'] = [Math]::Round([double]$s.Start, 2)
        $d['end'] = [Math]::Round([double]$s.End, 2)
        $d['text'] = $text
        $list.Add($d)
    }

    $root = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    $root['media'] = [System.IO.Path]::GetFileName($MediaPath)
    $root['source'] = $Source
    $root['created'] = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    $root['segments'] = $list.ToArray()
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = [int]::MaxValue

    [System.IO.File]::WriteAllText($paths.Srt, $srt.ToString(), $bom)
    [System.IO.File]::WriteAllText($paths.Txt, $txt.ToString(), $bom)
    [System.IO.File]::WriteAllText($paths.Json, $ser.Serialize($root), $noBom)
    return $paths
}

function Read-Transcript {
    <#  Segments for a video: its .transcript.json if there is one, else its
        YouTube captions. Returns @{ Segments; Source } or $null.  #>
    param([Parameter(Mandatory = $true)][string]$MediaPath)
    $paths = Get-TranscriptPaths $MediaPath
    if (Test-Path -LiteralPath $paths.Json -PathType Leaf) {
        try {
            $data = Read-JsonFile $paths.Json
            $segs = New-Object System.Collections.Generic.List[object]
            foreach ($s in @(Get-D $data 'segments' @())) {
                $segs.Add([PSCustomObject]@{
                    Start = [double](Get-D $s 'start' 0); End = [double](Get-D $s 'end' 0)
                    Text = [string](Get-D $s 'text' '') })
            }
            if ($segs.Count -gt 0) {
                return [PSCustomObject]@{ Segments = $segs; Source = ('transcript (' + [string](Get-D $data 'source' 'whisper') + ')') }
            }
        } catch { }
    }
    $vtt = Find-CaptionFile $MediaPath
    if ($vtt) {
        try {
            $segs = ConvertFrom-Vtt $vtt
            if ($segs.Count -gt 0) { return [PSCustomObject]@{ Segments = $segs; Source = 'YouTube captions' } }
        } catch { }
    }
    return $null
}

function Test-HasTranscript {
    param([Parameter(Mandatory = $true)][string]$MediaPath)
    if (Test-Path -LiteralPath (Get-TranscriptPaths $MediaPath).Json -PathType Leaf) { return $true }
    return ($null -ne (Find-CaptionFile $MediaPath))
}

# ---------------------------------------------------------------------------
#  Running a transcription
#  A job is a little state machine the window's timer moves along with
#  Step-TranscribeJob, so the window never waits on anything:
#    convert  -> ffmpeg turns the sound into 30-minute 16 kHz WAV chunks
#    whisper  -> whisper-cli transcribes one chunk at a time
#    (write)  -> the three transcript files, then the next input file
# ---------------------------------------------------------------------------

function Start-QuietProcess {
    <#  Starts a console program with no window and both outputs captured.  #>
    param([string]$Exe, [string[]]$Arguments, [string]$WorkDir, [switch]$LineByLine)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = ConvertTo-ArgString $Arguments
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    if ($WorkDir) { $psi.WorkingDirectory = $WorkDir }
    return [System.Diagnostics.Process]::Start($psi)
}

function Stop-ProcessTree {
    param($Process)
    if (-not $Process) { return }
    try {
        if (-not $Process.HasExited) {
            $tk = Join-Path $env:SystemRoot 'System32\taskkill.exe'
            if (Test-Path -LiteralPath $tk) {
                Start-Process -FilePath $tk -ArgumentList @('/T', '/F', '/PID', [string]$Process.Id) `
                    -WindowStyle Hidden -Wait -ErrorAction SilentlyContinue
            }
            if (-not $Process.HasExited) { $Process.Kill() }
        }
    } catch { }
    try { $Process.WaitForExit(5000) | Out-Null } catch { }
}

function New-TranscribeJob {
    param(
        [Parameter(Mandatory = $true)][string]$FFmpeg,
        [Parameter(Mandatory = $true)][string]$FFProbe,
        [Parameter(Mandatory = $true)][string]$WhisperCli,
        [Parameter(Mandatory = $true)][string]$ModelPath,
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $true)][string[]]$Inputs,
        [Parameter(Mandatory = $true)][string]$WorkDir
    )
    $items = @()
    $total = 0.0
    foreach ($p in $Inputs) {
        $info = Get-VideoInfo -FFProbe $FFProbe -Path $p
        if (-not $info.HasAudio) { throw ("This file has no sound, so there is nothing to transcribe:`r`n" + $info.Name) }
        $items += $info
        $total += $info.Duration
    }
    return [PSCustomObject]@{
        FFmpeg     = $FFmpeg
        WhisperCli = $WhisperCli
        ModelPath  = $ModelPath
        ModelName  = $ModelName
        Items      = $items
        Index      = -1                 # which input file
        Stage      = 'next'             # next | convert | whisper | done | failed
        WorkRoot   = $WorkDir
        Temp       = ''
        Chunks     = @()                # @{ File; Start; Length }
        ChunkIndex = -1
        Segments   = $null
        Process    = $null
        OutTask    = $null
        ErrTask    = $null
        ErrTail    = (New-Object System.Collections.ArrayList)
        ProgressFile = ''
        InChunk    = 0.0                # seconds done inside the current chunk
        DoneSeconds  = 0.0              # whole files finished
        TotalSeconds = $total
        StartedAt  = [DateTime]::UtcNow
        Outputs    = @()                # paths objects, one per finished file
        Error      = ''
        Status     = 'Starting...'
    }
}

function Read-JobLines {
    <#  Every line a process has printed since the last call, never waiting.
        $Which is 'Out' or 'Err'. Sets the task to $null at end of output.  #>
    param($Job, [string]$Which)
    $lines = @()
    $prop = $Which + 'Task'
    $guard = 0
    while ($Job.$prop -and $Job.$prop.IsCompleted -and $guard -lt 500) {
        $guard++
        $line = $null
        try { $line = $Job.$prop.Result } catch { $line = $null }
        if ($null -eq $line) { $Job.$prop = $null; break }
        $lines += $line
        if ($Which -eq 'Out') { $Job.$prop = $Job.Process.StandardOutput.ReadLineAsync() }
        else { $Job.$prop = $Job.Process.StandardError.ReadLineAsync() }
    }
    return $lines
}

function Start-TranscribeConvert {
    param($Job)
    $item = $Job.Items[$Job.Index]
    $Job.Temp = Join-Path $Job.WorkRoot ('whisper_' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $Job.Temp | Out-Null
    $Job.ProgressFile = Join-Path $Job.Temp 'progress.txt'
    $argList = @('-hide_banner', '-nostdin', '-y', '-i', $item.Path,
        '-map', '0:a:0', '-vn', '-ac', '1', '-ar', '16000', '-c:a', 'pcm_s16le',
        '-f', 'segment', '-segment_time', [string]$script:WhisperChunkSeconds,
        '-segment_list', (Join-Path $Job.Temp 'chunks.csv'), '-segment_list_type', 'csv',
        '-progress', $Job.ProgressFile, '-loglevel', 'error',
        (Join-Path $Job.Temp 'chunk_%03d.wav'))
    $Job.Process = Start-QuietProcess -Exe $Job.FFmpeg -Arguments $argList -WorkDir $Job.Temp
    $Job.OutTask = $Job.Process.StandardOutput.ReadToEndAsync()
    $Job.ErrTask = $Job.Process.StandardError.ReadToEndAsync()
    $Job.Stage = 'convert'
    $Job.Status = ('Preparing the sound of {0}...' -f $item.Name)
}

function Start-TranscribeChunk {
    param($Job)
    $chunk = $Job.Chunks[$Job.ChunkIndex]
    $threads = [Math]::Max(1, [Environment]::ProcessorCount)
    $outBase = [System.IO.Path]::ChangeExtension($chunk.File, $null).TrimEnd('.')
    $argList = @('-m', $Job.ModelPath, '-f', $chunk.File, '-t', [string]$threads,
        '-l', 'en', '-oj', '-of', $outBase, '-pp')
    $Job.Process = Start-QuietProcess -Exe $Job.WhisperCli -Arguments $argList `
        -WorkDir (Split-Path -Parent $Job.WhisperCli) -LineByLine
    $Job.OutTask = $Job.Process.StandardOutput.ReadLineAsync()
    $Job.ErrTask = $Job.Process.StandardError.ReadLineAsync()
    $Job.ErrTail.Clear()
    $Job.InChunk = 0.0
    $Job.Stage = 'whisper'
}

function Read-TranscribeChunkJson {
    <#  whisper-cli's JSON for one chunk -> segments shifted by the chunk's
        start time.  #>
    param($Job, $Chunk)
    $jsonPath = [System.IO.Path]::ChangeExtension($Chunk.File, '.json')
    if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf)) {
        throw 'The speech-to-text engine finished without writing its results.'
    }
    $data = Read-JsonFile $jsonPath
    foreach ($s in @(Get-D $data 'transcription' @())) {
        $off = Get-D $s 'offsets' $null
        $text = ([string](Get-D $s 'text' '')).Trim()
        if (-not $text -or $text -match '^\[(BLANK_AUDIO|blank_audio)\]$') { continue }
        $a = [double](Get-D $off 'from' 0) / 1000.0
        $b = [double](Get-D $off 'to' 0) / 1000.0
        $Job.Segments.Add([PSCustomObject]@{ Start = $Chunk.Start + $a; End = $Chunk.Start + $b; Text = $text })
    }
}

function Step-TranscribeJob {
    <#  Moves the job along. Call on every timer tick. Returns
        @{ Percent; Status; Running }. Throws on failure.  #>
    param([Parameter(Mandatory = $true)]$Job)
    $inv = [Globalization.CultureInfo]::InvariantCulture

    if ($Job.Stage -eq 'next') {
        $Job.Index = $Job.Index + 1
        if ($Job.Index -ge $Job.Items.Count) {
            $Job.Stage = 'done'
        } else {
            $Job.Segments = New-Object System.Collections.Generic.List[object]
            Start-TranscribeConvert $Job
        }
    }

    $item = $null
    if ($Job.Index -ge 0 -and $Job.Index -lt $Job.Items.Count) { $item = $Job.Items[$Job.Index] }
    $fileDone = 0.0

    if ($Job.Stage -eq 'convert') {
        $t = 0.0
        try {
            if (Test-Path -LiteralPath $Job.ProgressFile) {
                $stream = [System.IO.File]::Open($Job.ProgressFile, 'Open', 'Read', 'ReadWrite')
                try {
                    if ($stream.Length -gt 4096) { [void]$stream.Seek(-4096, [System.IO.SeekOrigin]::End) }
                    $text = (New-Object System.IO.StreamReader($stream)).ReadToEnd()
                } finally { $stream.Dispose() }
                $hits = [regex]::Matches($text, 'out_time_ms=(\d+)')
                if ($hits.Count -gt 0) { $t = [double]$hits[$hits.Count - 1].Groups[1].Value / 1000000.0 }
            }
        } catch { }
        # Preparing the sound counts as the first 5% of each file.
        $fileDone = 0.05 * [Math]::Min(1.0, $t / [Math]::Max(1.0, $item.Duration)) * $item.Duration
        $Job.Status = ('Preparing the sound of {0}   {1:N0}%' -f $item.Name, (100.0 * $t / [Math]::Max(1.0, $item.Duration)))

        if ($Job.Process.HasExited) {
            $Job.Process.WaitForExit()
            $exit = $Job.Process.ExitCode
            $err = ''
            try { if ($Job.ErrTask.Wait(3000)) { $err = ([string]$Job.ErrTask.Result).Trim() } } catch { }
            $Job.Process.Dispose(); $Job.Process = $null
            if ($exit -ne 0) { throw ("Couldn't read the sound from this file.`r`n`r`n" + $err) }
            $chunks = @()
            $list = Join-Path $Job.Temp 'chunks.csv'
            if (Test-Path -LiteralPath $list) {
                foreach ($row in [System.IO.File]::ReadAllLines($list)) {
                    $f = $row.Split(',')
                    if ($f.Count -lt 3) { continue }
                    $chunks += [PSCustomObject]@{
                        File = (Join-Path $Job.Temp $f[0].Trim())
                        Start = [double]::Parse($f[1], $inv)
                        Length = [double]::Parse($f[2], $inv) - [double]::Parse($f[1], $inv) }
                }
            }
            if ($chunks.Count -eq 0) { throw 'No sound came out of this file to transcribe.' }
            $Job.Chunks = $chunks
            $Job.ChunkIndex = 0
            Start-TranscribeChunk $Job
        }
    }

    if ($Job.Stage -eq 'whisper') {
        $chunk = $Job.Chunks[$Job.ChunkIndex]
        foreach ($line in (Read-JobLines $Job 'Out')) {
            $m = [regex]::Match($line, '-->\s*(\d+):(\d{2}):(\d{2})[\.,](\d{3})')
            if ($m.Success) {
                $sec = [int]$m.Groups[1].Value * 3600 + [int]$m.Groups[2].Value * 60 + [int]$m.Groups[3].Value
                if ($sec -gt $Job.InChunk) { $Job.InChunk = [double]$sec }
            }
        }
        foreach ($line in (Read-JobLines $Job 'Err')) {
            if ($line.Trim()) {
                [void]$Job.ErrTail.Add($line.Trim())
                while ($Job.ErrTail.Count -gt 20) { $Job.ErrTail.RemoveAt(0) }
            }
            $m = [regex]::Match($line, 'progress\s*=\s*(\d+)%')
            if ($m.Success) {
                $sec = $chunk.Length * [double]$m.Groups[1].Value / 100.0
                if ($sec -gt $Job.InChunk) { $Job.InChunk = $sec }
            }
        }
        $Job.InChunk = [Math]::Min($Job.InChunk, $chunk.Length)
        $doneInFile = $chunk.Start + $Job.InChunk
        $fileDone = (0.05 + 0.95 * [Math]::Min(1.0, $doneInFile / [Math]::Max(1.0, $item.Duration))) * $item.Duration
        $Job.Status = ('Transcribing {0}   {1} of {2}' -f $item.Name, (Format-HMS $doneInFile), (Format-HMS $item.Duration))

        $exited = $true
        try { $exited = $Job.Process.HasExited } catch { }
        if ($exited -and -not $Job.OutTask -and -not $Job.ErrTask) {
            $Job.Process.WaitForExit()
            $exit = $Job.Process.ExitCode
            $Job.Process.Dispose(); $Job.Process = $null
            if ($exit -ne 0) {
                $why = @($Job.ErrTail | Where-Object { $_ -match '(?i)error|fail|unable|cannot' } | Select-Object -Last 3)
                if ($why.Count -eq 0) { $why = @($Job.ErrTail | Select-Object -Last 3) }
                throw ("The speech-to-text engine stopped with an error.`r`n`r`n" + ($why -join "`r`n"))
            }
            Read-TranscribeChunkJson $Job $chunk
            Remove-Item -LiteralPath $chunk.File -Force -ErrorAction SilentlyContinue
            $Job.ChunkIndex = $Job.ChunkIndex + 1
            if ($Job.ChunkIndex -lt $Job.Chunks.Count) {
                Start-TranscribeChunk $Job
            } else {
                $Job.Status = 'Writing the transcript...'
                $Job.Outputs += (Write-TranscriptFiles -Segments $Job.Segments -MediaPath $item.Path `
                    -Source ('whisper ' + $Job.ModelName))
                Remove-Item -LiteralPath $Job.Temp -Recurse -Force -ErrorAction SilentlyContinue
                $Job.Temp = ''
                $Job.DoneSeconds = $Job.DoneSeconds + $item.Duration
                $fileDone = 0.0
                $Job.Stage = 'next'
            }
        }
    }

    $pct = 100.0
    if ($Job.Stage -ne 'done' -and $Job.TotalSeconds -gt 0) {
        $pct = [Math]::Min(99.9, 100.0 * ($Job.DoneSeconds + $fileDone) / $Job.TotalSeconds)
    }
    $elapsed = ([DateTime]::UtcNow - $Job.StartedAt).TotalSeconds
    $eta = 0.0
    if ($pct -gt 2.0 -and $pct -lt 100.0) { $eta = ($elapsed / $pct) * (100.0 - $pct) }
    return [PSCustomObject]@{
        Percent = $pct
        Eta     = $eta
        Status  = $Job.Status
        Running = ($Job.Stage -ne 'done')
    }
}

function Stop-TranscribeJob {
    <#  Ends whatever is running and clears the temporary sound files.
        Transcripts already written for earlier files are kept.  #>
    param([Parameter(Mandatory = $true)]$Job)
    Stop-ProcessTree $Job.Process
    try { if ($Job.Process) { $Job.Process.Dispose() } } catch { }
    $Job.Process = $null
    if ($Job.Temp -and (Test-Path -LiteralPath $Job.Temp)) {
        Remove-Item -LiteralPath $Job.Temp -Recurse -Force -ErrorAction SilentlyContinue
    }
    $Job.Temp = ''
}
