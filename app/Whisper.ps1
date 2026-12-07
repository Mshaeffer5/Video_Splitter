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
# The newest build is looked up on GitHub first. These are the fallbacks if
# that lookup fails (checked Dec 2026: the v1.9.x tags themselves no longer
# carry Windows binaries, the bNNNN builds - marked pre-release - do).
#   CPU   whisper-bin-x64.zip                   about 9 MB, runs anywhere
#   GPU   whisper-bin-win-cuda-12.4.0-x64.zip   about 650 MB, NVIDIA cards,
#         many times faster. It carries NVIDIA's CUDA libraries, hence the size.
$script:WhisperZipName = 'whisper-bin-x64.zip'
$script:WhisperGpuZipName = 'whisper-bin-win-cuda-12.4.0-x64.zip'
$script:WhisperGpuSizeMB = 653
$script:WhisperReleasesApi = 'https://api.github.com/repos/ggml-org/whisper.cpp/releases?per_page=20'
$script:WhisperReleaseBase = 'https://github.com/ggml-org/whisper.cpp/releases/download/'
# Published SHA-256 digests from the b5454 release assets, used if discovery fails.
$script:WhisperFallbackDigests = @{
    'whisper-bin-x64.zip' = '6ba69e3482d7826214f90a6a9c84ca07782aec1e1d0c6a7c30c994fd5d816ccb'
    'whisper-bin-win-cuda-12.4.0-x64.zip' = 'afef0b881c500958921c3f5523b50e59ee2ec9b6f5cbd25b324c51ed308a957a'
}
$script:WhisperModelBase = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/'
$script:WhisperModelApi = 'https://huggingface.co/api/models/ggerganov/whisper.cpp/tree/main'

# Voice detection: a tiny model (under 1 MB) that finds where someone is
# talking, so whisper skips silence and music - which is where it makes up
# text ("Thank you for watching!") on a long stream.
$script:WhisperVadFile = 'ggml-silero-v6.2.0.bin'
$script:WhisperVadUrl = 'https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin'
$script:WhisperVadApi = 'https://huggingface.co/api/models/ggml-org/whisper-vad/tree/main'

# Factor = rough processing time per second of audio on an 8-thread CPU;
# GpuFactor the same on a mid-range NVIDIA card. Balanced works out at about
# 1-2 hours for 6 hours of audio on the CPU, and minutes on the card.
# Best is large-v3-turbo: near the largest model's accuracy, much quicker.
# It is the 5-bit (q5_0) copy, a third the size, with almost no loss.
$script:WhisperModels = [ordered]@{
    fast     = [PSCustomObject]@{ Key = 'fast';     Name = 'Fast';     Model = 'base.en';        File = 'ggml-base.en.bin';              SizeMB = 148;  Factor = 0.08; GpuFactor = 0.01 }
    balanced = [PSCustomObject]@{ Key = 'balanced'; Name = 'Balanced'; Model = 'small.en';       File = 'ggml-small.en.bin';             SizeMB = 488;  Factor = 0.25; GpuFactor = 0.02 }
    accurate = [PSCustomObject]@{ Key = 'accurate'; Name = 'Accurate'; Model = 'medium.en';      File = 'ggml-medium.en.bin';            SizeMB = 1530; Factor = 0.70; GpuFactor = 0.04 }
    best     = [PSCustomObject]@{ Key = 'best';     Name = 'Best';     Model = 'large-v3-turbo'; File = 'ggml-large-v3-turbo-q5_0.bin';  SizeMB = 574;  Factor = 0.60; GpuFactor = 0.03 }
}

# Each piece of sound whisper hears: 30 minutes, plus 30 seconds that run on
# into the next piece so no sentence is cut in half at the seam.
$script:WhisperChunkSeconds = 1800
$script:WhisperOverlapSeconds = 30

# ---------------------------------------------------------------------------
#  Finding and installing whisper.cpp and its models
# ---------------------------------------------------------------------------

function Get-WhisperDir {
    param([Parameter(Mandatory = $true)][string]$AppRoot)
    return (Join-Path $AppRoot 'whisper')
}

function Find-WhisperCli {
    <#  whisper-cli.exe for the CPU (app\whisper\bin) or the graphics card
        (app\whisper\gpu), or $null. Its DLLs sit beside it, so it is run
        from where it is.  #>
    param([Parameter(Mandatory = $true)][string]$AppRoot, [switch]$Gpu)
    $sub = 'bin'
    if ($Gpu) { $sub = 'gpu' }
    $dir = Join-Path (Get-WhisperDir $AppRoot) $sub
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    $hit = Get-ChildItem -LiteralPath $dir -Filter (Get-ToolExeName 'whisper-cli') -Recurse -ErrorAction SilentlyContinue |
        Where-Object { -not $_.PSIsContainer } | Select-Object -First 1
    if ($hit) { return $hit.FullName }
    return $null
}

$script:HasNvidia = $null
function Test-NvidiaGpu {
    <#  Whether this PC has an NVIDIA graphics card (asked once).  #>
    if ($null -ne $script:HasNvidia) { return $script:HasNvidia }
    $script:HasNvidia = $false
    try {
        $cards = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
        $script:HasNvidia = (@($cards | Where-Object { [string]$_.Name -match 'NVIDIA' }).Count -gt 0)
    } catch {
        try {
            $cards = @(Get-WmiObject -Class Win32_VideoController -ErrorAction Stop)
            $script:HasNvidia = (@($cards | Where-Object { [string]$_.Name -match 'NVIDIA' }).Count -gt 0)
        } catch { }
    }
    return $script:HasNvidia
}

function Get-WhisperModelPath {
    param([Parameter(Mandatory = $true)][string]$AppRoot, [Parameter(Mandatory = $true)][string]$Key)
    $m = $script:WhisperModels[$Key]
    return (Join-Path (Join-Path (Get-WhisperDir $AppRoot) 'models') $m.File)
}

function Get-WhisperVadPath {
    param([Parameter(Mandatory = $true)][string]$AppRoot)
    return (Join-Path (Join-Path (Get-WhisperDir $AppRoot) 'models') $script:WhisperVadFile)
}

function Test-WhisperModel {
    param([Parameter(Mandatory = $true)][string]$AppRoot, [Parameter(Mandatory = $true)][string]$Key)
    $p = Get-WhisperModelPath -AppRoot $AppRoot -Key $Key
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
    # A model cut short by a dropped connection is far smaller than it should be.
    $want = $script:WhisperModels[$Key].SizeMB * 1MB * 0.9
    return ((Get-Item -LiteralPath $p).Length -ge $want)
}

function Test-WhisperVad {
    param([Parameter(Mandatory = $true)][string]$AppRoot)
    $p = Get-WhisperVadPath $AppRoot
    return ((Test-Path -LiteralPath $p -PathType Leaf) -and (Get-Item -LiteralPath $p).Length -ge 500KB)
}

function Save-WebFile {
    <#  Downloads $Url to $Target through a .part file. $OnProgress is called
        as { param($sofar, $length) } at most every 512 KB; $ShouldStop is
        asked { } the same often and returning $true abandons the download.
        The finished file must match the published SHA-256 digest. Returns $true when
        finished, $false when stopped. Throws on failure.  #>
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$Target,
        [scriptblock]$OnProgress = $null,
        [scriptblock]$ShouldStop = $null,
        [string]$Sha256 = '',
        [string]$What = 'speech-to-text'
    )
    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }

    if (-not $Sha256) { throw ('Could not obtain the published SHA-256 checksum for {0}. Try again later.' -f $What) }
    $tmp = $Target + '.' + [Guid]::NewGuid().ToString('N') + '.part'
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
    } catch {
        if ($out) { $out.Dispose(); $out = $null }
        [IO.File]::Delete($tmp)
        throw
    } finally {
        if ($out) { $out.Dispose() }
        if ($response) { $response.Dispose() }
        if ($client) { $client.Dispose() }
    }
    if ($stopped) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        return $false
    }
    try {
        Test-Sha256 -Path $tmp -Expected $Sha256 -What $What
    } catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        throw
    }
    try {
        if ([IO.File]::Exists($Target)) { [IO.File]::Replace($tmp, $Target, [NullString]::Value) }
        else { [IO.File]::Move($tmp, $Target) }
    } finally { [IO.File]::Delete($tmp) }
    return $true
}

function Get-WhisperZipUrls {
    <#  Where to get one of whisper.cpp's Windows builds ($Name), newest
        first, each as @{ Url; Sha256 }: from GitHub's release list when it
        answers (with the checksum GitHub publishes for each file), then the
        pinned fallback release.  #>
    param([string]$Name = $script:WhisperZipName)
    $urls = @()
    try {
        $json = Get-WebText $script:WhisperReleasesApi
        if ($json) {
            Add-Type -AssemblyName System.Web.Extensions
            $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
            $ser.MaxJsonLength = [int]::MaxValue
            # Pre-releases count: the nightly bNNNN builds are the ones that
            # carry the Windows downloads.
            foreach ($rel in @($ser.DeserializeObject($json))) {
                if (Get-D $rel 'draft' $false) { continue }
                foreach ($a in @(Get-D $rel 'assets' @())) {
                    if ([string](Get-D $a 'name' '') -eq $Name) {
                        $digest = Find-Sha256 ([string](Get-D $a 'digest' ''))
                        if (-not $digest) { continue }
                        $urls += [PSCustomObject]@{
                            Url = [string](Get-D $a 'browser_download_url' '')
                            Sha256 = $digest }
                    }
                }
                if ($urls.Count -gt 0) { break }
            }
        }
    } catch { }
    $u = $script:WhisperReleaseBase + 'b5454/' + $Name
    if ($script:WhisperFallbackDigests.ContainsKey($Name) -and $u -notin $urls.Url) {
        $urls += [PSCustomObject]@{ Url = $u; Sha256 = $script:WhisperFallbackDigests[$Name] }
    }
    return @($urls | Where-Object { $_.Url })
}

function Get-HuggingFaceSha256 {
    <#  The SHA-256 Hugging Face lists for $File in a repo's file list, or ''.  #>
    param([string]$ApiUrl, [string]$File)
    try {
        $json = Get-WebText $ApiUrl
        if (-not $json) { return '' }
        Add-Type -AssemblyName System.Web.Extensions
        $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $ser.MaxJsonLength = [int]::MaxValue
        foreach ($f in @($ser.DeserializeObject($json))) {
            if ([string](Get-D $f 'path' '') -ne $File) { continue }
            return (Find-Sha256 ([string](Get-D (Get-D $f 'lfs' $null) 'oid' '')))
        }
    } catch { }
    return ''
}

function Install-WhisperCli {
    <#  Downloads whisper.cpp's Windows build into app\whisper\bin, or with
        -Gpu the NVIDIA build into app\whisper\gpu. Returns whisper-cli.exe's
        path, or $null if stopped. $OnProgress is { param($percent, $status) }.  #>
    param(
        [Parameter(Mandatory = $true)][string]$AppRoot,
        [scriptblock]$OnProgress = $null,
        [scriptblock]$ShouldStop = $null,
        [switch]$Gpu
    )
    # Save-WebFile has its own $OnProgress, and PowerShell looks variables up
    # through the callers, so the window's callback travels under its own name.
    $cliReport = $OnProgress
    $label = 'speech-to-text engine'
    $zipName = $script:WhisperZipName
    $sub = 'bin'
    if ($Gpu) { $label = 'graphics-card speech-to-text engine'; $zipName = $script:WhisperGpuZipName; $sub = 'gpu' }
    $say = { param([double]$p, [string]$s) if ($cliReport) { & $cliReport $p $s } }
    & $say 0 ('Finding the newest {0} (whisper.cpp)...' -f $label)

    $dir = Get-WhisperDir $AppRoot
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('vsplit_w_' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $zip = Join-Path $tmp 'whisper.zip'

    $done = $false
    $lastError = ''
    try {
        foreach ($src in (Get-WhisperZipUrls -Name $zipName)) {
            try {
                $ok = Save-WebFile -Url $src.Url -Target $zip -ShouldStop $ShouldStop -Sha256 $src.Sha256 -What $label -OnProgress {
                    param($sofar, $length)
                    $pct = 40.0
                    if ($length -gt 0) { $pct = ($sofar / $length) * 90.0 }
                    & $say $pct ('Downloading the {0}   {1}' -f $label, (Format-Size $sofar))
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
        $bin = Join-Path $dir $sub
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

    $cli = Find-WhisperCli -AppRoot $AppRoot -Gpu:$Gpu
    if (-not $cli) {
        throw ("The speech-to-text download didn't contain whisper-cli.exe. Try again, or unzip " +
               "$zipName from github.com/ggml-org/whisper.cpp/releases into app\whisper\$sub yourself.")
    }
    & $say 100 'Speech-to-text engine ready.'
    return $cli
}

function Install-WhisperModel {
    <#  Downloads one speech model into app\whisper\models (or, with -Vad,
        the voice-detection model). Returns its path, or $null if stopped.  #>
    param(
        [Parameter(Mandatory = $true)][string]$AppRoot,
        [string]$Key = '',
        [scriptblock]$OnProgress = $null,
        [scriptblock]$ShouldStop = $null,
        [switch]$Vad
    )
    $modelReport = $OnProgress           # see Install-WhisperCli for why
    if ($Vad) {
        $target = Get-WhisperVadPath $AppRoot
        $url = $script:WhisperVadUrl
        $sha = Get-HuggingFaceSha256 $script:WhisperVadApi $script:WhisperVadFile
        $label = 'voice-detection model'
        $sizeMB = 1
    } else {
        $m = $script:WhisperModels[$Key]
        $target = Get-WhisperModelPath -AppRoot $AppRoot -Key $Key
        $url = $script:WhisperModelBase + $m.File
        $sha = Get-HuggingFaceSha256 $script:WhisperModelApi $m.File
        $label = ('{0} speech model ({1})' -f $m.Name, $m.Model)
        $sizeMB = $m.SizeMB
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
    try {
        $ok = Save-WebFile -Url $url -Target $target -ShouldStop $ShouldStop -Sha256 $sha -What $label -OnProgress {
            param($sofar, $length)
            if ($length -le 0) { $length = [int64]($sizeMB * 1MB) }
            if ($modelReport) {
                & $modelReport (($sofar / $length) * 100.0) ('Downloading the {0}   {1} of {2}' -f `
                    $label, (Format-Size $sofar), (Format-Size $length))
            }
        }
    } catch {
        throw ("Couldn't download the {0}. Check your internet connection and try again." -f $label +
               "`r`n`r`nDetails: " + $_.Exception.Message)
    }
    if (-not $ok) { return $null }
    return $target
}

function Get-TranscribeEstimate {
    <#  Rough time to transcribe $Seconds of audio, as text.  #>
    param([double]$Seconds, [string]$Key, [switch]$Gpu)
    if ($Gpu) {
        $t = $Seconds * $script:WhisperModels[$Key].GpuFactor
    } else {
        $threads = [Math]::Max(1, [Environment]::ProcessorCount)
        $speed = [Math]::Min(3.0, [Math]::Max(0.5, 8.0 / $threads))
        $t = $Seconds * $script:WhisperModels[$Key].Factor * $speed
    }
    if ($t -lt 90) { return 'about a minute' }
    if ($t -lt 3600) { return ('about {0}-{1} min' -f [int][Math]::Ceiling($t / 60 * 0.7), [int][Math]::Ceiling($t / 60 * 1.4)) }
    return ('about {0:N1}-{1:N1} hours' -f ($t / 3600 * 0.7), ($t / 3600 * 1.4))
}

# ---------------------------------------------------------------------------
#  Transcript files
# ---------------------------------------------------------------------------

function Get-TranscriptPaths {
    param([Parameter(Mandatory = $true)][string]$MediaPath)
    return [PSCustomObject]@{
        Srt  = $MediaPath + '.transcript.srt'
        Txt  = $MediaPath + '.transcript.txt'
        Json = $MediaPath + '.transcript.json'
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
        can carry the previous cue's last lines forward as new words appear.  #>
    param([Parameter(Mandatory = $true)][string]$Path)
    $segs = New-Object System.Collections.Generic.List[object]
    $lines = [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)
    $cueRx = New-Object regex '^\s*(\S+)\s+-->\s+(\S+)'
    $tagRx = New-Object regex '<[^>]*>'
    $previousLines = @()
    $previousEnd = -1.0
    $i = 0
    $n = $lines.Length
    while ($i -lt $n) {
        $m = $cueRx.Match($lines[$i])
        $i++
        if (-not $m.Success) { continue }
        $st = ConvertFrom-VttTime $m.Groups[1].Value
        $en = ConvertFrom-VttTime $m.Groups[2].Value
        if ($null -eq $st -or $null -eq $en) { continue }
        $cueLines = @()
        while ($i -lt $n -and $lines[$i].Length -gt 0) {
            $text = $tagRx.Replace($lines[$i], '')
            $text = [System.Net.WebUtility]::HtmlDecode($text).Trim()
            $i++
            if (-not $text) { continue }
            $cueLines += $text
        }
        # YouTube also emits adjacent two-line cues separated by a brief
        # one-line transition. Two ordinary consecutive single-line cues
        # can be distinct utterances even when the words are identical.
        $rollingBoundary = $st -eq $previousEnd -and
            ($previousLines.Count -gt 1 -or $cueLines.Count -gt 1 -or ($en - $st) -lt 0.05)
        $shared = 0
        if ($st -lt $previousEnd -or $rollingBoundary) {
            $shared = [Math]::Min($previousLines.Count, $cueLines.Count)
            while ($shared -gt 0) {
                $k = 0
                while ($k -lt $shared -and $previousLines[$previousLines.Count - $shared + $k] -ceq $cueLines[$k]) { $k++ }
                if ($k -eq $shared) { break }
                $shared--
            }
        }
        for ($k = $shared; $k -lt $cueLines.Count; $k++) {
            $segs.Add([PSCustomObject]@{ Start = [double]$st; End = [double]$en; Text = $cueLines[$k] })
        }
        $previousLines = $cueLines
        $previousEnd = $en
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

    $media = Get-Item -LiteralPath $MediaPath -ErrorAction Stop
    $root['mediaBytes'] = $media.Length
    $root['mediaModifiedUtc'] = $media.LastWriteTimeUtc.Ticks
    # Only one writer can publish this media file's transcript at a time.
    $lock = [IO.FileStream]::new(($paths.Json + '.lock'), 'OpenOrCreate', 'ReadWrite', 'None', 4096, 'DeleteOnClose')
    try {
        [IO.File]::WriteAllText($paths.Srt, $srt.ToString(), $bom)
        [IO.File]::WriteAllText($paths.Txt, $txt.ToString(), $bom)
        $root['srtSha256'] = (Get-FileHash -LiteralPath $paths.Srt).Hash
        $root['txtSha256'] = (Get-FileHash -LiteralPath $paths.Txt).Hash
        [IO.File]::WriteAllText($paths.Json, $ser.Serialize($root), $noBom)
    } finally { $lock.Dispose() }
    return $paths
}

function Read-SavedTranscript {
    param([string]$MediaPath, [switch]$RequireOutputs)
    $mediaName = [IO.Path]::GetFileName($MediaPath)
    $legacyBase = [IO.Path]::Combine([IO.Path]::GetDirectoryName($MediaPath), [IO.Path]::GetFileNameWithoutExtension($MediaPath))
    foreach ($base in @($MediaPath, $legacyBase)) {
        $paths = Get-TranscriptPaths $base
        if (-not [IO.File]::Exists($paths.Json)) { continue }
        try {
            $data = Read-JsonFile $paths.Json
            if ((Get-D $data 'media' '') -ine $mediaName -or $data['segments'] -isnot [array]) { continue }
            if ($data.ContainsKey('mediaBytes')) {
                $media = Get-Item -LiteralPath $MediaPath -ErrorAction Stop
                if ($data['mediaBytes'] -ne $media.Length -or $data['mediaModifiedUtc'] -ne $media.LastWriteTimeUtc.Ticks) { continue }
            }
            if ($RequireOutputs) {
                if (-not [IO.File]::Exists($paths.Txt) -or -not [IO.File]::Exists($paths.Srt)) { continue }
                if ($data.ContainsKey('txtSha256') -and ((Get-FileHash -LiteralPath $paths.Txt).Hash -ne $data['txtSha256'] -or
                    (Get-FileHash -LiteralPath $paths.Srt).Hash -ne $data['srtSha256'])) { continue }
            }
            $segs = New-Object System.Collections.Generic.List[object]
            foreach ($s in $data['segments']) {
                if ($null -eq $s -or $null -eq $s['start'] -or $null -eq $s['end'] -or
                    [string]::IsNullOrWhiteSpace($s['text'])) { throw 'Incomplete transcript segment' }
                $start = [double]$s['start']
                $end = [double]$s['end']
                if ($start -lt 0 -or $end -lt $start -or [double]::IsNaN($start + $end) -or
                    [double]::IsInfinity($start + $end)) { throw 'Invalid transcript times' }
                $segs.Add([PSCustomObject]@{ Start = $start; End = $end; Text = [string]$s['text'] })
            }
            return [PSCustomObject]@{ Segments = $segs; Source = ('transcript (' + (Get-D $data 'source' 'whisper') + ')') }
        } catch { continue }
    }
    return $null
}

function Read-Transcript {
    <#  Segments for a video: its .transcript.json if there is one, else its
        YouTube captions. Returns @{ Segments; Source } or $null.  #>
    param([Parameter(Mandatory = $true)][string]$MediaPath)
    $saved = Read-SavedTranscript $MediaPath
    if ($saved -and $saved.Segments.Count) { return $saved }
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
    if (Read-SavedTranscript $MediaPath) { return $true }
    return ($null -ne (Find-CaptionFile $MediaPath))
}

# ---------------------------------------------------------------------------
#  Running a transcription
#  A job is a little state machine the window's timer moves along with
#  Step-TranscribeJob, so the window never waits on anything. For each
#  30-minute piece of each input file:
#    convert  -> ffmpeg takes that piece (plus 30 s of overlap) out as a
#                16 kHz mono WAV
#    whisper  -> whisper-cli transcribes it
#  and once a file's last piece is in, its three transcript files are written.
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

function Get-TranscribeChunks {
    <#  The pieces a file of $Duration seconds is heard in. Each Keeps its own
        30 minutes but runs on Overlap seconds further, so a sentence that
        crosses the seam is heard whole.  #>
    param([double]$Duration)
    $chunks = @()
    $size = [double]$script:WhisperChunkSeconds
    $n = [Math]::Max(1, [int][Math]::Ceiling($Duration / $size))
    for ($i = 0; $i -lt $n; $i++) {
        $start = $i * $size
        $keep = [Math]::Min($size, $Duration - $start)
        if ($keep -le 0) { break }
        $len = [Math]::Min($keep + $script:WhisperOverlapSeconds, $Duration - $start)
        $chunks += [PSCustomObject]@{ Index = $i; Start = $start; Keep = $keep; Length = $len; File = '' }
    }
    return $chunks
}

function New-TranscribeJob {
    <#  -GpuCli: whisper-cli for the graphics card ('' for none); -CpuCli is
        the one that runs anywhere ('' if not downloaded). -VadPath turns on
        voice detection. Should the card or voice detection fail on this PC,
        the piece is tried again without it.  #>
    param(
        [Parameter(Mandatory = $true)][string]$FFmpeg,
        [Parameter(Mandatory = $true)][string]$FFProbe,
        [string]$CpuCli = '',
        [string]$GpuCli = '',
        [Parameter(Mandatory = $true)][string]$ModelPath,
        [Parameter(Mandatory = $true)][string]$ModelName,
        [string]$VadPath = '',
        [Parameter(Mandatory = $true)][string[]]$Inputs,
        [Parameter(Mandatory = $true)][string]$WorkDir
    )
    if (-not $CpuCli -and -not $GpuCli) { throw 'The speech-to-text engine is not downloaded.' }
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
        CpuCli     = $CpuCli
        GpuCli     = $GpuCli
        UseGpu     = [bool]$GpuCli
        ModelPath  = $ModelPath
        ModelName  = $ModelName
        VadPath    = $VadPath
        UseVad     = [bool]$VadPath
        Items      = $items
        Index      = -1                 # which input file
        Stage      = 'next'             # next | convert | whisper | done
        WorkRoot   = $WorkDir
        Temp       = ''
        Chunks     = @()                # see Get-TranscribeChunks
        ChunkIndex = -1
        Segments   = $null
        LastEnd    = 0.0                # where the last kept segment ends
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
        Notes      = (New-Object System.Collections.ArrayList)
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
    <#  ffmpeg takes the current piece's sound out as a 16 kHz mono WAV. A
        seek before the input is quick on any length of file, and exact,
        because the sound is decoded.  #>
    param($Job)
    $item = $Job.Items[$Job.Index]
    $chunk = $Job.Chunks[$Job.ChunkIndex]
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $chunk.File = Join-Path $Job.Temp ('chunk_{0:000}.wav' -f $chunk.Index)
    $Job.ProgressFile = Join-Path $Job.Temp ('progress_{0:000}.txt' -f $chunk.Index)
    $argList = @('-hide_banner', '-nostdin', '-y',
        '-ss', [string]::Format($inv, '{0:F3}', $chunk.Start), '-i', $item.Path,
        '-t', [string]::Format($inv, '{0:F3}', $chunk.Length),
        '-map', '0:a:0', '-vn', '-ac', '1', '-ar', '16000', '-c:a', 'pcm_s16le',
        '-progress', $Job.ProgressFile, '-loglevel', 'error', $chunk.File)
    $Job.Process = Start-QuietProcess -Exe $Job.FFmpeg -Arguments $argList -WorkDir $Job.Temp
    $Job.OutTask = $Job.Process.StandardOutput.ReadToEndAsync()
    $Job.ErrTask = $Job.Process.StandardError.ReadToEndAsync()
    $Job.InChunk = 0.0
    $Job.Stage = 'convert'
}

function Start-TranscribeChunk {
    param($Job)
    $chunk = $Job.Chunks[$Job.ChunkIndex]
    $threads = [Math]::Max(1, [Environment]::ProcessorCount)
    $outBase = [System.IO.Path]::ChangeExtension($chunk.File, $null).TrimEnd('.')
    $cli = $Job.CpuCli
    if ($Job.UseGpu) { $cli = $Job.GpuCli }
    $argList = @('-m', $Job.ModelPath, '-f', $chunk.File, '-t', [string]$threads,
        '-l', 'en', '-oj', '-of', $outBase, '-pp')
    if ($Job.UseVad) { $argList += @('--vad', '--vad-model', $Job.VadPath) }
    $Job.Process = Start-QuietProcess -Exe $cli -Arguments $argList `
        -WorkDir (Split-Path -Parent $cli) -LineByLine
    $Job.OutTask = $Job.Process.StandardOutput.ReadLineAsync()
    $Job.ErrTask = $Job.Process.StandardError.ReadLineAsync()
    $Job.ErrTail.Clear()
    $Job.InChunk = 0.0
    $Job.Stage = 'whisper'
}

function Read-TranscribeChunkJson {
    <#  whisper-cli's JSON for one piece -> segments shifted by the piece's
        start. A piece keeps what starts inside its own 30 minutes; what
        starts in its overlap is left to the next piece, which hears it
        whole. Whatever the previous piece already covered is dropped, unless
        a segment brings at least a second of new speech.  #>
    param($Job, $Chunk)
    $jsonPath = [System.IO.Path]::ChangeExtension($Chunk.File, '.json')
    if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf)) {
        throw 'The speech-to-text engine finished without writing its results.'
    }
    $data = Read-JsonFile $jsonPath
    $limit = $Chunk.Start + $Chunk.Keep
    $last = ($Job.ChunkIndex -ge $Job.Chunks.Count - 1)
    foreach ($s in @(Get-D $data 'transcription' @())) {
        $off = Get-D $s 'offsets' $null
        $text = ([string](Get-D $s 'text' '')).Trim()
        if (-not $text -or $text -match '^\[(BLANK_AUDIO|blank_audio)\]$') { continue }
        $a = $Chunk.Start + [double](Get-D $off 'from' 0) / 1000.0
        $b = $Chunk.Start + [double](Get-D $off 'to' 0) / 1000.0
        if (-not $last -and $a -ge $limit) { continue }
        if ($a -lt $Job.LastEnd - 0.25) {
            if ($b -le $Job.LastEnd + 1.0) { continue }
            $a = $Job.LastEnd
        }
        $Job.Segments.Add([PSCustomObject]@{ Start = $a; End = $b; Text = $text })
        $Job.LastEnd = [Math]::Max($Job.LastEnd, $b)
    }
    Remove-Item -LiteralPath $jsonPath -Force -ErrorAction SilentlyContinue
}

function Step-TranscribeJob {
    <#  Moves the job along. Call on every timer tick. Returns
        @{ Percent; Eta; Status; Running }. Throws on failure.  #>
    param([Parameter(Mandatory = $true)]$Job)

    if ($Job.Stage -eq 'next') {
        $Job.Index = $Job.Index + 1
        if ($Job.Index -ge $Job.Items.Count) {
            $Job.Stage = 'done'
        } else {
            $item = $Job.Items[$Job.Index]
            $Job.Segments = New-Object System.Collections.Generic.List[object]
            $Job.LastEnd = 0.0
            $Job.Temp = Join-Path $Job.WorkRoot ('whisper_' + [Guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Force -Path $Job.Temp | Out-Null
            $Job.Chunks = @(Get-TranscribeChunks -Duration $item.Duration)
            $Job.ChunkIndex = 0
            Start-TranscribeConvert $Job
        }
    }

    $item = $null
    if ($Job.Index -ge 0 -and $Job.Index -lt $Job.Items.Count) { $item = $Job.Items[$Job.Index] }
    $fileDone = 0.0
    $pieces = ''
    if ($item -and $Job.Chunks.Count -gt 1) { $pieces = ('   (part {0} of {1})' -f ($Job.ChunkIndex + 1), $Job.Chunks.Count) }

    if ($Job.Stage -eq 'convert') {
        $chunk = $Job.Chunks[$Job.ChunkIndex]
        $Job.Status = ('Preparing the sound of {0}{1}' -f $item.Name, $pieces)
        $fileDone = $chunk.Start
        if ($Job.Process.HasExited) {
            $Job.Process.WaitForExit()
            $exit = $Job.Process.ExitCode
            $err = ''
            try { if ($Job.ErrTask.Wait(3000)) { $err = ([string]$Job.ErrTask.Result).Trim() } } catch { }
            $Job.Process.Dispose(); $Job.Process = $null
            Remove-Item -LiteralPath $Job.ProgressFile -Force -ErrorAction SilentlyContinue
            if ($exit -ne 0 -or -not (Test-Path -LiteralPath $chunk.File -PathType Leaf)) {
                throw ("Couldn't read the sound from this file.`r`n`r`n" + $err)
            }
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
        $Job.InChunk = [Math]::Min($Job.InChunk, $chunk.Keep)
        $doneInFile = $chunk.Start + $Job.InChunk
        $fileDone = $doneInFile
        $how = ''
        if ($Job.UseGpu) { $how = ' on the graphics card' }
        $Job.Status = ('Transcribing {0}{1}   {2} of {3}' -f $item.Name, $how, (Format-HMS $doneInFile), (Format-HMS $item.Duration))

        $exited = $true
        try { $exited = $Job.Process.HasExited } catch { }
        if ($exited -and -not $Job.OutTask -and -not $Job.ErrTask) {
            $Job.Process.WaitForExit()
            $exit = $Job.Process.ExitCode
            $Job.Process.Dispose(); $Job.Process = $null
            if ($exit -ne 0) {
                $why = @($Job.ErrTail | Where-Object { $_ -match '(?i)error|fail|unable|cannot|unknown' } | Select-Object -Last 3)
                if ($why.Count -eq 0) { $why = @($Job.ErrTail | Select-Object -Last 3) }
                # Try this piece again without whatever may not work on this
                # PC: the graphics card first, then voice detection.
                if ($Job.UseGpu -and $Job.CpuCli) {
                    $Job.UseGpu = $false
                    [void]$Job.Notes.Add('The graphics card version stopped with an error, so the rest ran on the processor. ' + ($why -join ' '))
                    Start-TranscribeChunk $Job
                } elseif ($Job.UseVad) {
                    $Job.UseVad = $false
                    [void]$Job.Notes.Add('Voice detection stopped with an error, so the rest ran without it. ' + ($why -join ' '))
                    Start-TranscribeChunk $Job
                } else {
                    throw ("The speech-to-text engine stopped with an error.`r`n`r`n" + ($why -join "`r`n"))
                }
            } else {
                Read-TranscribeChunkJson $Job $chunk
                Remove-Item -LiteralPath $chunk.File -Force -ErrorAction SilentlyContinue
                $Job.ChunkIndex = $Job.ChunkIndex + 1
                if ($Job.ChunkIndex -lt $Job.Chunks.Count) {
                    Start-TranscribeConvert $Job
                } else {
                    $Job.Status = 'Writing the transcript...'
                    $src = 'whisper ' + $Job.ModelName
                    if ($Job.UseVad) { $src += ', voice detection' }
                    $Job.Outputs += (Write-TranscriptFiles -Segments $Job.Segments -MediaPath $item.Path -Source $src)
                    Remove-Item -LiteralPath $Job.Temp -Recurse -Force -ErrorAction SilentlyContinue
                    $Job.Temp = ''
                    $Job.DoneSeconds = $Job.DoneSeconds + $item.Duration
                    $fileDone = 0.0
                    $Job.Stage = 'next'
                }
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
