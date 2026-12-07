# ============================================================================
#  Video Splitter - the window.
#  Launched by "Video Splitter.bat" in the folder above this one.
#  Written for Windows PowerShell 5.1, which ships with Windows.
#
#  Four tabs, passing the video along between them:
#    1 Download       a YouTube video plus its stream data (yt-dlp)
#    2 Split          even pieces, or clips cut out by timestamp
#    3 Transcribe     speech to text with whisper.cpp, free and on this PC
#    4 Best moments   ranks moments from sound, chat, most-replayed and
#                     transcript signals, then cuts the ones you tick
# ============================================================================


param([string]$OpenFile = '')

# Load WinForms first and outside the guard below, so that if anything else
# goes wrong there is always a message box available to say so. Running with
# a hidden console means an unreported crash looks like nothing happening.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# The modern-looking controls (rounded buttons, slim progress bars, the
# dashed drop zones, tabs without the old tab strip) live in Ui.cs. If they
# can't be compiled for any reason the standard controls are used instead,
# so the app still works - it just looks plainer.
$script:BtnType  = 'System.Windows.Forms.Button'
$script:BarType  = 'System.Windows.Forms.ProgressBar'
$script:DropType = 'System.Windows.Forms.Panel'
$script:TabsType = 'System.Windows.Forms.TabControl'
$script:ModernUi = $false
try {
    if (-not ('VsButton' -as [type])) {
        $uiRoot = $PSScriptRoot
        if (-not $uiRoot) { $uiRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
        Add-Type -TypeDefinition ([System.IO.File]::ReadAllText((Join-Path $uiRoot 'Ui.cs'))) `
            -Language CSharp -ReferencedAssemblies System.Windows.Forms, System.Drawing -ErrorAction Stop
    }
    $script:BtnType  = 'VsButton'
    $script:BarType  = 'VsBar'
    $script:DropType = 'VsDropPanel'
    $script:TabsType = 'VsTabs'
    $script:ModernUi = $true
    # Draw at the screen's real resolution. Without this, Windows stretches
    # the whole window as a picture on a scaled display, which blurs it.
    [void][VsUi]::SetProcessDPIAware()
} catch { }

# An exception inside a WinForms event handler never reaches the try below -
# it unwinds at the delegate boundary. With the console hidden that means a
# button that silently does nothing. This surfaces those.
[System.Windows.Forms.Application]::add_ThreadException({
    param($sender, $e)
    [System.Windows.Forms.MessageBox]::Show(
        ("Something went wrong.`r`n`r`n" + $e.Exception.Message),
        'Video Splitter', [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
})

try {

$ErrorActionPreference = 'Stop'

$AppRoot = $PSScriptRoot
if (-not $AppRoot) { $AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
. (Join-Path $AppRoot 'Engine.ps1')
. (Join-Path $AppRoot 'YouTube.ps1')
. (Join-Path $AppRoot 'Whisper.ps1')
. (Join-Path $AppRoot 'Moments.ps1')

[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

# ---------------------------------------------------------------------------
#  Look and feel
# ---------------------------------------------------------------------------

$Ink        = [System.Drawing.Color]::FromArgb(17, 24, 39)
$Muted      = [System.Drawing.Color]::FromArgb(107, 114, 128)
$Accent     = [System.Drawing.Color]::FromArgb(79, 70, 229)
$AccentHi   = [System.Drawing.Color]::FromArgb(67, 56, 202)
$AccentSoft = [System.Drawing.Color]::FromArgb(238, 242, 255)
$Good       = [System.Drawing.Color]::FromArgb(21, 128, 61)
$Bad        = [System.Drawing.Color]::FromArgb(185, 28, 28)
$Page       = [System.Drawing.Color]::FromArgb(246, 247, 250)
$Card       = [System.Drawing.Color]::White
$Line       = [System.Drawing.Color]::FromArgb(229, 231, 235)
$LineStrong = [System.Drawing.Color]::FromArgb(209, 213, 219)
$Hover      = [System.Drawing.Color]::FromArgb(243, 244, 246)
$DropIdle   = [System.Drawing.Color]::FromArgb(250, 250, 255)
$DropHot    = [System.Drawing.Color]::FromArgb(238, 242, 255)
$Stripe     = [System.Drawing.Color]::FromArgb(249, 250, 251)

function New-Font {
    param([single]$Size, [string]$Style = 'Regular', [string]$Family = 'Segoe UI')
    return New-Object System.Drawing.Font($Family, $Size, [System.Drawing.FontStyle]::$Style)
}

function New-Label {
    param([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H,
          $Font = $null, $Color = $null, [string]$Align = 'MiddleLeft')
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text
    $l.Location = New-Object System.Drawing.Point($X, $Y)
    $l.Size = New-Object System.Drawing.Size($W, $H)
    $l.TextAlign = $Align
    $l.AutoEllipsis = $true
    if ($Font) { $l.Font = $Font }
    if ($Color) { $l.ForeColor = $Color }
    $l.BackColor = [System.Drawing.Color]::Transparent
    return $l
}

function Set-ButtonStyle {
    param($Button, [switch]$Primary)
    $Button.FlatStyle = 'Flat'
    $Button.Cursor = [System.Windows.Forms.Cursors]::Hand
    if ($Primary) {
        $Button.BackColor = $Accent
        $Button.ForeColor = [System.Drawing.Color]::White
        $Button.Font = New-Font 10.5 'Regular' 'Segoe UI Semibold'
        $Button.FlatAppearance.BorderSize = 0
        $Button.FlatAppearance.MouseOverBackColor = $AccentHi
    } else {
        $Button.BackColor = $Card
        $Button.ForeColor = $Ink
        $Button.Font = New-Font 9
        $Button.FlatAppearance.BorderSize = 1
        $Button.FlatAppearance.BorderColor = $LineStrong
        $Button.FlatAppearance.MouseOverBackColor = $Hover
    }
}

function New-SmallButton {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 96, [int]$H = 27)
    $b = New-Object $script:BtnType
    $b.Text = $Text
    $b.Location = New-Object System.Drawing.Point($X, $Y)
    $b.Size = New-Object System.Drawing.Size($W, $H)
    Set-ButtonStyle $b
    return $b
}

# ---------------------------------------------------------------------------
#  State
# ---------------------------------------------------------------------------

$script:Tools        = Get-FFTools -AppRoot $AppRoot
$script:Info         = $null
$script:Spacing      = $null           # this file's keyframe spacing, seconds
$script:Job          = $null           # even-pieces job
$script:ClipJob      = $null           # timestamp-clips job
$script:Mode         = 'pieces'        # pieces | clips
$script:Output       = 'video'         # video | both | audio
$script:OutDir       = ''
$script:OutDirChosen = $false          # did the user pick the folder themselves?
$script:OutParent    = ''              # the folder they picked; runs go in a subfolder of it
$script:ModernPicker = $null           # Explorer-style folder picker: untried / works / doesn't
$script:YtDir        = ''              # where the last YouTube download was saved
$script:Phase        = 'idle'          # idle | running | done
$script:Finishing    = $false
$script:Loading      = $false          # guards Set-Source against re-entry
$script:ClipRows     = @()             # clips added on the Timestamp tab
$script:EditIndex    = -1              # which clip is back in the boxes being changed
$script:PlanCache    = $null           # last validated clip plan
$script:PlanDirty    = $true
$script:WorkDir      = Join-Path ([System.IO.Path]::GetTempPath()) 'VideoSplitterWork'

$script:LastFolder    = ''              # last folder used anywhere, for the pickers
$script:SharedVideo   = ''              # the video passed between the tabs
$script:SharedStamp   = 0               # bumped each time it changes
$script:SyncSplit     = 0               # the stamp each tab last picked up
$script:SyncTr        = 0
$script:SyncMo        = 0
$script:SyncVt        = 0
$script:Closing       = $false
$script:TrFiles       = @()             # Transcribe: chosen file(s)
$script:TrInfo        = $null
$script:TrTotal       = 0.0
$script:TrBusy        = $false
$script:TrJob         = $null
$script:TrStopAsked   = $false
$script:TrCaptions    = $null
$script:TrLastOutput  = ''
$script:MoInfo        = $null           # Best moments: the video
$script:MoSources     = $null           # what data it has
$script:MoPhase       = 'idle'          # idle | analysing | cutting
$script:MoSignalJob   = $null           # the background listening job
$script:MoCache       = $null           # @{ Path; Job } - finished listening, reused
$script:MoTranscript  = $null
$script:MoTranscriptKey = ''
$script:MoMoments     = @()
$script:MoOutDir      = ''
$script:MoOutChosen   = $false
$script:MoClipJob     = $null
$script:MoWeightsUsed = @{}
$script:MoSignalsUsed = @()
$script:MoTrSource    = ''
$script:MoStartedAt   = [DateTime]::UtcNow
$script:MoLastDir     = ''
$script:MoLastFiles   = @()             # the video files the last cut made
# The Explorer-style folder picker. Windows PowerShell 5.1's built-in folder
# dialog is the old tree view, so this asks Windows for the same window that
# opens files, set to choose folders. Compiled on first use only.
$script:FolderPickerSource = @'
using System;
using System.Runtime.InteropServices;

public static class VsFolderPicker
{
    [ComImport, Guid("DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7")]
    private class FileOpenDialogCoClass { }

    [ComImport, Guid("42F85136-DB7E-439C-85F1-E4075D135FC8"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IFileDialog
    {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
        void AddPlace(IShellItem psi, int fdap);
        void SetDefaultExtension([MarshalAs(UnmanagedType.LPWStr)] string pszDefaultExtension);
        void Close(int hr);
        void SetClientGuid(ref Guid guid);
        void ClearClientData();
        void SetFilter(IntPtr pFilter);
    }

    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem
    {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    private static extern void SHCreateItemFromParsingName(
        [MarshalAs(UnmanagedType.LPWStr)] string pszPath, IntPtr pbc,
        [MarshalAs(UnmanagedType.LPStruct)] Guid riid,
        [MarshalAs(UnmanagedType.Interface)] out IShellItem ppv);

    private const uint FOS_PICKFOLDERS = 0x00000020;
    private const uint FOS_FORCEFILESYSTEM = 0x00000040;
    private const uint FOS_PATHMUSTEXIST = 0x00000800;
    private const uint SIGDN_FILESYSPATH = 0x80058000;

    // Returns the chosen folder, or null if the person cancelled.
    public static string Pick(IntPtr owner, string title, string startIn)
    {
        IFileDialog dlg = (IFileDialog)new FileOpenDialogCoClass();
        try
        {
            uint opts;
            dlg.GetOptions(out opts);
            dlg.SetOptions(opts | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
            if (!string.IsNullOrEmpty(title)) dlg.SetTitle(title);
            dlg.SetOkButtonLabel("Use this folder");
            if (!string.IsNullOrEmpty(startIn) && System.IO.Directory.Exists(startIn))
            {
                try
                {
                    IShellItem start;
                    SHCreateItemFromParsingName(startIn, IntPtr.Zero, typeof(IShellItem).GUID, out start);
                    dlg.SetFolder(start);
                }
                catch { }
            }
            int hr = dlg.Show(owner);
            if (hr != 0) return null;
            IShellItem result;
            dlg.GetResult(out result);
            string path;
            result.GetDisplayName(SIGDN_FILESYSPATH, out path);
            return path;
        }
        finally
        {
            Marshal.ReleaseComObject(dlg);
        }
    }
}
'@

# ---------------------------------------------------------------------------
#  Window
# ---------------------------------------------------------------------------

$DesignW = 760
$DesignH = 900

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Video Splitter'
$form.ClientSize = New-Object System.Drawing.Size($DesignW, $DesignH)
$form.MinimumSize = New-Object System.Drawing.Size(640, 560)
$form.StartPosition = 'CenterScreen'
$form.BackColor = $Page
$form.Font = New-Font 9
# The window does its own scaling for the screen's DPI (Apply-UiScale and
# the Set-*Layout functions), from the real DPI measured below. Windows
# Forms' own auto-scaling can't be trusted here: it sometimes reads 96 DPI
# while the text is drawn at the real DPI, which clips every label.
$form.AutoScaleMode = 'None'
$form.AutoScroll = $true
$form.MaximizeBox = $false
$form.AllowDrop = $true

$iconPath = Join-Path $AppRoot 'icon.ico'
if (Test-Path -LiteralPath $iconPath) {
    try { $form.Icon = New-Object System.Drawing.Icon($iconPath) } catch { }
}

$script:UiScale = 1.0
try {
    $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
    $script:UiScale = [Math]::Max(1.0, $g.DpiY / 96.0)
    $g.Dispose()
} catch { }

function Get-Scale { return $script:UiScale }

function Get-Box {
    <#  The content column of a page: at most 716 px wide (at 100%),
        centred, with a margin either side. Returns @(left, width).  #>
    param([int]$W, [int]$Min = 300)
    $s = Get-Scale
    $inner = [Math]::Min([int](716 * $s), $W - 2 * [int](22 * $s))
    $inner = [Math]::Max([int]($Min * $s), $inner)
    $left = [int][Math]::Max([int](8 * $s), ($W - $inner) / 2)
    return @($left, $inner)
}

function New-Heading {
    param([string]$Text, $Parent)
    $l = New-Label $Text 0 0 300 18 (New-Font 8.5 'Regular' 'Segoe UI Semibold') $Muted
    $Parent.Controls.Add($l)
    return $l
}

function New-Bar {
    param($Parent)
    $b = New-Object $script:BarType
    $b.Style = 'Continuous'
    $b.ForeColor = $Accent
    $b.Minimum = 0
    $b.Maximum = 1000
    $b.Visible = $false
    $Parent.Controls.Add($b)
    return $b
}

function New-BigButton {
    param([string]$Text, $Parent)
    $b = New-Object $script:BtnType
    $b.Text = $Text
    Set-ButtonStyle $b -Primary
    $Parent.Controls.Add($b)
    return $b
}

function New-ResultBox {
    param($Parent)
    $t = New-Object System.Windows.Forms.TextBox
    $t.Multiline = $true
    $t.ReadOnly = $true
    $t.ScrollBars = 'Both'
    $t.WordWrap = $false
    $t.BackColor = $Card
    $t.BorderStyle = 'Fixed3D'
    $t.Font = New-Font 9 'Regular' 'Consolas'
    $t.Visible = $false
    $Parent.Controls.Add($t)
    return $t
}

function New-PathBox {
    param($Parent, [string]$Text = '')
    $t = New-Object System.Windows.Forms.TextBox
    $t.ReadOnly = $true
    $t.BackColor = $Card
    $t.BorderStyle = 'Fixed3D'
    $t.Font = New-Font 9
    $t.Text = $Text
    $Parent.Controls.Add($t)
    return $t
}

function New-DropPanel {
    <#  The "drag a file here, or click to browse" box. Returns its parts.  #>
    param($Parent, [string]$Title, [string]$Sub)
    $p = New-Object $script:DropType
    $p.BackColor = $DropIdle
    if (-not $script:ModernUi) { $p.BorderStyle = 'FixedSingle' }
    $p.AllowDrop = $true
    $p.Cursor = [System.Windows.Forms.Cursors]::Hand
    $Parent.Controls.Add($p)
    $t = New-Label $Title 0 0 100 24 (New-Font 11.5 'Regular' 'Segoe UI Semibold') $Ink 'MiddleCenter'
    $u = New-Label $Sub 0 0 100 20 (New-Font 9) $Muted 'MiddleCenter'
    $k = New-Label '' 0 0 100 18 (New-Font 8) $Muted 'MiddleCenter'
    $p.Controls.Add($t); $p.Controls.Add($u); $p.Controls.Add($k)
    return [PSCustomObject]@{ Panel = $p; Title = $t; Sub = $u; Keys = $k; IdleTitle = $Title; IdleSub = $Sub }
}

function Set-DropBounds {
    param($Drop, [int]$X, [int]$Y, [int]$W, [int]$H)
    $s = Get-Scale
    $Drop.Panel.SetBounds($X, $Y, $W, $H)
    $iw = [Math]::Max(10, $Drop.Panel.ClientSize.Width - [int](16 * $s))
    $ih = $Drop.Panel.ClientSize.Height
    if ($ih -ge [int](70 * $s)) {
        $Drop.Title.SetBounds([int](8 * $s), [int](8 * $s), $iw, [int](24 * $s))
        $Drop.Sub.SetBounds([int](8 * $s), [int](32 * $s), $iw, [int](20 * $s))
        $Drop.Keys.SetBounds([int](8 * $s), [int](52 * $s), $iw, [int](18 * $s))
        $Drop.Keys.Visible = $true
    } else {
        $Drop.Title.SetBounds([int](8 * $s), [int](4 * $s), $iw, [int](24 * $s))
        $Drop.Sub.SetBounds([int](8 * $s), [int](28 * $s), $iw, [int](20 * $s))
        $Drop.Keys.Visible = $false
    }
}

# --- header ---------------------------------------------------------------
$header = New-Object System.Windows.Forms.Panel
$header.Dock = 'Top'
$header.Height = 108
$header.BackColor = $Card
$form.Controls.Add($header)

# The badge: a rounded accent square with the app's initials.
$badge = New-Object $script:BtnType
$badge.Text = 'VS'
Set-ButtonStyle $badge -Primary
$badge.Font = New-Font 10 'Bold'
$badge.FlatAppearance.MouseOverBackColor = $Accent
$badge.Cursor = [System.Windows.Forms.Cursors]::Default
$badge.TabStop = $false
$badge.Location = New-Object System.Drawing.Point(24, 16)
$badge.Size = New-Object System.Drawing.Size(38, 38)
$header.Controls.Add($badge)

$appTitle = New-Label 'Video Splitter' 0 0 400 40 (New-Font 16 'Regular' 'Segoe UI Semibold') $Ink
$header.Controls.Add($appTitle)

# The app's own tab buttons (the tab control below has no tab strip).
$navButtons = @()
$navNames = @('Download', 'Split', 'Transcribe', 'Best moments', 'Vertical')
for ($i = 0; $i -lt $navNames.Count; $i++) {
    $nb = New-Object $script:BtnType
    $nb.Text = $navNames[$i]
    Set-ButtonStyle $nb
    $nb.FlatAppearance.BorderSize = 0
    $nb.Font = New-Font 10 'Regular' 'Segoe UI Semibold'
    $nb.Tag = $i
    $nb.TabStop = $false
    $header.Controls.Add($nb)
    $navButtons += $nb
}

function Set-HeaderLayout {
    <#  Badge and title on the first row, the tab buttons on the second,
        each button as wide as its text needs.  #>
    $s = Get-Scale
    $header.Height = [int](100 * $s)
    $x0 = [int](24 * $s)
    $badge.SetBounds($x0, [int](14 * $s), [int](36 * $s), [int](36 * $s))
    $tw = [System.Windows.Forms.TextRenderer]::MeasureText($appTitle.Text, $appTitle.Font).Width + [int](12 * $s)
    $appTitle.SetBounds($x0 + [int](46 * $s), [int](12 * $s), $tw, [int](40 * $s))
    $x = $x0 - [int](8 * $s)
    foreach ($b in $navButtons) {
        $w = [System.Windows.Forms.TextRenderer]::MeasureText($b.Text, $b.Font).Width + [int](36 * $s)
        $b.SetBounds($x, [int](58 * $s), $w, [int](34 * $s))
        $x += $w + [int](6 * $s)
    }
}

$rule = New-Object System.Windows.Forms.Panel
$rule.Dock = 'Bottom'
$rule.Height = 1
$rule.BackColor = $Line
$header.Controls.Add($rule)

# --- the four main tabs ---------------------------------------------------
# The tab control is anchored to the form (it is added at the form's design
# size, so that works). Everything INSIDE each page is placed by hand from the
# page's real size by the Set-*Layout functions below - anchoring inside tab
# pages is measured from whatever size the page had when each control was
# added, which is not the size it ends up.
$main = New-Object $script:TabsType
$main.Location = New-Object System.Drawing.Point(0, 100)
$main.Size = New-Object System.Drawing.Size($DesignW, ($DesignH - 100))
$main.Anchor = 'Top,Bottom,Left,Right'
$main.Font = New-Font 10 'Bold'
$main.Padding = New-Object System.Drawing.Point(18, 6)
$form.Controls.Add($main)

function New-MainPage {
    param([string]$Text)
    $p = New-Object System.Windows.Forms.TabPage
    $p.Text = $Text
    $p.UseVisualStyleBackColor = $false
    $p.BackColor = $Page
    $p.Font = New-Font 9
    $p.AllowDrop = $true
    $main.TabPages.Add($p)
    return $p
}
$pgDl    = New-MainPage '1  Download'
$pgSplit = New-MainPage '2  Split'
$pgTr    = New-MainPage '3  Transcribe'
$pgMo    = New-MainPage '4  Best moments'
$pgVt    = New-MainPage '5  Vertical'

# ===========================================================================
#  Tab 1: Download from YouTube
# ===========================================================================

$dlUrlLbl = New-Heading 'YOUTUBE LINK' $pgDl
$dlUrl = New-Object System.Windows.Forms.TextBox
$dlUrl.Font = New-Font 10.5
$dlUrl.BorderStyle = 'Fixed3D'
$pgDl.Controls.Add($dlUrl)

$dlDirLbl = New-Heading 'SAVE THE VIDEO IN' $pgDl
$dlDir = New-PathBox $pgDl
$dlDirBtn = New-SmallButton 'Change...' 0 0 112 30
$pgDl.Controls.Add($dlDirBtn)

$dlExtras = New-Object System.Windows.Forms.CheckBox
$dlExtras.Text = 'Also save the stream data'
$dlExtras.Font = New-Font 9.5 'Bold'
$dlExtras.Checked = $true
$pgDl.Controls.Add($dlExtras)
$dlExtrasNote = New-Label ('Views, likes, chapters, the "most replayed" graph, the chat replay, captions and ' +
    'top comments - plus a readable stats summary and a minute-by-minute spreadsheet. The Best moments tab uses all of it.') `
    0 0 100 34 (New-Font 8.5) $Muted 'TopLeft'
$pgDl.Controls.Add($dlExtrasNote)

# One-click pipeline: after the download, carry on by itself.
$dlAutoTr = New-Object System.Windows.Forms.CheckBox
$dlAutoTr.Text = 'Then transcribe it'
$dlAutoTr.Font = New-Font 9.5 'Bold'
$pgDl.Controls.Add($dlAutoTr)
$dlAutoMo = New-Object System.Windows.Forms.CheckBox
$dlAutoMo.Text = 'Then find and cut the best moments'
$dlAutoMo.Font = New-Font 9.5 'Bold'
$pgDl.Controls.Add($dlAutoMo)
$dlAutoNote = New-Label 'Uses the Transcribe and Best moments tab settings. Start it and come back later.' `
    0 0 100 18 (New-Font 8.5) $Muted
$pgDl.Controls.Add($dlAutoNote)

$dlGo = New-BigButton 'Download' $pgDl
$dlBar = New-Bar $pgDl
$dlStatus = New-Label '' 0 0 100 40 (New-Font 9) $Muted 'TopLeft'
$pgDl.Controls.Add($dlStatus)
$dlStop = New-SmallButton 'Cancel' 0 0 112 28
$dlStop.Visible = $false
$pgDl.Controls.Add($dlStop)

$dlBatch = New-SmallButton 'Run on videos already on this PC...' 0 0 260 32
$dlBatch.Font = New-Font 9 'Regular' 'Segoe UI Semibold'
$pgDl.Controls.Add($dlBatch)
$dlPipeStatus = New-Label '' 0 0 100 32 (New-Font 9) $Ink
$pgDl.Controls.Add($dlPipeStatus)
$dlPipeStop = New-SmallButton 'Stop the run' 0 0 112 30
$dlPipeStop.Visible = $false
$pgDl.Controls.Add($dlPipeStop)

$dlDoneHead = New-Label '' 0 0 100 22 (New-Font 10 'Bold') $Good
$dlDoneHead.Visible = $false
$pgDl.Controls.Add($dlDoneHead)
$dlResult = New-ResultBox $pgDl
$dlOpen = New-SmallButton 'Open folder' 0 0 112 30
$dlOpen.Visible = $false
$pgDl.Controls.Add($dlOpen)

$dlNextLbl = New-Heading 'WHAT NEXT?' $pgDl
$dlNextLbl.Visible = $false
$dlToSplit = New-SmallButton 'Split this video' 0 0 150 36
$dlToTr    = New-SmallButton 'Transcribe it' 0 0 150 36
$dlToMo    = New-SmallButton 'Find best moments' 0 0 150 36
foreach ($b in @($dlToSplit, $dlToTr, $dlToMo)) {
    $b.Font = New-Font 10 'Bold'
    $b.ForeColor = $Accent
    $b.Visible = $false
    $pgDl.Controls.Add($b)
}

function Set-DownloadLayout {
    $s = Get-Scale
    $W = $pgDl.ClientSize.Width
    $box = Get-Box $W
    $pad = $box[0]
    $inner = $box[1]
    $btnW = [int](112 * $s)
    $y = [int](16 * $s)
    $dlUrlLbl.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](20 * $s)
    $dlUrl.SetBounds($pad, $y, $inner, $dlUrl.PreferredHeight); $y += $dlUrl.PreferredHeight + [int](16 * $s)
    $dlDirLbl.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](20 * $s)
    $dlDir.SetBounds($pad, $y + [int](2 * $s), $inner - $btnW - [int](8 * $s), $dlDir.PreferredHeight)
    $dlDirBtn.SetBounds($pad + $inner - $btnW, $y, $btnW, [int](30 * $s)); $y += [int](44 * $s)
    $dlExtras.SetBounds($pad, $y, $inner, [int](22 * $s)); $y += [int](22 * $s)
    $dlExtrasNote.SetBounds($pad + [int](18 * $s), $y, $inner - [int](18 * $s), [int](34 * $s)); $y += [int](40 * $s)
    $dlAutoTr.SetBounds($pad, $y, [int](190 * $s), [int](24 * $s))
    $dlAutoMo.SetBounds($pad + [int](200 * $s), $y, $inner - [int](200 * $s), [int](24 * $s)); $y += [int](24 * $s)
    $dlAutoNote.SetBounds($pad + [int](18 * $s), $y, $inner - [int](18 * $s), [int](18 * $s)); $y += [int](28 * $s)
    $dlGo.SetBounds($pad, $y, $inner, [int](44 * $s)); $y += [int](54 * $s)
    $dlBar.SetBounds($pad, $y, $inner, [int](16 * $s)); $y += [int](22 * $s)
    $dlStatus.SetBounds($pad, $y, $inner - $btnW - [int](8 * $s), [int](40 * $s))
    $dlStop.SetBounds($pad + $inner - $btnW, $y, $btnW, [int](28 * $s)); $y += [int](44 * $s)
    $y += [int](4 * $s)
    $dlBatch.SetBounds($pad, $y, [int](260 * $s), [int](32 * $s))
    $dlPipeStop.SetBounds($pad + $inner - $btnW, $y + [int](1 * $s), $btnW, [int](30 * $s))
    $dlPipeStatus.SetBounds($pad + [int](270 * $s), $y, $inner - [int](270 * $s) - $btnW - [int](8 * $s), [int](32 * $s))
    $y += [int](44 * $s)
    $dlDoneHead.SetBounds($pad, $y, $inner, [int](22 * $s)); $y += [int](24 * $s)
    $dlResult.SetBounds($pad, $y, $inner, [int](78 * $s)); $y += [int](84 * $s)
    $dlOpen.SetBounds($pad + $inner - $btnW, $y, $btnW, [int](30 * $s)); $y += [int](44 * $s)
    $dlNextLbl.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](22 * $s)
    $bw = [int](($inner - 2 * [int](10 * $s)) / 3)
    $x = $pad
    foreach ($b in @($dlToSplit, $dlToTr, $dlToMo)) {
        $b.SetBounds($x, $y, $bw, [int](38 * $s))
        $x += $bw + [int](10 * $s)
    }
}
$pgDl.Add_Resize({ Set-DownloadLayout })

# ===========================================================================
#  Tab 2: Split (the original app)
# ===========================================================================

$lblStep1 = New-Heading 'STEP 1     CHOOSE A VIDEO' $pgSplit
$splitDrop = New-DropPanel $pgSplit 'Drag a video here, or click to browse' `
    'MP4, MOV, MKV, M4V or AVI  -  or use the Download tab'
$drop = $splitDrop.Panel
$dropTitle = $splitDrop.Title
$dropSub = $splitDrop.Sub
$dropKeys = $splitDrop.Keys

$ytLink = New-Object System.Windows.Forms.LinkLabel
$ytLink.Text = 'Download from YouTube...'
$ytLink.TextAlign = 'MiddleRight'
$ytLink.Font = New-Font 9 'Bold'
$ytLink.LinkColor = $Accent
$ytLink.ActiveLinkColor = $AccentHi
$ytLink.LinkBehavior = 'HoverUnderline'
$ytLink.BackColor = [System.Drawing.Color]::Transparent
$pgSplit.Controls.Add($ytLink)

$lblStep2 = New-Heading 'STEP 2     WHERE TO SAVE THEM' $pgSplit
$outBox = New-PathBox $pgSplit 'Pick a video first - a folder gets suggested automatically'
$outBox.ForeColor = $Muted
$browseOut = New-SmallButton 'Change...' 0 0 112 30
$pgSplit.Controls.Add($browseOut)

$lblStep3 = New-Heading 'STEP 3     HOW TO CUT IT' $pgSplit

# What to save: the video, the video plus a separate audio file, or only the
# audio. Sits at the right of the Step 3 heading and applies to both tabs.
$saveLabel = New-Label 'SAVE' 0 0 44 22 (New-Font 8 'Bold') $Muted 'MiddleRight'
$pgSplit.Controls.Add($saveLabel)

$saveAs = New-Object System.Windows.Forms.ComboBox
$saveAs.DropDownStyle = 'DropDownList'
$saveAs.Font = New-Font 9
[void]$saveAs.Items.Add('Video')
[void]$saveAs.Items.Add('Video + separate audio file')
[void]$saveAs.Items.Add('Audio only')
$saveAs.SelectedIndex = 0
$pgSplit.Controls.Add($saveAs)

$tabs = New-Object $script:TabsType
$tabs.Font = New-Font 9.5
$tabs.Size = New-Object System.Drawing.Size(700, 300)
$pgSplit.Controls.Add($tabs)

# Even pieces / Timestamp clips switch (the tab control has no tab strip).
$segEven = New-Object $script:BtnType
$segEven.Text = 'Even pieces'
$segClips = New-Object $script:BtnType
$segClips.Text = 'Timestamp clips'
foreach ($b in @($segEven, $segClips)) {
    Set-ButtonStyle $b
    $b.Font = New-Font 9.5 'Regular' 'Segoe UI Semibold'
    $pgSplit.Controls.Add($b)
}

# A rounded white card behind the two cutting tabs.
$splitCard = $null
if ($script:ModernUi) {
    $splitCard = New-Object VsCard
    $splitCard.BackColor = $Card
    $splitCard.BorderColor = $Line
    $pgSplit.Controls.Add($splitCard)
    $splitCard.SendToBack()
}

$tabEven = New-Object System.Windows.Forms.TabPage
$tabEven.Text = '   Even pieces   '
$tabEven.UseVisualStyleBackColor = $false
$tabEven.BackColor = $Card
$tabs.TabPages.Add($tabEven)

$tabClips = New-Object System.Windows.Forms.TabPage
$tabClips.Text = '   Timestamp clips   '
$tabClips.UseVisualStyleBackColor = $false
$tabClips.BackColor = $Card
$tabs.TabPages.Add($tabClips)

# ---- sub-tab one: even pieces ----
$tabEven.Controls.Add((New-Label 'Cut the whole video into' 20 28 170 30 (New-Font 10) $Ink))

$spin = New-Object System.Windows.Forms.NumericUpDown
$spin.Location = New-Object System.Drawing.Point(196, 26)
$spin.Size = New-Object System.Drawing.Size(74, 30)
$spin.Minimum = 2
$spin.Maximum = 99
$spin.Value = 10
$spin.Font = New-Font 11
$spin.TextAlign = 'Center'
$tabEven.Controls.Add($spin)

$tabEven.Controls.Add((New-Label 'equal pieces' 280 28 200 30 (New-Font 10) $Ink))

$eachNote = New-Label '' 20 70 580 20 (New-Font 9) $Muted
$tabEven.Controls.Add($eachNote)

$tabEven.Controls.Add((New-Label 'Every piece runs straight into the next, with none of the video left out.' `
    20 108 580 20 (New-Font 9) $Muted))
$tabEven.Controls.Add((New-Label 'Cuts land on the nearest keyframe, so pieces come out within a few seconds' `
    20 128 580 20 (New-Font 9) $Muted))
$tabEven.Controls.Add((New-Label 'of dead even. That is what makes it possible to avoid re-encoding.' `
    20 148 580 20 (New-Font 9) $Muted))

# ---- tab two: timestamp clips ----
# Three plain boxes and an Add button; added clips collect in the list below.
# Positions are set by Set-ClipsLayout (further down) from the tab's actual
# size, so nothing can be squeezed out of sight on a scaled display.
$lblStart = New-Label 'START' 0 0 100 18 (New-Font 8 'Bold') $Muted
$lblEnd   = New-Label 'END' 0 0 100 18 (New-Font 8 'Bold') $Muted
$lblName  = New-Label 'NAME  (optional)' 0 0 200 18 (New-Font 8 'Bold') $Muted
$tabClips.Controls.Add($lblStart)
$tabClips.Controls.Add($lblEnd)
$tabClips.Controls.Add($lblName)

function New-EntryBox {
    $t = New-Object System.Windows.Forms.TextBox
    $t.Font = New-Font 11
    $t.BorderStyle = 'Fixed3D'
    $t.BackColor = $Card
    $t.ForeColor = $Ink
    return $t
}
$tbStart = New-EntryBox
$tbEnd   = New-EntryBox
$tbName  = New-EntryBox
$tbStart.TabIndex = 0
$tbEnd.TabIndex = 1
$tbName.TabIndex = 2
$tabClips.Controls.Add($tbStart)
$tabClips.Controls.Add($tbEnd)
$tabClips.Controls.Add($tbName)

$btnAdd = New-Object $script:BtnType
$btnAdd.Text = 'Add clip'
Set-ButtonStyle $btnAdd -Primary
$btnAdd.Font = New-Font 10 'Bold'
$btnAdd.TabIndex = 3
$tabClips.Controls.Add($btnAdd)

$entryNote = New-Label 'Type times like 1:30, 12:05 or 1:02:45, then press Enter or Add clip.' `
    0 0 600 18 (New-Font 8.5) $Muted
$tabClips.Controls.Add($entryNote)

$clipList = New-Object System.Windows.Forms.ListView
$clipList.View = 'Details'
$clipList.FullRowSelect = $true
$clipList.GridLines = $false
$clipList.MultiSelect = $true
$clipList.HideSelection = $false
$clipList.HeaderStyle = 'Nonclickable'
$clipList.Font = New-Font 10
$clipList.BorderStyle = 'Fixed3D'
$clipList.TabIndex = 4
[void]$clipList.Columns.Add('#', 40)
[void]$clipList.Columns.Add('Start', 100)
[void]$clipList.Columns.Add('End', 100)
[void]$clipList.Columns.Add('Length', 80)
[void]$clipList.Columns.Add('Name', 250)
$tabClips.Controls.Add($clipList)

$btnPaste  = New-SmallButton 'Paste list'   0 0 96
$btnEdit   = New-SmallButton 'Edit'         0 0 70
$btnRemove = New-SmallButton 'Remove'       0 0 80
$btnClear  = New-SmallButton 'Clear all'    0 0 84
$tabClips.Controls.Add($btnPaste)
$tabClips.Controls.Add($btnEdit)
$tabClips.Controls.Add($btnRemove)
$tabClips.Controls.Add($btnClear)

$clipNote = New-Label 'Double-click a clip to change it.' 0 0 200 27 (New-Font 8) $Muted
$tabClips.Controls.Add($clipNote)

$clipSummary = New-Label '' 0 0 600 18 (New-Font 9) $Muted
$tabClips.Controls.Add($clipSummary)

function Set-ClipsLayout {
    <#  Places everything on the clips tab from its real size. Done by hand
        because anchoring inside a tab page is measured from whatever size
        the page happened to have when each control was added.  #>
    $s = Get-Scale
    $w = $tabClips.ClientSize.Width
    $h = $tabClips.ClientSize.Height
    $pad = [int](14 * $s)
    $gap = [int](8 * $s)
    $inner = [Math]::Max([int](300 * $s), $w - 2 * $pad)

    $boxH = $tbStart.PreferredHeight
    $timeW = [int](104 * $s)
    $addW = [int](100 * $s)
    $y = [int](10 * $s)
    $lblStart.SetBounds($pad, $y, $timeW, [int](18 * $s))
    $lblEnd.SetBounds($pad + $timeW + $gap, $y, $timeW, [int](18 * $s))
    $nameX = $pad + 2 * ($timeW + $gap)
    $nameW = [Math]::Max([int](80 * $s), $inner - (2 * ($timeW + $gap)) - $addW - $gap)
    $lblName.SetBounds($nameX, $y, $nameW, [int](18 * $s))

    $y += [int](19 * $s)
    $tbStart.SetBounds($pad, $y, $timeW, $boxH)
    $tbEnd.SetBounds($pad + $timeW + $gap, $y, $timeW, $boxH)
    $tbName.SetBounds($nameX, $y, $nameW, $boxH)
    $btnAdd.SetBounds($nameX + $nameW + $gap, $y - 1, $addW, $boxH + 2)

    $y += $boxH + [int](4 * $s)
    $entryNote.SetBounds($pad, $y, $inner, [int](18 * $s))

    $btnH = [int](27 * $s)
    $sumH = [int](20 * $s)
    $sumY = $h - $sumH - [int](6 * $s)
    $btnY = $sumY - $btnH - [int](6 * $s)
    $listY = $y + [int](22 * $s)
    $listH = [Math]::Max([int](60 * $s), $btnY - $gap - $listY)
    $clipList.SetBounds($pad, $listY, $inner, $listH)

    $x = $pad
    foreach ($b in @($btnPaste, $btnEdit, $btnRemove, $btnClear)) {
        $b.SetBounds($x, $btnY, $b.Width, $btnH)
        $x += $b.Width + $gap
    }
    $clipNote.SetBounds($x + $gap, $btnY, [Math]::Max(0, $pad + $inner - $x - $gap), $btnH)
    $clipSummary.SetBounds($pad, $sumY, $inner, $sumH)

    # Column widths aren't scaled for DPI by WinForms, so do it here. The
    # Name column takes whatever width is left.
    $base = @(40, 100, 100, 80)
    $used = 0
    for ($i = 0; $i -lt 4; $i++) {
        $clipList.Columns[$i].Width = [int]($base[$i] * $s)
        $used += $clipList.Columns[$i].Width
    }
    $clipList.Columns[4].Width = [Math]::Max([int](120 * $s), $clipList.ClientSize.Width - $used - 4)
}
$tabClips.Add_Resize({ Set-ClipsLayout })


# --- go -------------------------------------------------------------------
$go = New-BigButton 'Split Video' $pgSplit
$go.Enabled = $false

# --- progress -------------------------------------------------------------
$bar = New-Bar $pgSplit
$status = New-Label '' 0 0 100 24 (New-Font 9) $Muted
$pgSplit.Controls.Add($status)
$cancel = New-SmallButton 'Cancel' 0 0 112 28
$cancel.Visible = $false
$pgSplit.Controls.Add($cancel)

# --- results --------------------------------------------------------------
$resultHead = New-Label '' 0 0 100 22 (New-Font 10 'Bold') $Good
$resultHead.Visible = $false
$pgSplit.Controls.Add($resultHead)
$resultBox = New-ResultBox $pgSplit

$openFolder = New-SmallButton 'Open Folder' 0 0 112 30
$openFolder.Visible = $false
$pgSplit.Controls.Add($openFolder)

$again = New-SmallButton 'Start Over' 0 0 112 30
$again.Visible = $false
$pgSplit.Controls.Add($again)

function Set-SplitLayout {
    $s = Get-Scale
    $W = $pgSplit.ClientSize.Width
    $H = $pgSplit.ClientSize.Height
    $box = Get-Box $W
    $pad = $box[0]
    $inner = $box[1]
    $btnW = [int](112 * $s)
    $y = [int](12 * $s)
    $lblStep1.SetBounds($pad, $y, [int](300 * $s), [int](18 * $s))
    $ytLink.SetBounds($pad + $inner - [int](220 * $s), $y - [int](1 * $s), [int](220 * $s), [int](20 * $s))
    $y += [int](20 * $s)
    Set-DropBounds $splitDrop $pad $y $inner ([int](80 * $s))
    $y += [int](92 * $s)
    $lblStep2.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](20 * $s)
    $outBox.SetBounds($pad, $y + [int](2 * $s), $inner - $btnW - [int](8 * $s), $outBox.PreferredHeight)
    $browseOut.SetBounds($pad + $inner - $btnW, $y, $btnW, [int](30 * $s)); $y += [int](40 * $s)
    $comboW = [int](222 * $s)
    $lblStep3.SetBounds($pad, $y, [int](300 * $s), [int](18 * $s))
    $y += [int](22 * $s)
    $segW = [int](150 * $s)
    $segEven.SetBounds($pad, $y, $segW, [int](32 * $s))
    $segClips.SetBounds($pad + $segW + [int](6 * $s), $y, $segW, [int](32 * $s))
    $saveAs.SetBounds($pad + $inner - $comboW, $y + [int](4 * $s), $comboW, $saveAs.PreferredHeight)
    $saveLabel.SetBounds($pad + $inner - $comboW - [int](50 * $s), $y + [int](4 * $s), [int](44 * $s), [int](22 * $s))
    $y += [int](42 * $s)

    # From the bottom up: buttons, results, status, bar, the big button.
    $yb = $H - [int](10 * $s) - [int](30 * $s)
    $again.SetBounds($pad + $inner - $btnW, $yb, $btnW, [int](30 * $s))
    $openFolder.SetBounds($pad + $inner - 2 * $btnW - [int](8 * $s), $yb, $btnW, [int](30 * $s))
    $yr = $yb - [int](6 * $s) - [int](84 * $s)
    $resultBox.SetBounds($pad, $yr, $inner, [int](84 * $s))
    $resultHead.SetBounds($pad, $yr - [int](24 * $s), $inner, [int](22 * $s))
    $ys = $yr - [int](26 * $s) - [int](30 * $s)
    $status.SetBounds($pad, $ys, $inner - $btnW - [int](8 * $s), [int](24 * $s))
    $cancel.SetBounds($pad + $inner - $btnW, $ys - [int](2 * $s), $btnW, [int](28 * $s))
    $ybar = $ys - [int](6 * $s) - [int](16 * $s)
    $bar.SetBounds($pad, $ybar, $inner, [int](16 * $s))
    $ygo = $ybar - [int](10 * $s) - [int](44 * $s)
    $go.SetBounds($pad, $ygo, $inner, [int](44 * $s))
    $tabsH = [Math]::Max([int](170 * $s), $ygo - [int](10 * $s) - $y)
    if ($splitCard) {
        $inset = [int](8 * $s)
        $splitCard.SetBounds($pad, $y, $inner, $tabsH)
        $tabs.SetBounds($pad + $inset, $y + $inset, $inner - 2 * $inset, $tabsH - 2 * $inset)
    } else {
        $tabs.SetBounds($pad, $y, $inner, $tabsH)
    }
}
$pgSplit.Add_Resize({ Set-SplitLayout })

# ===========================================================================
#  Tab 3: Transcribe (whisper.cpp, free and on this PC)
# ===========================================================================

$trStep1 = New-Heading 'STEP 1     WHAT TO TRANSCRIBE' $pgTr
$trDrop = New-DropPanel $pgTr 'Drag a video or audio file here, or click to browse' `
    'MP4, MKV, MOV, M4A, MP3, WAV...  -  pick several audio files to do them all'

$trStep2 = New-Heading 'STEP 2     SPEED OR ACCURACY' $pgTr
$trRadios = [ordered]@{}
foreach ($k in $script:WhisperModels.Keys) {
    $r = New-Object System.Windows.Forms.RadioButton
    $r.Font = New-Font 9.5
    $r.Tag = $k
    $r.AutoEllipsis = $true
    $pgTr.Controls.Add($r)
    $trRadios[$k] = $r
}
$trRadios['balanced'].Checked = $true

# Faster and cleaner: the graphics card, and voice detection.
$trGpu = New-Object System.Windows.Forms.CheckBox
$trGpu.Font = New-Font 9.5
$trGpu.AutoEllipsis = $true
$trGpu.Checked = $true            # turned off by itself where there is no NVIDIA card
$pgTr.Controls.Add($trGpu)
$trVad = New-Object System.Windows.Forms.CheckBox
$trVad.Text = 'Skip silence and music (voice detection)  -  stops it making up lines where nobody talks'
$trVad.Font = New-Font 9.5
$trVad.AutoEllipsis = $true
$trVad.Checked = $true
$pgTr.Controls.Add($trVad)
$trNote = New-Label '' 0 0 100 34 (New-Font 8.5) $Muted 'TopLeft'
$pgTr.Controls.Add($trNote)

$trCapNote = New-Label 'YouTube captions were saved with this video - a free transcript is already here.' `
    0 0 100 20 (New-Font 9) $Ink
$trCapNote.Visible = $false
$pgTr.Controls.Add($trCapNote)
$trCapBtn = New-SmallButton 'Use YouTube captions instead (instant)' 0 0 280 30
$trCapBtn.Font = New-Font 9 'Bold'
$trCapBtn.ForeColor = $Accent
$trCapBtn.Visible = $false
$pgTr.Controls.Add($trCapBtn)

$trGo = New-BigButton 'Transcribe' $pgTr
$trGo.Enabled = $false
$trBar = New-Bar $pgTr
$trStatus = New-Label '' 0 0 100 40 (New-Font 9) $Muted 'TopLeft'
$pgTr.Controls.Add($trStatus)
$trStop = New-SmallButton 'Cancel' 0 0 112 28
$trStop.Visible = $false
$pgTr.Controls.Add($trStop)

$trDoneHead = New-Label '' 0 0 100 22 (New-Font 10 'Bold') $Good
$trDoneHead.Visible = $false
$pgTr.Controls.Add($trDoneHead)
$trResult = New-ResultBox $pgTr
$trOpen = New-SmallButton 'Open folder' 0 0 112 30
$trOpen.Visible = $false
$pgTr.Controls.Add($trOpen)
$trToMo = New-SmallButton 'Find best moments' 0 0 160 30
$trToMo.Font = New-Font 9 'Bold'
$trToMo.ForeColor = $Accent
$trToMo.Visible = $false
$pgTr.Controls.Add($trToMo)

function Set-TranscribeLayout {
    $s = Get-Scale
    $W = $pgTr.ClientSize.Width
    $H = $pgTr.ClientSize.Height
    $box = Get-Box $W
    $pad = $box[0]
    $inner = $box[1]
    $btnW = [int](112 * $s)
    $y = [int](12 * $s)
    $trStep1.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](20 * $s)
    Set-DropBounds $trDrop $pad $y $inner ([int](80 * $s)); $y += [int](94 * $s)
    $trStep2.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](22 * $s)
    foreach ($r in $trRadios.Values) {
        $r.SetBounds($pad + [int](4 * $s), $y, $inner - [int](4 * $s), [int](24 * $s)); $y += [int](26 * $s)
    }
    $y += [int](4 * $s)
    $trGpu.SetBounds($pad + [int](4 * $s), $y, $inner - [int](4 * $s), [int](24 * $s)); $y += [int](26 * $s)
    $trVad.SetBounds($pad + [int](4 * $s), $y, $inner - [int](4 * $s), [int](24 * $s)); $y += [int](26 * $s)
    $trNote.SetBounds($pad + [int](4 * $s), $y + [int](2 * $s), $inner - [int](4 * $s), [int](34 * $s)); $y += [int](42 * $s)
    $trCapNote.SetBounds($pad, $y, $inner, [int](20 * $s)); $y += [int](22 * $s)
    $trCapBtn.SetBounds($pad, $y, [int](300 * $s), [int](30 * $s)); $y += [int](44 * $s)
    $trGo.SetBounds($pad, $y, $inner, [int](44 * $s)); $y += [int](54 * $s)
    $trBar.SetBounds($pad, $y, $inner, [int](16 * $s)); $y += [int](22 * $s)
    $trStatus.SetBounds($pad, $y, $inner - $btnW - [int](8 * $s), [int](40 * $s))
    $trStop.SetBounds($pad + $inner - $btnW, $y, $btnW, [int](28 * $s)); $y += [int](46 * $s)
    $trDoneHead.SetBounds($pad, $y, $inner, [int](22 * $s)); $y += [int](24 * $s)
    $yb = $H - [int](10 * $s) - [int](30 * $s)
    $trResult.SetBounds($pad, $y, $inner, [Math]::Max([int](60 * $s), $yb - [int](8 * $s) - $y))
    $trOpen.SetBounds($pad + $inner - $btnW, $yb, $btnW, [int](30 * $s))
    $trToMo.SetBounds($pad + $inner - $btnW - [int](178 * $s), $yb, [int](170 * $s), [int](30 * $s))
}
$pgTr.Add_Resize({ Set-TranscribeLayout })

# ===========================================================================
#  Tab 4: Best moments (signals only, no AI)
# ===========================================================================

$moStep1 = New-Heading 'VIDEO' $pgMo
$moDrop = New-DropPanel $pgMo 'Drag a video here, or click to browse' 'The one you downloaded, split or transcribed comes across by itself'

$moCountLbl  = New-Heading 'MOMENTS' $pgMo
$moBeforeLbl = New-Heading 'SECONDS BEFORE' $pgMo
$moAfterLbl  = New-Heading 'SECONDS AFTER' $pgMo
function New-Num {
    param([int]$Min, [int]$Max, [int]$Value, [int]$Step = 1)
    $n = New-Object System.Windows.Forms.NumericUpDown
    $n.Minimum = $Min
    $n.Maximum = $Max
    $n.Value = $Value
    $n.Increment = $Step
    $n.Font = New-Font 10.5
    $n.TextAlign = 'Center'
    $pgMo.Controls.Add($n)
    return $n
}
$moCount  = New-Num 1 100 5
$moBefore = New-Num 0 600 20
$moAfter  = New-Num 0 600 10

$moWLbl = New-Heading 'WEIGHTS  (0 - 100)' $pgMo
$moGroups = [ordered]@{ hype = 'Hype'; laughter = 'Laughter'; chat = 'Chat'; replay = 'Most-replayed'; transcript = 'Transcript' }
$moW = @{}
$moWL = @{}
foreach ($g in $moGroups.Keys) {
    $l = New-Label $moGroups[$g] 0 0 100 18 (New-Font 8.5 'Bold') $Ink
    $pgMo.Controls.Add($l)
    $moWL[$g] = $l
    $moW[$g] = New-Num 0 100 50 10
}
$moSignals = New-Label '' 0 0 100 34 (New-Font 8.5) $Muted 'TopLeft'
$pgMo.Controls.Add($moSignals)

$moSkipMenus = New-Object System.Windows.Forms.CheckBox
$moSkipMenus.Text = 'Score down menus, the lobby and loading screens'
$moSkipMenus.Font = New-Font 9
$moSkipMenus.Checked = $true
$pgMo.Controls.Add($moSkipMenus)

$moSnap = New-Object System.Windows.Forms.CheckBox
$moSnap.Text = "Don't cut mid-sentence (uses the transcript)"
$moSnap.Font = New-Font 9
$moSnap.Checked = $true
$pgMo.Controls.Add($moSnap)

$moTune = New-SmallButton 'Tune from my ratings' 0 0 160 24
$moTune.Font = New-Font 8.5
$moTune.ForeColor = $Accent
$pgMo.Controls.Add($moTune)

$moOutLbl = New-Heading 'SAVE TO' $pgMo
$moOut = New-PathBox $pgMo 'Pick a video first - a folder gets suggested automatically'
$moOut.ForeColor = $Muted
$moOutBtn = New-SmallButton 'Change...' 0 0 112 30
$pgMo.Controls.Add($moOutBtn)
$moSaveLbl = New-Heading 'SAVE AS' $pgMo
$moSaveAs = New-Object System.Windows.Forms.ComboBox
$moSaveAs.DropDownStyle = 'DropDownList'
$moSaveAs.Font = New-Font 9
[void]$moSaveAs.Items.Add('Video (MP4)')
[void]$moSaveAs.Items.Add('Audio')
[void]$moSaveAs.Items.Add('Both')
$moSaveAs.SelectedIndex = 0
$pgMo.Controls.Add($moSaveAs)

$moFind = New-BigButton 'Find Moments' $pgMo

# Search the transcript for words or phrases instead.
$moSearch = New-Object System.Windows.Forms.TextBox
$moSearch.Font = New-Font 10.5
$moSearch.BorderStyle = 'Fixed3D'
$pgMo.Controls.Add($moSearch)
$moSearchBtn = New-SmallButton 'Search transcript' 0 0 140 40
$moSearchBtn.Font = New-Font 9.5 'Regular' 'Segoe UI Semibold'
$pgMo.Controls.Add($moSearchBtn)
$moSearchHint = New-Label 'or find words:' 0 0 100 20 (New-Font 8.5) $Muted 'MiddleRight'
$pgMo.Controls.Add($moSearchHint)
$moFind.Enabled = $false

$moList = New-Object System.Windows.Forms.ListView
$moList.View = 'Details'
$moList.CheckBoxes = $true
$moList.FullRowSelect = $true
$moList.GridLines = $false
$moList.HideSelection = $false
$moList.HeaderStyle = 'Nonclickable'
$moList.Font = New-Font 9.5
$moList.BorderStyle = 'Fixed3D'
[void]$moList.Columns.Add('#', 46)
[void]$moList.Columns.Add('Time', 150)
[void]$moList.Columns.Add('Length', 64)
[void]$moList.Columns.Add('Score', 56)
[void]$moList.Columns.Add('Rated', 52)
[void]$moList.Columns.Add('Why', 300)
$pgMo.Controls.Add($moList)

$moAll  = New-SmallButton 'Tick all' 0 0 84 27
$moNone = New-SmallButton 'Untick all' 0 0 84 27
$pgMo.Controls.Add($moAll)
$pgMo.Controls.Add($moNone)
# For the selected moment: play it, nudge its edges, rate it.
$moPlay      = New-SmallButton 'Play' 0 0 56 27
$moStartBack = New-SmallButton '<< Start' 0 0 68 27
$moStartFwd  = New-SmallButton 'Start >>' 0 0 68 27
$moEndBack   = New-SmallButton '<< End' 0 0 62 27
$moEndFwd    = New-SmallButton 'End >>' 0 0 62 27
$moGood      = New-SmallButton 'Good' 0 0 58 27
$moBad       = New-SmallButton 'Bad' 0 0 52 27
$moPlay.Font = New-Font 9 'Regular' 'Segoe UI Semibold'
$moPlay.ForeColor = $Accent
$moGood.ForeColor = $Good
$moBad.ForeColor = $Bad
$moRowButtons = @($moPlay, $moStartBack, $moStartFwd, $moEndBack, $moEndFwd, $moGood, $moBad)
foreach ($b in $moRowButtons) { $pgMo.Controls.Add($b) }
$tips = New-Object System.Windows.Forms.ToolTip
$tips.SetToolTip($moPlay, 'Play the selected moment (or double-click it)')
$tips.SetToolTip($moStartBack, 'Start the selected moment 5 seconds earlier')
$tips.SetToolTip($moStartFwd, 'Start the selected moment 5 seconds later')
$tips.SetToolTip($moEndBack, 'End the selected moment 5 seconds earlier')
$tips.SetToolTip($moEndFwd, 'End the selected moment 5 seconds later')
$tips.SetToolTip($moGood, 'Rate it good - used by "Tune from my ratings"')
$tips.SetToolTip($moBad, 'Rate it bad - used by "Tune from my ratings"')

$moCut = New-BigButton 'Cut Selected' $pgMo
$moCut.Enabled = $false
$moBar = New-Bar $pgMo
$moStatus = New-Label '' 0 0 100 24 (New-Font 9) $Muted
$pgMo.Controls.Add($moStatus)
$moStop = New-SmallButton 'Cancel' 0 0 112 28
$moStop.Visible = $false
$pgMo.Controls.Add($moStop)
$moOpen = New-SmallButton 'Open folder' 0 0 112 28
$moOpen.Visible = $false
$pgMo.Controls.Add($moOpen)
$moToVt = New-SmallButton 'Make vertical...' 0 0 130 28
$moToVt.ForeColor = $Accent
$moToVt.Visible = $false
$pgMo.Controls.Add($moToVt)
$tips.SetToolTip($moToVt, 'Send the moments just cut to the Vertical tab, for Shorts and TikTok')
# It belongs with "Open folder": both show once moments have been cut.
$moOpen.Add_VisibleChanged({ $moToVt.Visible = $moOpen.Visible -and @($script:MoLastFiles).Count -gt 0 })

function Set-MomentsLayout {
    $s = Get-Scale
    $W = $pgMo.ClientSize.Width
    $H = $pgMo.ClientSize.Height
    $box = Get-Box $W 520
    $pad = $box[0]
    $inner = $box[1]
    $btnW = [int](112 * $s)
    $gap = [int](12 * $s)
    $y = [int](10 * $s)
    $moStep1.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](20 * $s)
    Set-DropBounds $moDrop $pad $y $inner ([int](58 * $s)); $y += [int](68 * $s)

    $numW = [int](90 * $s)
    $numH = $moCount.PreferredHeight
    $colW = [int](150 * $s)
    $x = $pad
    foreach ($pair in @(@($moCountLbl, $moCount), @($moBeforeLbl, $moBefore), @($moAfterLbl, $moAfter))) {
        $pair[0].SetBounds($x, $y, $colW, [int](18 * $s))
        $pair[1].SetBounds($x, $y + [int](20 * $s), $numW, $numH)
        $x += $colW
    }
    $y += [int](20 * $s) + $numH + [int](10 * $s)

    $moWLbl.SetBounds($pad, $y, $inner - [int](170 * $s), [int](18 * $s))
    $moTune.SetBounds($pad + $inner - [int](160 * $s), $y - [int](4 * $s), [int](160 * $s), [int](24 * $s))
    $y += [int](20 * $s)
    $nW = $moGroups.Count
    $cw = [int](($inner - ($nW - 1) * $gap) / $nW)
    $x = $pad
    foreach ($g in $moGroups.Keys) {
        $moWL[$g].SetBounds($x, $y, $cw, [int](18 * $s))
        $moW[$g].SetBounds($x, $y + [int](19 * $s), [Math]::Min($cw, [int](90 * $s)), $numH)
        $x += $cw + $gap
    }
    $y += [int](19 * $s) + $numH + [int](4 * $s)
    $moSignals.SetBounds($pad, $y, $inner, [int](34 * $s)); $y += [int](36 * $s)
    $half = [int]($inner / 2)
    $moSkipMenus.SetBounds($pad, $y, $half - [int](6 * $s), [int](22 * $s))
    $moSnap.SetBounds($pad + $half, $y, $inner - $half, [int](22 * $s)); $y += [int](28 * $s)

    $comboW = [int](170 * $s)
    $moOutLbl.SetBounds($pad, $y, [int](200 * $s), [int](18 * $s))
    $moSaveLbl.SetBounds($pad + $inner - $comboW, $y, $comboW, [int](18 * $s)); $y += [int](20 * $s)
    $moSaveAs.SetBounds($pad + $inner - $comboW, $y + [int](2 * $s), $comboW, $moSaveAs.PreferredHeight)
    $outW = $inner - $comboW - $btnW - 2 * $gap
    $moOut.SetBounds($pad, $y + [int](2 * $s), $outW, $moOut.PreferredHeight)
    $moOutBtn.SetBounds($pad + $outW + [int](6 * $s), $y, $btnW, [int](30 * $s)); $y += [int](40 * $s)

    $findW = [int]($inner * 0.34)
    $hintW = [int](96 * $s)
    $sbW = [int](150 * $s)
    $moFind.SetBounds($pad, $y, $findW, [int](40 * $s))
    $moSearchHint.SetBounds($pad + $findW + [int](4 * $s), $y + [int](10 * $s), $hintW, [int](20 * $s))
    $sx = $pad + $findW + $hintW + [int](10 * $s)
    $moSearch.SetBounds($sx, $y + [int](20 * $s) - [int]($moSearch.PreferredHeight / 2), $pad + $inner - $sbW - [int](6 * $s) - $sx, $moSearch.PreferredHeight)
    $moSearchBtn.SetBounds($pad + $inner - $sbW, $y, $sbW, [int](40 * $s)); $y += [int](50 * $s)

    # From the bottom up.
    $ys = $H - [int](8 * $s) - [int](28 * $s)
    $moStatus.SetBounds($pad, $ys + [int](2 * $s), $inner - 2 * $btnW - [int](146 * $s), [int](24 * $s))
    $moStop.SetBounds($pad + $inner - $btnW, $ys, $btnW, [int](28 * $s))
    $moOpen.SetBounds($pad + $inner - 2 * $btnW - [int](8 * $s), $ys, $btnW, [int](28 * $s))
    $moToVt.SetBounds($pad + $inner - 2 * $btnW - [int](138 * $s), $ys, [int](124 * $s), [int](28 * $s))
    $ybar = $ys - [int](6 * $s) - [int](16 * $s)
    $moBar.SetBounds($pad, $ybar, $inner, [int](16 * $s))
    $ycut = $ybar - [int](8 * $s) - [int](42 * $s)
    $moCut.SetBounds($pad, $ycut, $inner, [int](42 * $s))
    $ytick = $ycut - [int](8 * $s) - [int](27 * $s)
    $bh = [int](27 * $s)
    $x = $pad
    foreach ($pair in @(@($moAll, 64), @($moNone, 72), @($null, 8), @($moPlay, 56), @($moStartBack, 68), @($moStartFwd, 68),
                        @($moEndBack, 62), @($moEndFwd, 62), @($null, 8), @($moGood, 58), @($moBad, 52))) {
        $w = [int]($pair[1] * $s)
        if ($pair[0]) { $pair[0].SetBounds($x, $ytick, $w, $bh) }
        $x += $w + [int](5 * $s)
    }
    $moList.SetBounds($pad, $y, $inner, [Math]::Max([int](80 * $s), $ytick - [int](6 * $s) - $y))

    $base = @(40, 150, 60, 52, 52)
    $used = 0
    for ($i = 0; $i -lt 5; $i++) {
        $moList.Columns[$i].Width = [int]($base[$i] * $s)
        $used += $moList.Columns[$i].Width
    }
    $moList.Columns[5].Width = [Math]::Max([int](150 * $s), $moList.ClientSize.Width - $used - 4)
}
$pgMo.Add_Resize({ Set-MomentsLayout })

# ===========================================================================
#  Tab 5: Vertical 9:16 copies
# ===========================================================================

$vtStep1 = New-Heading 'STEP 1     VIDEOS TO TURN VERTICAL' $pgVt
$vtDrop = New-DropPanel $pgVt 'Drag videos here, or click to browse' `
    'One or many  -  the clips from Best moments are a good fit'

$vtStep2 = New-Heading 'STEP 2     HOW TO FIT A WIDE PICTURE INTO 9:16' $pgVt
$vtStyles = [ordered]@{
    crop = 'Crop to fill the screen  -  cuts the sides off; choose which part stays'
    blur = 'The whole picture, on a blurred copy of itself'
    bars = 'The whole picture, with black bars above and below'
}
$vtRadios = [ordered]@{}
foreach ($k in $vtStyles.Keys) {
    $r = New-Object System.Windows.Forms.RadioButton
    $r.Text = $vtStyles[$k]
    $r.Font = New-Font 9.5
    $r.Tag = $k
    $r.AutoEllipsis = $true
    $pgVt.Controls.Add($r)
    $vtRadios[$k] = $r
}
$vtRadios['crop'].Checked = $true

$vtPosLbl = New-Label 'KEEP' 0 0 60 22 (New-Font 8 'Bold') $Muted 'MiddleLeft'
$pgVt.Controls.Add($vtPosLbl)
$vtPos = New-Object System.Windows.Forms.ComboBox
$vtPos.DropDownStyle = 'DropDownList'
$vtPos.Font = New-Font 9
foreach ($t in @('The left edge', 'Left of centre', 'The centre', 'Right of centre', 'The right edge')) { [void]$vtPos.Items.Add($t) }
$vtPos.SelectedIndex = 2
$pgVt.Controls.Add($vtPos)

$vtStep3 = New-Heading 'STEP 3     WHICH PART, AND HOW GOOD' $pgVt
$vtRange = New-Object System.Windows.Forms.CheckBox
$vtRange.Text = 'Only part of it, from'
$vtRange.Font = New-Font 9.5
$pgVt.Controls.Add($vtRange)
$vtStart = New-EntryBox
$vtEnd = New-EntryBox
$vtStart.Font = New-Font 10
$vtEnd.Font = New-Font 10
$pgVt.Controls.Add($vtStart)
$pgVt.Controls.Add($vtEnd)
$vtToLbl = New-Label 'to' 0 0 30 22 (New-Font 9.5) $Ink 'MiddleCenter'
$pgVt.Controls.Add($vtToLbl)
$vtQualLbl = New-Label 'QUALITY' 0 0 70 22 (New-Font 8 'Bold') $Muted 'MiddleRight'
$pgVt.Controls.Add($vtQualLbl)
$vtQual = New-Object System.Windows.Forms.ComboBox
$vtQual.DropDownStyle = 'DropDownList'
$vtQual.Font = New-Font 9
[void]$vtQual.Items.Add('Standard  -  quick')
[void]$vtQual.Items.Add('High  -  slower, a little sharper')
$vtQual.SelectedIndex = 0
$pgVt.Controls.Add($vtQual)

$vtOutLbl = New-Heading 'SAVE TO' $pgVt
$vtOut = New-PathBox $pgVt 'Next to each video'
$vtOut.ForeColor = $Muted
$vtOutBtn = New-SmallButton 'Change...' 0 0 112 30
$pgVt.Controls.Add($vtOutBtn)
$vtOutReset = New-SmallButton 'Next to videos' 0 0 112 30
$pgVt.Controls.Add($vtOutReset)

$vtGo = New-BigButton 'Make Vertical' $pgVt
$vtGo.Enabled = $false
$vtBar = New-Bar $pgVt
$vtStatus = New-Label '' 0 0 100 40 (New-Font 9) $Muted 'TopLeft'
$pgVt.Controls.Add($vtStatus)
$vtStop = New-SmallButton 'Cancel' 0 0 112 28
$vtStop.Visible = $false
$pgVt.Controls.Add($vtStop)
$vtDoneHead = New-Label '' 0 0 100 22 (New-Font 10 'Bold') $Good
$vtDoneHead.Visible = $false
$pgVt.Controls.Add($vtDoneHead)
$vtResult = New-ResultBox $pgVt
$vtOpen = New-SmallButton 'Open folder' 0 0 112 30
$vtOpen.Visible = $false
$pgVt.Controls.Add($vtOpen)
$vtPlay = New-SmallButton 'Play' 0 0 112 30
$vtPlay.Font = New-Font 9 'Regular' 'Segoe UI Semibold'
$vtPlay.ForeColor = $Accent
$vtPlay.Visible = $false
$pgVt.Controls.Add($vtPlay)

function Set-VerticalLayout {
    $s = Get-Scale
    $W = $pgVt.ClientSize.Width
    $H = $pgVt.ClientSize.Height
    $box = Get-Box $W
    $pad = $box[0]
    $inner = $box[1]
    $btnW = [int](112 * $s)
    $y = [int](12 * $s)
    $vtStep1.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](20 * $s)
    Set-DropBounds $vtDrop $pad $y $inner ([int](80 * $s)); $y += [int](94 * $s)
    $vtStep2.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](22 * $s)
    foreach ($r in $vtRadios.Values) {
        $r.SetBounds($pad + [int](4 * $s), $y, $inner - [int](4 * $s), [int](24 * $s)); $y += [int](26 * $s)
    }
    $vtPosLbl.SetBounds($pad + [int](24 * $s), $y + [int](2 * $s), [int](44 * $s), [int](22 * $s))
    $vtPos.SetBounds($pad + [int](70 * $s), $y + [int](2 * $s), [int](170 * $s), $vtPos.PreferredHeight); $y += [int](40 * $s)

    $vtStep3.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](22 * $s)
    $vtRange.SetBounds($pad + [int](4 * $s), $y + [int](2 * $s), [int](170 * $s), [int](24 * $s))
    $tw = [int](96 * $s)
    $x = $pad + [int](178 * $s)
    $vtStart.SetBounds($x, $y, $tw, $vtStart.PreferredHeight)
    $vtToLbl.SetBounds($x + $tw, $y + [int](2 * $s), [int](30 * $s), [int](22 * $s))
    $vtEnd.SetBounds($x + $tw + [int](30 * $s), $y, $tw, $vtEnd.PreferredHeight)
    $qW = [int](230 * $s)
    $vtQual.SetBounds($pad + $inner - $qW, $y + [int](2 * $s), $qW, $vtQual.PreferredHeight)
    $vtQualLbl.SetBounds($pad + $inner - $qW - [int](76 * $s), $y + [int](2 * $s), [int](70 * $s), [int](22 * $s))
    $y += [int](42 * $s)

    $vtOutLbl.SetBounds($pad, $y, $inner, [int](18 * $s)); $y += [int](20 * $s)
    $vtOut.SetBounds($pad, $y + [int](2 * $s), $inner - 2 * $btnW - [int](16 * $s), $vtOut.PreferredHeight)
    $vtOutBtn.SetBounds($pad + $inner - 2 * $btnW - [int](8 * $s), $y, $btnW, [int](30 * $s))
    $vtOutReset.SetBounds($pad + $inner - $btnW, $y, $btnW, [int](30 * $s)); $y += [int](44 * $s)

    $vtGo.SetBounds($pad, $y, $inner, [int](44 * $s)); $y += [int](54 * $s)
    $vtBar.SetBounds($pad, $y, $inner, [int](16 * $s)); $y += [int](22 * $s)
    $vtStatus.SetBounds($pad, $y, $inner - $btnW - [int](8 * $s), [int](40 * $s))
    $vtStop.SetBounds($pad + $inner - $btnW, $y, $btnW, [int](28 * $s)); $y += [int](46 * $s)
    $vtDoneHead.SetBounds($pad, $y, $inner, [int](22 * $s)); $y += [int](24 * $s)
    $yb = $H - [int](10 * $s) - [int](30 * $s)
    $vtResult.SetBounds($pad, $y, $inner, [Math]::Max([int](60 * $s), $yb - [int](8 * $s) - $y))
    $vtOpen.SetBounds($pad + $inner - $btnW, $yb, $btnW, [int](30 * $s))
    $vtPlay.SetBounds($pad + $inner - 2 * $btnW - [int](8 * $s), $yb, $btnW, [int](30 * $s))
}
$pgVt.Add_Resize({ Set-VerticalLayout })

# --- first-run setup overlay ----------------------------------------------
$setup = New-Object System.Windows.Forms.Panel
# Anchored rather than docked: a Dock='Fill' panel added after the docked
# header would claim the whole client area, and BringToFront would then hide
# the header too. Anchoring keeps it below the header and still lets it grow
# with the window and with DPI scaling.
$setup.Location = New-Object System.Drawing.Point(0, 100)
$setup.Size = New-Object System.Drawing.Size($DesignW, ($DesignH - 100))
$setup.Anchor = 'Top,Bottom,Left,Right'
$setup.BackColor = $Page
$setup.Visible = $false
$form.Controls.Add($setup)

$setup.Controls.Add((New-Label 'One-time setup' 28 66 704 34 (New-Font 15 'Bold') $Ink 'MiddleCenter'))
$setup.Controls.Add((New-Label 'Video Splitter needs a video engine. The download is about 40 MB.' `
    28 104 704 22 (New-Font 10) $Muted 'MiddleCenter'))
$setup.Controls.Add((New-Label "It lands in this app's own folder. Nothing is installed on your PC." `
    28 126 704 22 (New-Font 10) $Muted 'MiddleCenter'))

$setupBtn = New-Object $script:BtnType
$setupBtn.Text = 'Download it for me'
$setupBtn.Location = New-Object System.Drawing.Point(262, 178)
$setupBtn.Size = New-Object System.Drawing.Size(236, 48)
Set-ButtonStyle $setupBtn -Primary
$setup.Controls.Add($setupBtn)

$setupBar = New-Object $script:BarType
$setupBar.Location = New-Object System.Drawing.Point(182, 244)
$setupBar.Size = New-Object System.Drawing.Size(396, 16)
$setupBar.Style = 'Continuous'
$setupBar.ForeColor = $Accent
$setupBar.Minimum = 0
$setupBar.Maximum = 1000
$setupBar.Visible = $false
$setup.Controls.Add($setupBar)

$setupStatus = New-Label '' 28 266 704 22 (New-Font 9) $Muted 'MiddleCenter'
$setup.Controls.Add($setupStatus)

# ---------------------------------------------------------------------------
#  Behaviour
# ---------------------------------------------------------------------------

function Show-Problem {
    param([string]$Message, [string]$Title = 'Video Splitter')
    [System.Windows.Forms.MessageBox]::Show($form, $Message, $Title,
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
}

function Get-GridRows {
    <#  The clips added so far, as plain Start / End / Name objects.  #>
    return @($script:ClipRows)
}

function Get-ClipPlan {
    <#  Cached: Update-Notes, Update-GoText and Set-Ready all want the plan,
        and it is rebuilt from scratch on every keystroke otherwise.  #>
    if (-not $script:Info) { return $null }
    if (-not $script:PlanDirty -and $null -ne $script:PlanCache) { return $script:PlanCache }
    try {
        $script:PlanCache = New-ClipPlan -Rows (Get-GridRows) -Info $script:Info -Output $script:Output
        $script:PlanDirty = $false
    } catch {
        $script:PlanCache = $null
    }
    return $script:PlanCache
}

function Reset-PlanCache {
    $script:PlanCache = $null
    $script:PlanDirty = $true
}

function Get-SavingNote {
    <#  A few words on what kind of files the Save choice will produce.  #>
    if (-not $script:Info) { return '' }
    switch ($script:Output) {
        'both'  { return ('   Each also gets a matching .{0} audio file.' -f $script:Info.AudioExt) }
        'audio' { return ('   Saved as .{0} audio, cut exactly.' -f $script:Info.AudioExt) }
    }
    return ''
}

function Update-Notes {
    <#  Keeps both tabs' summary lines honest as things are typed.  #>
    $saving = Get-SavingNote
    if ($script:Info) {
        $per = $script:Info.Duration / [int]$spin.Value
        $eachNote.Text = ('Each piece will be roughly {0} long.{1}' -f (Format-HMS $per), $saving)
    } else {
        $eachNote.Text = ''
    }

    if (-not $script:Info) {
        $clipSummary.Text = ''
        $clipSummary.ForeColor = $Muted
        return
    }

    $plan = Get-ClipPlan
    if (-not $plan) {
        $clipSummary.ForeColor = $Muted
        $clipSummary.Text = ''
        return
    }

    if ($plan.Clips.Count -eq 0 -and (Get-GridRows).Count -eq 0) {
        $clipSummary.ForeColor = $Muted
        $clipSummary.Text = 'Nothing listed yet - add a start and end time above.'
        return
    }

    if ($plan.Errors.Count -gt 0 -and $plan.Clips.Count -eq 0) {
        $clipSummary.ForeColor = $Bad
        $clipSummary.Text = $plan.Errors[0]
        return
    }

    $total = 0.0
    foreach ($c in $plan.Clips) { $total += $c.Duration }
    $text = ('{0} clip{1}, {2} in total.{3}' -f $plan.Clips.Count,
        $(if ($plan.Clips.Count -eq 1) { '' } else { 's' }), (Format-HMS $total), $saving)

    if ($plan.Errors.Count -gt 0) {
        $clipSummary.ForeColor = $Bad
        $clipSummary.Text = ('{0}  {1} row{2} need attention - {3}' -f $text,
            $plan.Errors.Count, $(if ($plan.Errors.Count -eq 1) { '' } else { 's' }), $plan.Errors[0])
    } else {
        $clipSummary.ForeColor = $Muted
        $clipSummary.Text = $text
    }
}

function Set-Ready {
    $ready = ($null -ne $script:Info) -and ($script:OutDir -ne '') -and ($script:Phase -eq 'idle')
    if ($ready -and $script:Mode -eq 'clips') {
        $plan = Get-ClipPlan
        $ready = ($null -ne $plan -and $plan.Clips.Count -gt 0 -and $plan.Errors.Count -eq 0)
    }
    $go.Enabled = $ready
}

function Update-GoText {
    if ($script:Mode -eq 'clips') {
        $plan = Get-ClipPlan
        $n = 0
        if ($plan) { $n = $plan.Clips.Count }
        $what = 'Clip'
        if ($script:Output -eq 'audio') { $what = 'Audio Clip' }
        if ($n -gt 0) {
            $go.Text = ('Cut Out {0} {1}{2}' -f $n, $what, $(if ($n -eq 1) { '' } else { 's' }))
        } else {
            $go.Text = ('Cut Out {0}s' -f $what)
        }
    } elseif ($script:Output -eq 'audio') {
        $go.Text = ('Split Audio Into {0} Pieces' -f [int]$spin.Value)
    } else {
        $go.Text = ('Split Into {0} Pieces' -f [int]$spin.Value)
    }
}

function Reset-Output {
    $resultHead.Visible = $false
    $resultBox.Visible = $false
    $openFolder.Visible = $false
    $again.Visible = $false
    $bar.Visible = $false
    $status.Text = ''
    $status.ForeColor = $Muted
}

function Get-OutParent {
    <#  The folder the person chose, or the video's own folder until they do.  #>
    if ($script:OutDirChosen -and $script:OutParent) { return $script:OutParent }
    if ($script:Info) { return (Split-Path -Parent $script:Info.Path) }
    return ''
}

function Get-SuggestedFolder {
    <#  Everything goes into a new folder, named after the first 20 characters
        of the video, inside the chosen folder.  #>
    if (-not $script:Info) { return '' }
    return (Join-Path (Get-OutParent) (Get-ShortFolderName $script:Info.Stem))
}

function Update-SuggestedFolder {
    # Only while idle: after a run the results on screen belong to the folder
    # currently shown, and quietly repointing it would make Open Folder lie.
    if ($script:Phase -ne 'idle') { return }
    if (-not $script:Info) {
        if ($script:OutDirChosen) {
            $outBox.Text = (Join-Path $script:OutParent '(a new folder named after the video)')
            $outBox.ForeColor = $Muted
        }
        return
    }
    $script:OutDir = Get-SuggestedFolder
    $outBox.Text = $script:OutDir
    $outBox.ForeColor = $Ink
}

function Select-Folder {
    <#  The same Explorer window used for picking the video, set to choose a
        folder - with the address bar, Quick access, search and New folder.
        Falls back to the older tree dialog if Windows can't provide it.
        Returns the chosen path, or $null if cancelled.  #>
    param([string]$Title, [string]$StartIn)
    if ($script:ModernPicker -eq $null) {
        $script:ModernPicker = $false
        try {
            if (-not ('VsFolderPicker' -as [type])) {
                Add-Type -TypeDefinition $script:FolderPickerSource -Language CSharp -ErrorAction Stop
            }
            $script:ModernPicker = $true
        } catch { }
    }
    if ($script:ModernPicker) {
        try {
            $picked = [VsFolderPicker]::Pick($form.Handle, $Title, $StartIn)
            if ($picked) { Save-LastFolder $picked }
            return $picked
        } catch {
            $script:ModernPicker = $false
        }
    }
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = $Title
    $dlg.ShowNewFolderButton = $true
    if ($StartIn -and (Test-Path -LiteralPath $StartIn)) { $dlg.SelectedPath = $StartIn }
    if ($dlg.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
        Save-LastFolder $dlg.SelectedPath
        return $dlg.SelectedPath
    }
    return $null
}

function Set-Source {
    param([string]$Path)
    if (-not $Path) { return }
    if (-not $script:Tools.Ready) { return }
    if ($script:Loading) { return }
    $script:Loading = $true
    try {
      try {
        $info = Get-VideoInfo -FFProbe $script:Tools.FFProbe -Path $Path
    } catch {
        Show-Problem $_.Exception.Message "Can't use that file"
        return
    }

    $script:Info = $info
    Set-SharedVideo $info.Path
    $script:SyncSplit = $script:SharedStamp
    Save-LastFolder $info.Path
    $dropTitle.Text = $info.Name
    $dropTitle.ForeColor = $Ink
    $dropSub.Text = Get-InfoLine $info
    $dropKeys.Text = 'Reading the file...'

    # A silent video has no audio to save, so only "Video" makes sense.
    if (-not $info.HasAudio) { $saveAs.SelectedIndex = 0 }
    $saveAs.Enabled = $info.HasAudio
    Reset-PlanCache

    # Idle first: the folder is only re-suggested while idle, and a new video
    # dropped onto the results of the last run needs its own folder.
    $script:Phase = 'idle'
    Update-SuggestedFolder

    $go.Visible = $true
    Reset-Output
    Update-Notes
    Update-GoText
    Set-Ready

    # Measuring keyframes reads a chunk of the file, so let the window paint
    # the details above first.
    $form.Refresh()
    [System.Windows.Forms.Application]::DoEvents()

    $script:Spacing = $null
    try { $script:Spacing = Get-KeyframeSpacing -FFProbe $script:Tools.FFProbe -Path $info.Path } catch { }

      if ($script:Spacing -and $script:Spacing -gt 0) {
          $dropKeys.Text = ('Keyframes about every {0:N1}s - that is the most lead-in any clip can carry.' -f $script:Spacing)
      } else {
          $dropKeys.Text = ''
      }
    } finally {
        $script:Loading = $false
    }
}

function Select-Source {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Choose the video to cut'
    $dlg.Filter = 'Video files|*.mp4;*.mov;*.m4v;*.mkv;*.avi;*.wmv|All files|*.*'
    if ($script:Info) { $dlg.InitialDirectory = Split-Path -Parent $script:Info.Path }
    else { $dlg.InitialDirectory = Get-StartFolder }
    if ($dlg.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
        Set-Source $dlg.FileName
    }
}

function Test-CanBrowse {
    # 'running' is not enough: Complete-Run pumps messages while it verifies,
    # and a file dialog opened during that would re-enter Set-Source.
    return ($script:Phase -ne 'running' -and -not $script:Finishing -and
            -not $script:Loading -and $script:Tools.Ready)
}


# --- shared between the tabs ----------------------------------------------

function Set-SharedVideo {
    <#  The video the tabs pass along: whichever was loaded, downloaded or
        transcribed most recently. Each tab picks it up when next opened.  #>
    param([string]$Path)
    if (-not $Path) { return }
    if ($script:SharedVideo -eq $Path) { return }
    $script:SharedVideo = $Path
    $script:SharedStamp++
}

function Sync-TabVideo {
    <#  Loads the shared video into the tab being opened, if it is idle and
        hasn't seen this video yet.  #>
    $v = $script:SharedVideo
    if (-not $v -or -not (Test-Path -LiteralPath $v -PathType Leaf)) { return }
    if (-not $script:Tools.Ready) { return }
    $page = $main.SelectedTab
    if ($page -eq $pgSplit) {
        if ($script:SyncSplit -eq $script:SharedStamp) { return }
        if (-not (Test-CanBrowse)) { return }
        $script:SyncSplit = $script:SharedStamp
        if (-not $script:Info -or $script:Info.Path -ne $v) { Set-Source $v }
    } elseif ($page -eq $pgTr) {
        if ($script:SyncTr -eq $script:SharedStamp) { return }
        if ($script:TrBusy) { return }
        $script:SyncTr = $script:SharedStamp
        if (@($script:TrFiles).Count -ne 1 -or $script:TrFiles[0] -ne $v) { Set-TrSource @($v) }
    } elseif ($page -eq $pgMo) {
        if ($script:SyncMo -eq $script:SharedStamp) { return }
        if ($script:MoPhase -ne 'idle') { return }
        $script:SyncMo = $script:SharedStamp
        if (-not $script:MoInfo -or $script:MoInfo.Path -ne $v) { Set-MoSource $v }
    } elseif ($page -eq $pgVt) {
        if ($script:SyncVt -eq $script:SharedStamp) { return }
        if ($script:VtJob) { return }
        $script:SyncVt = $script:SharedStamp
        # Only fills an empty tab: a list of clips chosen here is kept.
        if (@($script:VtFiles).Count -eq 0) { Set-VtSource @($v) }
    }
}

function Save-LastFolder {
    param([string]$Path)
    if (-not $Path) { return }
    try {
        if (Test-Path -LiteralPath $Path -PathType Leaf) { $Path = Split-Path -Parent $Path }
        if (Test-Path -LiteralPath $Path -PathType Container) { $script:LastFolder = $Path }
    } catch { }
}

function Get-StartFolder {
    param([string]$Preferred = '')
    if ($Preferred -and (Test-Path -LiteralPath $Preferred -PathType Container)) { return $Preferred }
    if ($script:LastFolder -and (Test-Path -LiteralPath $script:LastFolder)) { return $script:LastFolder }
    return [Environment]::GetFolderPath('MyVideos')
}

function Open-InExplorer {
    <#  Opens a folder, or the folder holding a file with the file selected.  #>
    param([string]$Path)
    if (-not $Path) { return }
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"{0}"' -f $Path)
    } elseif (Test-Path -LiteralPath $Path -PathType Container) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $Path.TrimEnd('\'))
    }
}

function Open-WithDefaultApp {
    <#  Opens a file in whatever Windows uses for it. Not Start-Process: it
        reads [ ] in a path as wildcards, and every YouTube download's name
        ends in [videoid].  #>
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Path
    $psi.UseShellExecute = $true
    try { $p = [System.Diagnostics.Process]::Start($psi); if ($p) { $p.Dispose() } } catch {
        Show-Problem ("Windows couldn't open that file.`r`n`r`n" + $_.Exception.Message)
    }
}

function Add-DropHandlers {
    <#  Drag-and-drop onto a drop box (and its page). $OnFiles gets the
        dropped paths; $CanDrop says whether the tab is free to take them.  #>
    param($Drop, $Page, [scriptblock]$OnFiles, [scriptblock]$CanDrop)
    # Closures only see their own captured locals, not this script's
    # variables, so the colours come along as locals.
    $hot = $DropHot
    $idle = $DropIdle
    $enter = {
        param($sender, $e)
        if (-not (& $CanDrop)) { return }
        if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
            $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy
            $Drop.Panel.BackColor = $hot
        }
    }.GetNewClosure()
    $leave = { $Drop.Panel.BackColor = $idle }.GetNewClosure()
    $dropped = {
        param($sender, $e)
        $Drop.Panel.BackColor = $idle
        if (-not (& $CanDrop)) { return }
        $files = $e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
        if ($files -and $files.Count -gt 0) { & $OnFiles @($files) }
    }.GetNewClosure()
    foreach ($c in @($Drop.Panel, $Page)) {
        $c.Add_DragEnter($enter)
        $c.Add_DragLeave($leave)
        $c.Add_DragDrop($dropped)
    }
}

# --- tab 1: download from YouTube -----------------------------------------

function Get-DefaultYtDir {
    if ($script:YtDir -and (Test-Path -LiteralPath $script:YtDir)) { return $script:YtDir }
    $videos = ''
    try { $videos = [Environment]::GetFolderPath('MyVideos') } catch { }
    if (-not $videos -and $env:USERPROFILE) { $videos = Join-Path $env:USERPROFILE 'Videos' }
    $yt = Join-Path $videos 'yt-dlp'
    if (Test-Path -LiteralPath $yt) { return $yt }
    return $videos
}

$dlDir.Text = Get-DefaultYtDir
$script:Dl = @{ Job = $null; Video = $null; Busy = $false; Summary = ''; Csv = '' }

$dlTimer = New-Object System.Windows.Forms.Timer
$dlTimer.Interval = 300

function Set-DlBusy {
    param([bool]$Busy)
    $script:Dl.Busy = $Busy
    $dlUrl.Enabled = -not $Busy
    $dlDirBtn.Enabled = -not $Busy
    $dlExtras.Enabled = -not $Busy
    $dlGo.Enabled = -not $Busy
    $dlStop.Visible = $Busy
    $dlBar.Visible = $Busy
}

function Show-DlNext {
    param([bool]$Show)
    foreach ($c in @($dlDoneHead, $dlResult, $dlOpen, $dlNextLbl, $dlToSplit, $dlToTr, $dlToMo)) { $c.Visible = $Show }
}

function Stop-DlWithProblem {
    param([string]$Message)
    $dlTimer.Stop()
    Set-DlBusy $false
    $dlStatus.ForeColor = $Bad
    $dlStatus.Text = 'The download did not finish.'
    if (-not $script:Closing) { Show-Problem $Message 'Download from YouTube' }
}

function Complete-Download {
    $dlTimer.Stop()
    $dlBar.Style = 'Continuous'
    $dlBar.Value = 1000
    $video = $script:Dl.Video
    if (-not ($video -and (Test-Path -LiteralPath $video))) {
        Stop-DlWithProblem "The download seemed to finish, but the video file couldn't be found in:`r`n$($dlDir.Text)"
        return
    }
    $script:Dl.Summary = ''
    $script:Dl.Csv = ''
    if ($dlExtras.Checked) {
        $dlStatus.Text = 'Making the stats summary...'
        try {
            $script:Dl.Summary = Export-StreamSummary -VideoPath $video -OnProgress {
                param($s)
                $dlStatus.Text = $s
                [System.Windows.Forms.Application]::DoEvents()
            }
        } catch { $script:Dl.Summary = '' }
        if ($script:Dl.Summary) {
            $csv = [System.IO.Path]::Combine((Split-Path -Parent $video),
                [System.IO.Path]::GetFileNameWithoutExtension($video) + ' - minute stats.csv')
            if (Test-Path -LiteralPath $csv) { $script:Dl.Csv = $csv }
        }
    }
    Set-DlBusy $false
    $dlBar.Visible = $false
    $dlStatus.ForeColor = $Muted
    $dlStatus.Text = 'Finished. Choose what to do with it below.'
    $lines = @('Video          ' + $video)
    if ($script:Dl.Summary) { $lines += ('Stats summary  ' + $script:Dl.Summary) }
    if ($script:Dl.Csv) { $lines += ('Minute stats   ' + $script:Dl.Csv) }
    if ($dlExtras.Checked -and -not $script:Dl.Summary) { $lines += 'Stats summary  (no stream data came back for this video)' }
    $vtt = Find-CaptionFile $video
    if ($vtt) { $lines += ('Captions       ' + $vtt) }
    $dlResult.Lines = $lines
    $dlDoneHead.Text = 'Downloaded: ' + [System.IO.Path]::GetFileName($video)
    Show-DlNext $true
    Set-SharedVideo $video
    if ($dlAutoTr.Checked -or $dlAutoMo.Checked) {
        Start-Pipeline -Files @($video) -DoTr $dlAutoTr.Checked -DoMo $dlAutoMo.Checked -Unattended
    }
}

$dlTimer.Add_Tick({
    try {
        $job = $script:Dl.Job
        if (-not $job) { return }
        $p = Read-YtDlpProgress -Job $job
        if ($job.Phase -eq 'video') {
            $dlBar.Value = [int][Math]::Min(1000, [Math]::Max(0, $p.Percent * 10))
        }
        $dlStatus.Text = $p.Status
        if ($p.Running) { return }

        $dlTimer.Stop()
        $exit = Get-YtDlpExitCode -Job $job
        if ($job.Phase -eq 'video') {
            $script:Dl.Video = Find-DownloadedVideo -OutDir $job.OutDir -Url $job.Url -ReportedPath $job.FinalPath
            if ($exit -ne 0 -or -not $script:Dl.Video) {
                $why = Get-YtDlpError -Job $job
                $script:Dl.Job = $null
                Stop-DlWithProblem ("YouTube didn't hand over the video.`r`n`r`n" + $why +
                    "`r`n`r`nCheck the link works in a browser. If it does, YouTube may have changed " +
                    "something that even the newest yt-dlp can't handle yet - try again in a day or two.")
                $script:YtDlpCheckedAt = [DateTime]::MinValue     # check again next time
                return
            }
            if ($dlExtras.Checked) {
                $dlBar.Style = 'Marquee'
                $dlStatus.Text = 'Video saved. Now saving the stream data...'
                $script:Dl.Job = Start-YtDlp -YtDlp $job.Process.StartInfo.FileName -FFmpeg $script:Tools.FFmpeg `
                    -Url $job.Url -OutDir $job.OutDir -Phase 'data'
                $dlTimer.Start()
                return
            }
        }
        # Data phase done - whatever it managed to save is used. Its
        # problems never cost the video.
        $script:Dl.Job = $null
        Complete-Download
    } catch {
        Stop-DlWithProblem $_.Exception.Message
    }
})

$dlDirBtn.Add_Click({
    $picked = Select-Folder -Title 'Choose where to save the downloaded video' -StartIn (Get-StartFolder $dlDir.Text)
    if ($picked) { $dlDir.Text = $picked }
})

$dlGo.Add_Click({
    if (-not $script:Tools.Ready) { return }
    $url = Test-VideoUrl $dlUrl.Text
    if (-not $url) {
        $dlStatus.ForeColor = $Bad
        $dlStatus.Text = 'Paste a full link first, like https://www.youtube.com/watch?v=...'
        $dlUrl.Focus() | Out-Null
        return
    }
    $outDir = $dlDir.Text
    if (-not $outDir) {
        $dlStatus.ForeColor = $Bad
        $dlStatus.Text = 'Choose a folder to save the video in.'
        return
    }
    # "Then transcribe it" runs with nobody watching, so anything it needs to
    # download is asked about now, while someone is here to say yes.
    if ($dlAutoTr.Checked -and -not $script:Pipe -and -not (Test-WhisperReady (Get-TrKey))) {
        $main.SelectedTab = $pgTr           # its progress bar shows the download
        if (-not (Initialize-Whisper (Get-TrKey))) {
            $main.SelectedTab = $pgDl
            $dlStatus.ForeColor = $Bad
            $dlStatus.Text = 'Not started - "Then transcribe it" needs the speech-to-text download first.'
            return
        }
        $main.SelectedTab = $pgDl
    }
    $dlStatus.ForeColor = $Muted
    Show-DlNext $false
    Set-DlBusy $true
    $dlBar.Style = 'Continuous'
    $dlBar.Value = 0

    $yt = Find-YtDlp -AppRoot $AppRoot
    if (-not $yt) {
        try {
            $yt = Install-YtDlp -AppRoot $AppRoot -OnProgress {
                param($pct, $text)
                $dlBar.Value = [int][Math]::Min(1000, [Math]::Max(0, $pct * 10))
                $dlStatus.Text = $text
                [System.Windows.Forms.Application]::DoEvents()
            }
        } catch {
            Stop-DlWithProblem $_.Exception.Message
            return
        }
        $dlBar.Value = 0
    }
    $updated = ''
    if ($yt) {
        # YouTube changes often, and an old yt-dlp is the usual reason a
        # download fails - so get the newest one first.
        $dlStatus.Text = 'Checking for a newer yt-dlp...'
        $dlBar.Style = 'Marquee'
        $updated = Update-YtDlp -YtDlp $yt -OnWait { [System.Windows.Forms.Application]::DoEvents() }
        $dlBar.Style = 'Continuous'
        if (-not $script:Dl.Busy) { return }          # cancelled meanwhile
    }

    try {
        $script:Dl.Job = Start-YtDlp -YtDlp $yt -FFmpeg $script:Tools.FFmpeg -Url $url -OutDir $outDir -Phase 'video'
    } catch {
        Stop-DlWithProblem ("Couldn't start the download.`r`n`r`n" + $_.Exception.Message)
        return
    }
    $script:YtDir = $outDir
    Save-LastFolder $outDir
    $dlStatus.Text = 'Contacting YouTube...'
    if ($updated) { $dlStatus.Text = $updated + '  Contacting YouTube...' }
    $dlTimer.Start()
})

$dlUrl.Add_KeyDown({
    param($sender, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
        $e.Handled = $true; $e.SuppressKeyPress = $true
        if ($dlGo.Enabled) { $dlGo.PerformClick() }
    }
})

$dlStop.Add_Click({
    if (-not $script:Dl.Busy) { return }
    $job = $script:Dl.Job
    $dlTimer.Stop()
    if ($job -and $job.Phase -eq 'data') {
        # The video is already saved - stop collecting data and use it.
        Stop-YtDlp -Job $job
        $script:Dl.Job = $null
        Complete-Download
        return
    }
    if ($job) { Stop-YtDlp -Job $job }
    $script:Dl.Job = $null
    Set-DlBusy $false
    $dlStatus.ForeColor = $Muted
    $dlStatus.Text = 'Cancelled. Downloading the same link again picks up where it stopped.'
})

$dlOpen.Add_Click({ Open-InExplorer $script:Dl.Video })
$dlToSplit.Add_Click({ Set-SharedVideo $script:Dl.Video; $main.SelectedTab = $pgSplit })
$dlToTr.Add_Click({ Set-SharedVideo $script:Dl.Video; $main.SelectedTab = $pgTr })
$dlToMo.Add_Click({ Set-SharedVideo $script:Dl.Video; $main.SelectedTab = $pgMo })

function Use-ClipboardLink {
    <#  A YouTube link on the clipboard goes straight into the empty box.  #>
    if ($script:Dl.Busy -or $dlUrl.Text.Trim()) { return }
    try {
        $clip = [System.Windows.Forms.Clipboard]::GetText()
        if ((Test-VideoUrl $clip) -and $clip -match '(?i)youtu') { $dlUrl.Text = $clip.Trim() }
    } catch { }
}

$ytLink.Add_LinkClicked({ $main.SelectedTab = $pgDl })

# --- tab 2: choosing the video ---------------------------------------------

$drop.Add_Click({ if (Test-CanBrowse) { Select-Source } })
$dropTitle.Add_Click({ if (Test-CanBrowse) { Select-Source } })
$dropSub.Add_Click({ if (Test-CanBrowse) { Select-Source } })
$dropKeys.Add_Click({ if (Test-CanBrowse) { Select-Source } })
Add-DropHandlers -Drop $splitDrop -Page $pgSplit -CanDrop { Test-CanBrowse } -OnFiles {
    param($files)
    Set-Source $files[0]
}


$browseOut.Add_Click({
    $start = Get-OutParent
    if (-not $start -or -not (Test-Path -LiteralPath $start)) { $start = Get-StartFolder }
    $picked = Select-Folder -Title 'Choose where to save - a new folder named after the video goes inside it' -StartIn $start
    if (-not $picked) { return }
    $script:OutParent = $picked
    $script:OutDirChosen = $true
    Update-SuggestedFolder
    Set-Ready
})

$spin.Add_ValueChanged({ Update-Notes; Update-GoText })

$saveAs.Add_SelectedIndexChanged({
    switch ($saveAs.SelectedIndex) {
        1       { $script:Output = 'both' }
        2       { $script:Output = 'audio' }
        default { $script:Output = 'video' }
    }
    Reset-PlanCache                     # clip filenames depend on it
    Update-Notes
    Update-GoText
    Set-Ready
})

$tabs.Add_SelectedIndexChanged({
    if ($script:Phase -eq 'running') { return }
    if ($tabs.SelectedIndex -eq 1) { $script:Mode = 'clips'; Set-ClipsLayout } else { $script:Mode = 'pieces' }
    Update-SuggestedFolder
    Update-Notes
    Update-GoText
    Set-Ready
})

# --- the timestamp clips -------------------------------------------------

function Update-ClipList {
    <#  Redraws the list from $script:ClipRows and refreshes everything that
        depends on it.  #>
    Reset-PlanCache
    $clipList.BeginUpdate()
    try {
        $clipList.Items.Clear()
        $n = 0
        foreach ($r in $script:ClipRows) {
            $n++
            $len = ''
            $st = ConvertFrom-TimeText $r.Start
            $en = ConvertFrom-TimeText $r.End
            if ($null -ne $st -and $null -ne $en -and $en -gt $st) { $len = Format-HMS ($en - $st) }
            $item = New-Object System.Windows.Forms.ListViewItem([string]$n)
            [void]$item.SubItems.Add([string]$r.Start)
            [void]$item.SubItems.Add([string]$r.End)
            [void]$item.SubItems.Add($len)
            [void]$item.SubItems.Add([string]$r.Name)
            if ($n % 2 -eq 0) { $item.BackColor = $Stripe }
            [void]$clipList.Items.Add($item)
        }
    } finally {
        $clipList.EndUpdate()
    }
    Update-Notes; Update-GoText; Set-Ready
}

function Set-EntryNote {
    param([string]$Text, [switch]$Problem)
    $entryNote.Text = $Text
    if ($Problem) { $entryNote.ForeColor = $Bad } else { $entryNote.ForeColor = $Muted }
}

function Reset-Entry {
    $tbStart.Text = ''
    $tbEnd.Text = ''
    $tbName.Text = ''
    $script:EditIndex = -1
    $btnAdd.Text = 'Add clip'
    Set-EntryNote 'Type times like 1:30, 12:05 or 1:02:45, then press Enter or Add clip.'
}

function Add-ClipFromBoxes {
    <#  Checks the three boxes and, if they make sense, adds (or, when a clip
        is being changed, replaces) a row in the list.  #>
    $startText = $tbStart.Text.Trim()
    $endText = $tbEnd.Text.Trim()
    $nameText = $tbName.Text.Trim()

    if (-not $startText -and -not $endText) {
        Set-EntryNote 'Type a start time and an end time first.' -Problem
        $tbStart.Focus() | Out-Null
        return
    }
    $st = ConvertFrom-TimeText $startText
    if ($null -eq $st) {
        Set-EntryNote ("'{0}' isn't a start time I understand. Try something like 1:30 or 1:02:45." -f $startText) -Problem
        $tbStart.Focus() | Out-Null; $tbStart.SelectAll()
        return
    }
    $en = ConvertFrom-TimeText $endText
    if ($null -eq $en) {
        if (-not $endText) { $why = 'Type an end time too.' }
        else { $why = ("'{0}' isn't an end time I understand. Try something like 2:45." -f $endText) }
        Set-EntryNote $why -Problem
        $tbEnd.Focus() | Out-Null; $tbEnd.SelectAll()
        return
    }
    if ($en -le $st) {
        Set-EntryNote 'The end time has to come after the start.' -Problem
        $tbEnd.Focus() | Out-Null; $tbEnd.SelectAll()
        return
    }
    if ($script:Info -and $st -ge $script:Info.Duration) {
        Set-EntryNote ('{0} is past the end of the video ({1}).' -f `
            (Format-TimeText $st), (Format-TimeText $script:Info.Duration)) -Problem
        $tbStart.Focus() | Out-Null; $tbStart.SelectAll()
        return
    }

    $row = [PSCustomObject]@{ Start = $startText; End = $endText; Name = $nameText }
    $list = [System.Collections.ArrayList]@($script:ClipRows)
    $verb = 'Added'
    if ($script:EditIndex -ge 0 -and $script:EditIndex -lt $list.Count) {
        $list[$script:EditIndex] = $row
        $number = $script:EditIndex + 1
        $verb = 'Updated'
    } else {
        [void]$list.Add($row)
        $number = $list.Count
    }
    $script:ClipRows = @($list)
    Update-ClipList
    Reset-Entry
    Set-EntryNote ('{0} clip {1}: {2} to {3}. Type the next one, or press the blue button below when done.' -f `
        $verb, $number, (Format-TimeText $st), (Format-TimeText $en))
    $tbStart.Focus() | Out-Null
}

function Edit-SelectedClip {
    if ($clipList.SelectedIndices.Count -eq 0) {
        Set-EntryNote 'Click a clip in the list first, then Edit.' -Problem
        return
    }
    $i = $clipList.SelectedIndices[0]
    $r = $script:ClipRows[$i]
    $tbStart.Text = $r.Start
    $tbEnd.Text = $r.End
    $tbName.Text = $r.Name
    $script:EditIndex = $i
    $btnAdd.Text = 'Save'
    Set-EntryNote ('Changing clip {0}. Fix it above and press Enter or Save. Esc cancels.' -f ($i + 1))
    $tbStart.Focus() | Out-Null
    $tbStart.SelectAll()
}

function Add-ClipRows {
    param($Rows)
    $script:ClipRows = @($script:ClipRows) + @($Rows)
    Update-ClipList
    return @($Rows).Count
}

function Import-Clipboard {
    $text = ''
    try { $text = [System.Windows.Forms.Clipboard]::GetText() } catch { }
    if (-not $text -or -not $text.Trim()) {
        Show-Problem ("There is nothing to paste." + [Environment]::NewLine + [Environment]::NewLine +
            "Copy your times first - two or three columns from Excel, or lines like" + [Environment]::NewLine +
            "  0:10 - 0:25 Opening remarks") 'Paste list'
        return
    }

    $dur = 0.0
    if ($script:Info) { $dur = $script:Info.Duration }
    $rows = @(ConvertFrom-PastedRows -Text $text -Duration $dur)
    if ($rows.Count -eq 0) {
        Show-Problem ("No times could be picked out of that." + [Environment]::NewLine + [Environment]::NewLine +
            "Each line needs a start and an end, like:" + [Environment]::NewLine +
            "  0:10 - 0:25 Opening remarks" + [Environment]::NewLine +
            "  1:30 to 2:45" + [Environment]::NewLine + [Environment]::NewLine +
            "Excel columns pasted straight in work too.") 'Paste list'
        return
    }

    $skipped = $script:LastPasteSkipped
    $n = Add-ClipRows $rows
    $message = ('Pasted {0} clip{1}.' -f $n, $(if ($n -eq 1) { '' } else { 's' }))
    if ($skipped -gt 0) {
        $message += (' {0} line{1} could not be read and {2} skipped.' -f `
            $skipped, $(if ($skipped -eq 1) { '' } else { 's' }),
            $(if ($skipped -eq 1) { 'was' } else { 'were' }))
        Set-EntryNote $message -Problem
    } else {
        Set-EntryNote $message
    }
}

$btnAdd.Add_Click({ Add-ClipFromBoxes })
$btnPaste.Add_Click({ Import-Clipboard })
$btnEdit.Add_Click({ Edit-SelectedClip })
$clipList.Add_DoubleClick({ Edit-SelectedClip })

$btnRemove.Add_Click({
    if ($clipList.SelectedIndices.Count -eq 0) {
        Set-EntryNote 'Click a clip in the list first, then Remove.' -Problem
        return
    }
    $gone = @{}
    foreach ($i in $clipList.SelectedIndices) { $gone[[int]$i] = $true }
    $keep = @()
    for ($i = 0; $i -lt @($script:ClipRows).Count; $i++) {
        if (-not $gone.ContainsKey($i)) { $keep += $script:ClipRows[$i] }
    }
    $script:ClipRows = $keep
    if ($script:EditIndex -ge 0) { Reset-Entry }
    Update-ClipList
    Set-EntryNote ('Removed {0} clip{1}.' -f $gone.Count, $(if ($gone.Count -eq 1) { '' } else { 's' }))
})

$btnClear.Add_Click({
    if (@($script:ClipRows).Count -eq 0) { return }
    $answer = [System.Windows.Forms.MessageBox]::Show($form,
        'Clear every clip from the list?', 'Clear all',
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    $script:ClipRows = @()
    Reset-Entry
    Update-ClipList
})

# Enter in any box adds the clip; Esc abandons a change. Ctrl+V with several
# lines on the clipboard imports them as a list instead of pasting into one box.
$onEntryKey = {
    param($sender, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
        $e.Handled = $true
        $e.SuppressKeyPress = $true
        Add-ClipFromBoxes
    } elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape -and $script:EditIndex -ge 0) {
        $e.Handled = $true
        $e.SuppressKeyPress = $true
        Reset-Entry
    } elseif ($e.Control -and $e.KeyCode -eq [System.Windows.Forms.Keys]::V) {
        $clip = ''
        try { $clip = [System.Windows.Forms.Clipboard]::GetText() } catch { }
        if ($clip -and ($clip.Trim().Contains("`n") -or $clip.Contains("`t"))) {
            $e.Handled = $true
            $e.SuppressKeyPress = $true
            Import-Clipboard
        }
    }
}
$tbStart.Add_KeyDown($onEntryKey)
$tbEnd.Add_KeyDown($onEntryKey)
$tbName.Add_KeyDown($onEntryKey)

$clipList.Add_KeyDown({
    param($sender, $e)
    if ($e.Control -and $e.KeyCode -eq [System.Windows.Forms.Keys]::V) {
        $e.Handled = $true; $e.SuppressKeyPress = $true
        Import-Clipboard
    } elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Delete) {
        $e.Handled = $true; $e.SuppressKeyPress = $true
        $btnRemove.PerformClick()
    } elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
        $e.Handled = $true; $e.SuppressKeyPress = $true
        Edit-SelectedClip
    }
})

$openFolder.Add_Click({
    if ($script:OutDir -and (Test-Path -LiteralPath $script:OutDir)) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $script:OutDir.TrimEnd('\'))
    }
})

$again.Add_Click({
    $script:Phase = 'idle'
    $script:Finishing = $false
    # A folder the user picked by hand is kept - only an auto-suggested one
    # gets re-suggested, which Update-SuggestedFolder already handles.
    # The tab may have been switched while the last run was going.
    if ($tabs.SelectedIndex -eq 1) { $script:Mode = 'clips' } else { $script:Mode = 'pieces' }
    if ($script:Job) { Remove-SplitJob -Job $script:Job; $script:Job = $null }
    if ($script:ClipJob) { Remove-ClipJob -Job $script:ClipJob; $script:ClipJob = $null }
    Update-SuggestedFolder
    Reset-Output
    $go.Visible = $true
    Update-GoText
    Set-Ready
})

# --- disk space -----------------------------------------------------------

function Test-RoomOnDisk {
    param([double]$NeedBytes, [string]$Dir = '')
    if (-not $Dir) { $Dir = $script:OutDir }
    try {
        $root = [System.IO.Path]::GetPathRoot($Dir)
        if (-not $root) { return $true }
        if ($root.StartsWith('\\')) { return $true }   # network share - can't measure it
        $drive = New-Object System.IO.DriveInfo($root)
        if (-not $drive.IsReady) { return $true }
        if ($drive.AvailableFreeSpace -lt ($NeedBytes * 1.03)) {
            $answer = [System.Windows.Forms.MessageBox]::Show($form,
                ("This will take about {0}, but drive {1} only has {2} free.`r`n`r`nCarry on anyway?" -f `
                    (Format-Size $NeedBytes), $root.TrimEnd('\'), (Format-Size $drive.AvailableFreeSpace)),
                'Not much room left',
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning)
            return ($answer -eq [System.Windows.Forms.DialogResult]::Yes)
        }
    } catch { }
    return $true
}

function Get-SpaceNeeded {
    <#  Rough bytes for $Seconds of output, given the Save choice.  #>
    param([double]$Seconds)
    $video = $script:Info.SizeBytes * ($Seconds / $script:Info.Duration)
    $audio = $script:Info.AudioBitRate / 8.0 * $Seconds
    switch ($script:Output) {
        'audio' { return $audio }
        'both'  { return $video + $audio }
    }
    return $video
}

# --- running --------------------------------------------------------------

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 400

function Lock-Controls {
    param([bool]$Locked)
    $browseOut.Enabled = -not $Locked
    $spin.Enabled = -not $Locked
    $saveAs.Enabled = (-not $Locked) -and ($null -eq $script:Info -or $script:Info.HasAudio)
    foreach ($c in @($tbStart, $tbEnd, $tbName, $btnAdd, $clipList, $btnEdit)) { $c.Enabled = -not $Locked }
    $btnPaste.Enabled = -not $Locked
    $btnRemove.Enabled = -not $Locked
    $btnClear.Enabled = -not $Locked
    $segEven.Enabled = -not $Locked
    $segClips.Enabled = -not $Locked
    if ($Locked) {
        $drop.Cursor = [System.Windows.Forms.Cursors]::Default
    } else {
        $drop.Cursor = [System.Windows.Forms.Cursors]::Hand
    }
}

function Reset-AfterFailure {
    <#  Puts the window back in a usable state after a run died on its feet.
        Without this the controls stay locked and only Cancel would help.  #>
    $timer.Stop()
    $script:Phase = 'idle'
    $script:Finishing = $false
    if ($script:ClipJob) { Stop-ClipJob -Job $script:ClipJob -CleanUp; $script:ClipJob = $null }
    if ($script:Job) { Stop-SplitJob -Job $script:Job -CleanUp; $script:Job = $null }
    $bar.Visible = $false
    $cancel.Visible = $false
    Lock-Controls $false
    $status.ForeColor = $Bad
    $status.Text = 'Stopped before it could finish.'
    Update-GoText
    Set-Ready
}

function Start-Run {
    $script:Phase = 'running'
    $script:Finishing = $false
    $go.Enabled = $false
    Lock-Controls $true
    Reset-Output
    $bar.Value = 0
    $bar.Visible = $true
    $cancel.Visible = $true
    $status.Text = 'Starting...'
    $timer.Start()
}

$go.Add_Click({
    if (-not $script:Info -or -not $script:OutDir) { return }

    if ($script:Mode -eq 'clips') {
        $plan = Get-ClipPlan
        if (-not $plan -or $plan.Clips.Count -eq 0) {
            Show-Problem 'Add at least one start and end time.' 'Nothing to cut'
            return
        }
        if ($plan.Errors.Count -gt 0) {
            Show-Problem (($plan.Errors | Select-Object -First 8) -join [Environment]::NewLine) 'Check these rows'
            return
        }

        # Clips from an earlier run with the same numbers are already in the
        # folder: replace them, or keep them and number this run after them.
        $clash = @(Get-ClipConflicts -Plan $plan -OutDir $script:OutDir)
        if ($clash.Count -gt 0) {
            $plural = $(if ($clash.Count -eq 1) { '' } else { 's' })
            $verb = $(if ($clash.Count -eq 1) { 'has' } else { 'have' })
            $msg = ("{0} file{1} from an earlier run already {2} the names this run would use, e.g.`r`n  {3}`r`n`r`n" +
                 "Yes  -  replace them`r`nNo  -  keep them, and number the new clips after them`r`nCancel  -  stop") -f `
                    $clash.Count, $plural, $verb, $clash[0]
            $answer = [System.Windows.Forms.MessageBox]::Show($form, $msg,
                'Clips already there', [System.Windows.Forms.MessageBoxButtons]::YesNoCancel,
                [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($answer -eq [System.Windows.Forms.DialogResult]::Cancel) { return }
            if ($answer -eq [System.Windows.Forms.DialogResult]::No) {
                $next = Get-NextClipNumber -OutDir $script:OutDir -Info $script:Info
                $plan = New-ClipPlan -Rows (Get-GridRows) -Info $script:Info -Output $script:Output -StartNumber $next
            }
        }

        $seconds = 0.0
        foreach ($c in $plan.Clips) { $seconds += $c.Duration }
        $need = Get-SpaceNeeded $seconds
        if (-not (Test-RoomOnDisk $need)) { return }

        if ($script:ClipJob) { Remove-ClipJob -Job $script:ClipJob; $script:ClipJob = $null }
        try {
            $script:ClipJob = New-ClipJob -FFmpeg $script:Tools.FFmpeg -Info $script:Info `
                -OutDir $script:OutDir -Clips $plan.Clips -WorkDir $script:WorkDir -Output $script:Output
        } catch {
            Show-Problem $_.Exception.Message "Couldn't start"
            return
        }

        Start-Run
        try {
            if (-not (Start-NextClip -Job $script:ClipJob)) { Complete-ClipRun }
        } catch {
            Reset-AfterFailure
            Show-Problem $_.Exception.Message "Couldn't start"
        }
        return
    }

    if (-not (Test-RoomOnDisk (Get-SpaceNeeded $script:Info.Duration))) { return }

    if ($script:Job) { Remove-SplitJob -Job $script:Job; $script:Job = $null }
    try {
        $script:Job = New-SplitProcess -FFmpeg $script:Tools.FFmpeg -Info $script:Info `
            -OutDir $script:OutDir -Pieces ([int]$spin.Value) -WorkDir $script:WorkDir -Output $script:Output
    } catch {
        Show-Problem $_.Exception.Message "Couldn't start"
        return
    }
    Start-Run
})

$cancel.Add_Click({
    if ($script:Phase -ne 'running') { return }
    $timer.Stop()
    $script:Phase = 'idle'
    $message = 'Cancelled. Anything half-written was removed.'

    if ($script:Mode -eq 'clips' -and $script:ClipJob) {
        $kept = @($script:ClipJob.Results | Where-Object { $_.Ok }).Count
        Stop-ClipJob -Job $script:ClipJob -CleanUp
        $script:ClipJob = $null
        if ($kept -gt 0) {
            $message = ('Cancelled. The {0} clip{1} already finished were kept.' -f `
                $kept, $(if ($kept -eq 1) { '' } else { 's' }))
        }
    } elseif ($script:Job) {
        Stop-SplitJob -Job $script:Job -CleanUp
        $script:Job = $null
    }

    # The tab may have been switched while that run was going.
    if ($tabs.SelectedIndex -eq 1) { $script:Mode = 'clips' } else { $script:Mode = 'pieces' }

    $bar.Visible = $false
    $cancel.Visible = $false
    Lock-Controls $false
    $status.ForeColor = $Muted
    $status.Text = $message
    Update-GoText
    Set-Ready
})

function Show-Finished {
    param([string[]]$Lines, [bool]$Ok, [string]$HeadOk, [string]$HeadBad, [string]$Tail, [bool]$HasFiles)
    # The verification pump lets the user close the window; there is nothing
    # left to paint on if they did.
    if ($form.IsDisposed -or $form.Disposing) { return }
    $go.Visible = $false
    Lock-Controls $false
    $resultBox.Lines = $Lines
    $resultBox.Visible = $true
    $resultHead.Visible = $true
    $again.Visible = $true
    $openFolder.Visible = $HasFiles
    if ($Ok) {
        $bar.Value = 1000
        $resultHead.ForeColor = $Good
        $resultHead.Text = $HeadOk
        $status.ForeColor = $Muted
    } else {
        $bar.Visible = $false
        $resultHead.ForeColor = $Bad
        $resultHead.Text = $HeadBad
        $status.ForeColor = $Bad
    }
    $status.Text = $Tail
}

function Complete-Run {
    if ($script:Finishing) { return }
    $script:Finishing = $true

    # Hold our own reference: the message pumps below let the user close the
    # window, which would otherwise null and dispose $script:Job mid-flight.
    $job = $script:Job
    $timer.Stop()
    # Mark it finished straight away, or closing the window during the pump
    # would offer to bin pieces that have just succeeded.
    $script:Phase = 'done'
    $cancel.Visible = $false
    if (-not $job) { $script:Finishing = $false; return }

    $status.Text = 'Checking the pieces...'
    $form.Refresh()
    [System.Windows.Forms.Application]::DoEvents()

    $exit = -1
    try {
        $job.Process.WaitForExit(10000) | Out-Null
        $exit = $job.Process.ExitCode
    } catch { }

    $res = $null
    try {
        $res = Test-SplitResult -FFProbe $script:Tools.FFProbe -Job $job -OnProgress {
            param($n, $total)
            $status.Text = ('Checking piece {0} of {1}...' -f $n, $total)
            [System.Windows.Forms.Application]::DoEvents()
        }
    } catch { }

    $lines = @()
    if ($res) { foreach ($r in $res.Rows) { $lines += $r.Text } }
    $ok = ($exit -eq 0 -and $res -and $res.Ok)

    # "Video + audio": now that the video pieces are known to be good, take
    # each one's soundtrack out into a matching audio file, then check those.
    $audioProblems = @()
    $audioRes = $null
    if ($ok -and $job.Output -eq 'both') {
        try {
            $audioProblems = @(Export-PieceAudio -FFmpeg $script:Tools.FFmpeg -Job $job -OnProgress {
                param($n, $total)
                $status.Text = ('Saving the audio for piece {0} of {1}...' -f $n, $total)
                [System.Windows.Forms.Application]::DoEvents()
            })
            $audioRes = Test-SplitResult -FFProbe $script:Tools.FFProbe -Job $job -Ext $job.AudioExt -OnProgress {
                param($n, $total)
                $status.Text = ('Checking audio file {0} of {1}...' -f $n, $total)
                [System.Windows.Forms.Application]::DoEvents()
            }
        } catch {
            $audioProblems += $_.Exception.Message
        }
        if ($audioRes) {
            $lines += ''
            foreach ($r in $audioRes.Rows) { $lines += $r.Text }
            $audioProblems += $audioRes.Problems
        }
        if ($audioProblems.Count -gt 0 -or -not $audioRes -or -not $audioRes.Ok) { $ok = $false }
    }
    if ($ok) {
        try {
            $job.OutDir = Publish-Export -Source $job.StagingDir -Destination $job.Destination -Directory
            $job.StagingDir = ''
            $script:OutDir = $job.OutDir
            $outBox.Text = $job.OutDir
        } catch {
            $ok = $false
            $audioProblems += $_.Exception.Message
        }
    }

    $tail = ''
    if ($ok) {
        $elapsed = ([DateTime]::UtcNow - $job.StartedAt).TotalSeconds
        $tail = ('Finished in {0}. Combined length matches the original.' -f (Format-HMS $elapsed))
    } else {
        $tail = 'Something went wrong.'
    }

    # Bring the video's stream data (stats, chat, captions) along with it.
    if ($ok) {
        $copied = 0
        try { $copied = Copy-SidecarFiles -Info $script:Info -OutDir $job.OutDir } catch { }
        if ($copied -gt 0) { $tail += (' Copied {0} stream data file{1} in as well.' -f $copied, $(if ($copied -eq 1) { '' } else { 's' })) }
    }

    $count = 0
    if ($res) { $count = $res.Count }
    $headOk = ('Done. {0} pieces saved, nothing re-encoded.' -f $count)
    if ($job.Output -eq 'audio') {
        $headOk = ('Done. {0} audio pieces saved, nothing re-encoded.' -f $count)
    } elseif ($job.Output -eq 'both') {
        $headOk = ('Done. {0} pieces saved, each with its own .{1} audio file.' -f $count, $job.AudioExt)
    }

    Show-Finished -Lines $lines -Ok $ok `
        -HeadOk $headOk `
        -HeadBad 'The split could not be verified or saved.' `
        -Tail $tail -HasFiles $ok

    $script:Finishing = $false

    if (-not $ok) {
        $detail = @()
        if ($res) { $detail += $res.Problems }
        $detail += $audioProblems
        if ($exit -ne 0) { $detail += "The video engine stopped with code $exit." }
        $ffErr = Get-SplitError -Job $job
        if ($ffErr) { $detail += $ffErr }
        Remove-SplitJob -Job $job
        $script:Job = $null
        if ($detail.Count -gt 0) {
            Show-Problem (($detail | Select-Object -First 6) -join "`r`n")
        }
    }
}

function Complete-ClipRun {
    if ($script:Finishing) { return }
    $script:Finishing = $true

    $job = $script:ClipJob
    $timer.Stop()
    $script:Phase = 'done'
    $cancel.Visible = $false
    if (-not $job) { $script:Finishing = $false; return }

    $lines = @()
    foreach ($r in $job.Results) { $lines += (Format-ClipRow $r) }

    $made = @($job.Results | Where-Object { $_.Ok }).Count
    $ok = ($job.Failures.Count -eq 0 -and $made -eq $job.Total)

    $tail = ''
    if ($ok) {
        $elapsed = ([DateTime]::UtcNow - $job.StartedAt).TotalSeconds
        $withLead = @($job.Results | Where-Object { $_.LeadIn -ge 0.05 }).Count
        $tail = ('Finished in {0}.' -f (Format-HMS $elapsed))
        if ($withLead -gt 0) {
            $tail += (' {0} clip{1} carry hidden lead-in - see the list.' -f `
                $withLead, $(if ($withLead -eq 1) { '' } else { 's' }))
        }
    } else {
        $tail = ('{0} of {1} clips were made.' -f $made, $job.Total)
    }

    if ($made -gt 0) {
        $copied = 0
        try { $copied = Copy-SidecarFiles -Info $script:Info -OutDir $job.OutDir } catch { }
        if ($copied -gt 0) { $tail += (' Copied {0} stream data file{1} in as well.' -f $copied, $(if ($copied -eq 1) { '' } else { 's' })) }
    }

    $plural = $(if ($made -eq 1) { '' } else { 's' })
    $headOk = ('Done. {0} clip{1} cut out, nothing re-encoded.' -f $made, $plural)
    if ($job.Output -eq 'audio') {
        $headOk = ('Done. {0} audio clip{1} cut out, nothing re-encoded.' -f $made, $plural)
    } elseif ($job.Output -eq 'both') {
        $headOk = ('Done. {0} clip{1} cut out, each with its own audio file.' -f $made, $plural)
    }

    Show-Finished -Lines $lines -Ok $ok `
        -HeadOk $headOk `
        -HeadBad 'Some clips did not come out - see the list below.' `
        -Tail $tail -HasFiles ($made -gt 0)

    $script:Finishing = $false

    if (-not $ok -and $job.Failures.Count -gt 0) {
        Show-Problem (@($job.Failures | Select-Object -First 8) -join "`r`n")
    }
}

$timer.Add_Tick({
  try {
    if ($script:Phase -ne 'running') { return }

    # ---- timestamp clips: one ffmpeg per clip, started as each finishes ----
    if ($script:Mode -eq 'clips') {
        $job = $script:ClipJob
        if (-not $job) { return }

        $p = Read-ClipProgress -Job $job
        $bar.Value = [int][Math]::Min(1000, [Math]::Max(0, $p.Percent * 10))
        $status.Text = ('Clip {0} of {1}          {2:N0}%          {3}' -f `
            $p.Number, $job.Total, $p.Percent, (Format-Approx $p.Eta))

        if (-not $p.Running) {
            Complete-Clip -Job $job -FFProbe $script:Tools.FFProbe
            if (-not (Start-NextClip -Job $job)) { Complete-ClipRun }
        }
        return
    }

    # ---- even pieces: one pass over the whole file ----
    $job = $script:Job
    if (-not $job) { return }

    $p = Read-SplitProgress -Job $job
    $bar.Value = [int][Math]::Min(1000, [Math]::Max(0, $p.Percent * 10))
    if ($p.Percent -lt 0.5) {
        $status.Text = 'Reading the file...'
    } else {
        $status.Text = ('Piece {0} of {1}          {2:N0}%          {3}' -f `
            $p.Piece, $job.Pieces, $p.Percent, (Format-Approx $p.Eta))
    }

    if (-not $p.Running) { Complete-Run }
  } catch {
    Reset-AfterFailure
    Show-Problem $_.Exception.Message
  }
})


# ===========================================================================
#  Tab 3: Transcribe
# ===========================================================================

$trTimer = New-Object System.Windows.Forms.Timer
$trTimer.Interval = 400

function Get-TrKey {
    foreach ($k in $trRadios.Keys) { if ($trRadios[$k].Checked) { return $k } }
    return 'balanced'
}

function Get-TrUseGpu {
    <#  Whether to transcribe on the graphics card: ticked, and there is an
        NVIDIA card to do it.  #>
    return ($trGpu.Checked -and (Test-NvidiaGpu))
}

function Update-TrChoices {
    <#  Model sizes, whether each is already downloaded, and a rough time for
        the chosen file(s).  #>
    $gpu = Get-TrUseGpu
    foreach ($k in $trRadios.Keys) {
        $m = $script:WhisperModels[$k]
        $size = ('{0} MB download' -f $m.SizeMB)
        if ($m.SizeMB -ge 1000) { $size = ('{0:N1} GB download' -f ($m.SizeMB / 1000.0)) }
        if (Test-WhisperModel -AppRoot $AppRoot -Key $k) { $size = 'downloaded' }
        $est = ''
        if ($script:TrTotal -gt 0) { $est = '   -   ' + (Get-TranscribeEstimate -Seconds $script:TrTotal -Key $k -Gpu:$gpu) }
        $default = ''
        if ($k -eq 'balanced') { $default = ' (recommended)' }
        if ($k -eq 'best') { $default = ' (most accurate)' }
        $trRadios[$k].Text = ('{0}{1}   -   {2}, {3}{4}' -f $m.Name, $default, $m.Model, $size, $est)
    }

    if (Test-NvidiaGpu) {
        $trGpu.Enabled = -not $script:TrBusy
        $gpuSize = ' - a one-time {0} MB download' -f $script:WhisperGpuSizeMB
        if (Find-WhisperCli -AppRoot $AppRoot -Gpu) { $gpuSize = '' }
        $trGpu.Text = ('Use the NVIDIA graphics card  -  many times faster{0}' -f $gpuSize)
    } else {
        $trGpu.Checked = $false
        $trGpu.Enabled = $false
        $trGpu.Text = 'Use the graphics card  -  needs an NVIDIA card, and none was found on this PC'
    }

    $engine = 'The speech-to-text engine (whisper.cpp, about 9 MB) is downloaded the first time.'
    if (Find-WhisperCli -AppRoot $AppRoot) { $engine = 'The speech-to-text engine (whisper.cpp) is ready.' }
    if ($gpu) {
        $trNote.Text = ('Runs on this PC on the graphics card - free, nothing is uploaded. Times are rough. {0}' -f $engine)
    } else {
        $trNote.Text = ('Runs on this PC using all {0} processor threads - free, nothing is uploaded. Times are rough. {1}' -f `
            [Environment]::ProcessorCount, $engine)
    }
}

function Set-TrSource {
    param([string[]]$Paths)
    $Paths = @($Paths | Where-Object { $_ })
    if ($Paths.Count -eq 0 -or -not $script:Tools.Ready -or $script:TrBusy) { return }
    $infos = @()
    foreach ($p in $Paths) {
        try {
            $infos += Get-VideoInfo -FFProbe $script:Tools.FFProbe -Path $p
        } catch {
            Report-Problem $_.Exception.Message "Can't use that file"
            return
        }
    }
    $silent = @($infos | Where-Object { -not $_.HasAudio })
    if ($silent.Count -gt 0) {
        Report-Problem ("This has no sound, so there is nothing to transcribe:`r`n" + $silent[0].Name) "Can't use that file"
        return
    }
    $script:TrFiles = @($infos | ForEach-Object { $_.Path })
    $script:TrInfo = $infos[0]
    $script:TrTotal = 0.0
    foreach ($i in $infos) { $script:TrTotal += $i.Duration }
    Save-LastFolder $infos[0].Path

    if ($infos.Count -eq 1) {
        $trDrop.Title.Text = $infos[0].Name
        $trDrop.Sub.Text = Get-InfoLine $infos[0]
        if (Read-SavedTranscript $infos[0].Path) {
            $trDrop.Keys.Text = 'A transcript already sits beside it - transcribing again replaces it.'
        } else {
            $trDrop.Keys.Text = 'The transcript is saved beside it as .transcript.srt, .txt and .json.'
        }
        if ($infos[0].Width -gt 0) {
            Set-SharedVideo $infos[0].Path
            $script:SyncTr = $script:SharedStamp
        }
    } else {
        $trDrop.Title.Text = ('{0} files' -f $infos.Count)
        $trDrop.Sub.Text = ('{0} of sound in total   -   {1} ... {2}' -f (Format-HMS $script:TrTotal),
            $infos[0].Name, $infos[$infos.Count - 1].Name)
        $trDrop.Keys.Text = 'Each gets its own transcript files, saved beside it.'
    }
    $trDrop.Title.ForeColor = $Ink

    $cap = $null
    if ($infos.Count -eq 1) { $cap = Find-CaptionFile $infos[0].Path }
    $script:TrCaptions = $cap
    $trCapNote.Visible = [bool]$cap
    $trCapBtn.Visible = [bool]$cap

    $trDoneHead.Visible = $false
    $trResult.Visible = $false
    $trOpen.Visible = $false
    $trToMo.Visible = $false
    $trStatus.Text = ''
    $trStatus.ForeColor = $Muted
    $trGo.Enabled = $true
    Update-TrChoices
}

function Select-TrSource {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Choose a video, or one or more audio files, to transcribe'
    $dlg.Filter = 'Video and audio|*.mp4;*.mov;*.m4v;*.mkv;*.avi;*.wmv;*.webm;*.m4a;*.mp3;*.wav;*.flac;*.ogg;*.opus;*.aac;*.mka|All files|*.*'
    $dlg.Multiselect = $true
    $dlg.InitialDirectory = Get-StartFolder
    if ($dlg.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
        Set-TrSource @($dlg.FileNames)
    }
}

function Set-TrBusy {
    param([bool]$Busy)
    $script:TrBusy = $Busy
    $trGo.Enabled = (-not $Busy) -and (@($script:TrFiles).Count -gt 0)
    $trStop.Visible = $Busy
    $trBar.Visible = $Busy
    $trCapBtn.Enabled = -not $Busy
    foreach ($r in $trRadios.Values) { $r.Enabled = -not $Busy }
    $trGpu.Enabled = (-not $Busy) -and (Test-NvidiaGpu)
    $trVad.Enabled = -not $Busy
    if ($Busy) { $trDrop.Panel.Cursor = [System.Windows.Forms.Cursors]::Default }
    else { $trDrop.Panel.Cursor = [System.Windows.Forms.Cursors]::Hand }
}

function Show-TrDone {
    param($Outputs, [string]$Head)
    $lines = @()
    foreach ($o in @($Outputs)) {
        $lines += $o.Txt
        $lines += $o.Srt
        $lines += $o.Json
        $lines += ''
    }
    $trResult.Lines = $lines
    $trResult.Visible = $true
    $trDoneHead.Text = $Head
    $trDoneHead.ForeColor = $Good
    $trDoneHead.Visible = $true
    $trOpen.Visible = $true
    $trToMo.Visible = ($null -ne $script:TrInfo -and $script:TrInfo.Width -gt 0)
    $script:TrLastOutput = @($Outputs)[0].Txt
    # The Best moments tab should re-read the transcript next time.
    $script:MoTranscriptKey = ''
    if ($script:MoInfo) { try { $script:MoSources.HasTranscript = Test-HasTranscript $script:MoInfo.Path; Update-MoSignals } catch { } }
}

function Stop-TrWithProblem {
    param([string]$Message)
    $trTimer.Stop()
    if ($script:TrJob) { Stop-TranscribeJob -Job $script:TrJob; $script:TrJob = $null }
    Set-TrBusy $false
    $trStatus.ForeColor = $Bad
    $trStatus.Text = 'Stopped before it could finish.'
    if (-not $script:Closing) { Report-Problem $Message 'Transcribe' }
    Request-PipeStep 'tr-failed'
}

function Test-WhisperReady {
    <#  Everything the current Transcribe settings need is downloaded.  #>
    param([string]$Key)
    if (-not (Find-WhisperCli -AppRoot $AppRoot)) { return $false }
    if (-not (Test-WhisperModel -AppRoot $AppRoot -Key $Key)) { return $false }
    if ((Get-TrUseGpu) -and -not (Find-WhisperCli -AppRoot $AppRoot -Gpu)) { return $false }
    if ($trVad.Checked -and -not (Test-WhisperVad -AppRoot $AppRoot)) { return $false }
    return $true
}

function Initialize-Whisper {
    <#  Makes sure whisper.cpp, the chosen model and the extras that are
        ticked (graphics-card build, voice detection) are downloaded, asking
        first. Returns $true when ready.  #>
    param([string]$Key)
    if (Test-WhisperReady $Key) { return $true }
    $model = $script:WhisperModels[$Key]
    $cli = Find-WhisperCli -AppRoot $AppRoot
    $haveModel = Test-WhisperModel -AppRoot $AppRoot -Key $Key
    $needGpu = (Get-TrUseGpu) -and -not (Find-WhisperCli -AppRoot $AppRoot -Gpu)
    $needVad = $trVad.Checked -and -not (Test-WhisperVad -AppRoot $AppRoot)

    $what = @()
    if (-not $cli) { $what += '  - the speech-to-text engine, whisper.cpp (about 9 MB)' }
    if ($needGpu) { $what += ('  - its NVIDIA graphics-card version (about {0} MB)' -f $script:WhisperGpuSizeMB) }
    if (-not $haveModel) { $what += ('  - the {0} speech model, {1} ({2} MB)' -f $model.Name, $model.Model, $model.SizeMB) }
    if ($needVad) { $what += '  - the voice-detection model (under 1 MB)' }
    $answer = [System.Windows.Forms.MessageBox]::Show($form,
        ("Transcribing needs a one-time download into the app's own folder:`r`n`r`n" + ($what -join "`r`n") +
         "`r`n`r`nAll free, and all run on this PC. Download now?"),
        'Transcribe', [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return $false }

    $script:TrStopAsked = $false
    Set-TrBusy $true
    $trStatus.ForeColor = $Muted
    $trBar.Value = 0
    $progress = {
        param($pct, $text)
        $trBar.Value = [int][Math]::Min(1000, [Math]::Max(0, $pct * 10))
        $trStatus.Text = $text
        [System.Windows.Forms.Application]::DoEvents()
    }
    $stopAsked = { return [bool]$script:TrStopAsked }
    $cancelled = {
        Set-TrBusy $false; Update-TrChoices; $trStatus.Text = 'Cancelled.'
    }
    try {
        if (-not $cli) {
            if (-not (Install-WhisperCli -AppRoot $AppRoot -OnProgress $progress -ShouldStop $stopAsked)) { & $cancelled; return $false }
        }
        if ($needGpu) {
            if (-not (Install-WhisperCli -AppRoot $AppRoot -Gpu -OnProgress $progress -ShouldStop $stopAsked)) { & $cancelled; return $false }
        }
        if (-not $haveModel) {
            if (-not (Install-WhisperModel -AppRoot $AppRoot -Key $Key -OnProgress $progress -ShouldStop $stopAsked)) { & $cancelled; return $false }
        }
        if ($needVad) {
            if (-not (Install-WhisperModel -AppRoot $AppRoot -Vad -OnProgress $progress -ShouldStop $stopAsked)) { & $cancelled; return $false }
        }
    } catch {
        Set-TrBusy $false
        Update-TrChoices
        $trStatus.ForeColor = $Bad
        $trStatus.Text = 'The download did not finish.'
        Show-Problem $_.Exception.Message 'Transcribe'
        return $false
    }
    Set-TrBusy $false
    Update-TrChoices
    if ($script:TrStopAsked) { $trStatus.Text = 'Cancelled.'; return $false }
    $trStatus.Text = ''
    return $true
}

function Start-TrRun {
    <#  Starts transcribing the chosen file(s). Whisper must be ready.  #>
    param([string]$Key)
    $cpu = Find-WhisperCli -AppRoot $AppRoot
    $gpu = ''
    if (Get-TrUseGpu) { $gpu = Find-WhisperCli -AppRoot $AppRoot -Gpu }
    if ((-not $cpu -and -not $gpu) -or @($script:TrFiles).Count -eq 0) { return $false }
    $vad = ''
    if ($trVad.Checked -and (Test-WhisperVad -AppRoot $AppRoot)) { $vad = Get-WhisperVadPath $AppRoot }
    $model = $script:WhisperModels[$Key]
    try {
        $script:TrJob = New-TranscribeJob -FFmpeg $script:Tools.FFmpeg -FFProbe $script:Tools.FFProbe `
            -CpuCli ([string]$cpu) -GpuCli ([string]$gpu) -VadPath $vad `
            -ModelPath (Get-WhisperModelPath -AppRoot $AppRoot -Key $Key) `
            -ModelName $model.Model -Inputs $script:TrFiles -WorkDir $script:WorkDir
    } catch {
        Report-Problem $_.Exception.Message "Couldn't start"
        return $false
    }
    $script:TrStopAsked = $false
    Set-TrBusy $true
    $trDoneHead.Visible = $false; $trResult.Visible = $false; $trOpen.Visible = $false; $trToMo.Visible = $false
    $trStatus.ForeColor = $Muted
    $trBar.Value = 0
    $trStatus.Text = 'Starting...'
    $trTimer.Start()
    return $true
}

$trGo.Add_Click({
    if ($script:TrBusy -or @($script:TrFiles).Count -eq 0) { return }
    $key = Get-TrKey
    if (-not (Initialize-Whisper $key)) { return }
    [void](Start-TrRun $key)
})

$trTimer.Add_Tick({
    try {
        $job = $script:TrJob
        if (-not $job) { $trTimer.Stop(); return }
        $p = Step-TranscribeJob -Job $job
        $trBar.Value = [int][Math]::Min(1000, [Math]::Max(0, $p.Percent * 10))
        $eta = ''
        if ($p.Eta -gt 0) { $eta = '     ' + (Format-Approx $p.Eta) }
        $trStatus.Text = ('{0}{1}' -f $p.Status, $eta)
        if ($p.Running) { return }

        $trTimer.Stop()
        $elapsed = ([DateTime]::UtcNow - $job.StartedAt).TotalSeconds
        $outs = $job.Outputs
        $n = @($outs).Count
        $script:TrJob = $null
        Set-TrBusy $false
        $trStatus.ForeColor = $Muted
        $trStatus.Text = ('Finished in {0}.' -f (Format-HMS $elapsed))
        if ($job.Notes.Count -gt 0) {
            $trStatus.Text += ' ' + [string]$job.Notes[0]
            Add-PipeLog ([string]$job.Notes[0])
        }
        $head = 'Done. Transcript saved beside the file.'
        if ($n -gt 1) { $head = ('Done. {0} transcripts saved, each beside its file.' -f $n) }
        Show-TrDone $outs $head
        Add-PipeLog ('transcribed in {0}' -f (Format-HMS $elapsed))
        Request-PipeStep 'tr-done'
    } catch {
        Stop-TrWithProblem $_.Exception.Message
    }
})

function Stop-TrRun {
    $script:TrStopAsked = $true
    if ($script:TrJob) {
        $trTimer.Stop()
        $done = @($script:TrJob.Outputs).Count
        Stop-TranscribeJob -Job $script:TrJob
        $script:TrJob = $null
        Set-TrBusy $false
        $trStatus.ForeColor = $Muted
        $trStatus.Text = 'Cancelled.'
        if ($done -gt 0) { $trStatus.Text = ('Cancelled. The {0} transcript{1} already finished were kept.' -f $done, $(if ($done -eq 1) { '' } else { 's' })) }
    }
}

$trStop.Add_Click({
    if (-not $script:TrBusy) { return }
    if ($script:Pipe) { Stop-Pipeline; return }
    Stop-TrRun
})

$trCapBtn.Add_Click({
    if ($script:TrBusy -or -not $script:TrCaptions -or -not $script:TrInfo) { return }
    try {
        $trStatus.ForeColor = $Muted
        $trStatus.Text = 'Converting the captions...'
        [System.Windows.Forms.Application]::DoEvents()
        $segs = ConvertFrom-Vtt $script:TrCaptions
        if ($segs.Count -eq 0) { throw 'The caption file had no text in it.' }
        $out = Write-TranscriptFiles -Segments $segs -MediaPath $script:TrInfo.Path -Source 'YouTube captions'
        $trStatus.Text = ('{0:N0} caption lines turned into a transcript.' -f $segs.Count)
        Show-TrDone @($out) 'Done. YouTube captions saved as the transcript.'
    } catch {
        $trStatus.ForeColor = $Bad
        $trStatus.Text = ''
        Show-Problem $_.Exception.Message 'Use YouTube captions'
    }
})

$trOpen.Add_Click({ Open-InExplorer $script:TrLastOutput })
$trToMo.Add_Click({
    if ($script:TrInfo -and $script:TrInfo.Width -gt 0) { Set-SharedVideo $script:TrInfo.Path }
    $script:SyncMo = -1
    $main.SelectedTab = $pgMo
})

foreach ($c in @($trDrop.Panel, $trDrop.Title, $trDrop.Sub, $trDrop.Keys)) {
    $c.Add_Click({ if (-not $script:TrBusy -and $script:Tools.Ready) { Select-TrSource } })
}
Add-DropHandlers -Drop $trDrop -Page $pgTr -CanDrop { (-not $script:TrBusy) -and $script:Tools.Ready } -OnFiles {
    param($files)
    Set-TrSource $files
}
foreach ($r in $trRadios.Values) { $r.Add_CheckedChanged({ Update-TrChoices }) }
$trGpu.Add_CheckedChanged({ Update-TrChoices })

# ===========================================================================
#  Tab 4: Best moments
# ===========================================================================

$moTimer = New-Object System.Windows.Forms.Timer
$moTimer.Interval = 300

function Get-MoWeights {
    $w = @{}
    foreach ($g in $moGroups.Keys) { $w[$g] = [int]$moW[$g].Value }
    return $w
}

function Get-MoOutput {
    switch ($moSaveAs.SelectedIndex) {
        1 { return 'audio' }
        2 { return 'both' }
    }
    return 'video'
}

function Update-MoSignals {
    <#  Greys out the weights for signals this video doesn't have, and says
        what was found.  #>
    $src = $script:MoSources
    $have = @{ hype = $false; laughter = $false; chat = $false; replay = $false; transcript = $false }
    if ($src) {
        $have.hype = $src.HasAudio
        $have.laughter = $src.HasAudio
        $have.chat = $src.HasChat
        $have.replay = $src.HasReplay
        $have.transcript = $src.HasTranscript
    }
    foreach ($g in $moGroups.Keys) {
        $on = [bool]$have[$g]
        $moW[$g].Enabled = $on -and $script:MoPhase -eq 'idle'
        $moWL[$g].ForeColor = $(if ($on) { $Ink } else { $Muted })
        $moWL[$g].Text = $(if ($on) { $moGroups[$g] } else { $moGroups[$g] + ' (none)' })
    }
    if (-not $src) { $moSignals.Text = ''; return }
    $found = @()
    $missing = @()
    if ($src.HasAudio) { $found += 'the sound' } else { $missing += 'no sound' }
    if ($src.HasChat) { $found += 'chat replay' } else { $missing += 'no chat replay' }
    if ($src.Heatmap.Count -gt 0) { $found += 'most-replayed graph' }
    if ($src.Mentions.Count -gt 0) { $found += ('{0} comment timestamps' -f $src.Mentions.Count) }
    if (-not $src.HasReplay) { $missing += 'no most-replayed data' }
    if ($src.HasTranscript) { $found += 'transcript' } else { $missing += 'no transcript yet (Transcribe tab)' }
    if ($src.HasVideo) { $found += 'the picture (for menus)' }
    $moSkipMenus.Enabled = $src.HasVideo -and $script:MoPhase -eq 'idle'
    $text = 'Using: ' + ($found -join ', ') + '.'
    if ($missing.Count -gt 0) { $text += '   Missing: ' + ($missing -join ', ') + '.' }
    $moSignals.Text = $text
}

function Set-MoBusy {
    param([string]$Phase)
    $script:MoPhase = $Phase
    $busy = ($Phase -ne 'idle')
    foreach ($c in @($moCount, $moBefore, $moAfter, $moOutBtn, $moSaveAs, $moFind, $moAll, $moNone, $moSkipMenus,
                     $moSnap, $moSearch, $moSearchBtn, $moTune, $moStartBack, $moStartFwd, $moEndBack, $moEndFwd)) { $c.Enabled = -not $busy }
    $moCut.Enabled = (-not $busy) -and @($script:MoMoments).Count -gt 0
    $moSaveAs.Enabled = (-not $busy) -and ($null -eq $script:MoInfo -or $script:MoInfo.HasAudio)
    $moFind.Enabled = (-not $busy) -and ($null -ne $script:MoInfo)
    $moStop.Visible = $busy
    $moBar.Visible = $busy
    if ($busy) { $moOpen.Visible = $false }
    if ($busy) { $moDrop.Panel.Cursor = [System.Windows.Forms.Cursors]::Default }
    else { $moDrop.Panel.Cursor = [System.Windows.Forms.Cursors]::Hand }
    Update-MoSignals
}

function Update-MoOutDir {
    if ($script:MoOutChosen -or -not $script:MoInfo) { return }
    $script:MoOutDir = Join-Path (Split-Path -Parent $script:MoInfo.Path) `
        ((Get-ShortFolderName $script:MoInfo.Stem) + ' - best moments')
    $moOut.Text = $script:MoOutDir
    $moOut.ForeColor = $Ink
}

function Clear-MoList {
    $script:MoMoments = @()
    $moList.Items.Clear()
    $moCut.Enabled = $false
}

function Set-MoSource {
    param([string]$Path)
    if (-not $Path -or -not $script:Tools.Ready -or $script:MoPhase -ne 'idle') { return }
    try {
        Initialize-MomentsEngine -AppRoot $AppRoot
    } catch {
        Report-Problem ("The Best moments engine couldn't start.`r`n`r`n" + $_.Exception.Message) 'Best moments'
        return
    }
    try {
        $info = Get-VideoInfo -FFProbe $script:Tools.FFProbe -Path $Path
    } catch {
        Report-Problem $_.Exception.Message "Can't use that file"
        return
    }
    $moDrop.Title.Text = $info.Name
    $moDrop.Title.ForeColor = $Ink
    $moDrop.Sub.Text = 'Reading its stream data...'
    [System.Windows.Forms.Application]::DoEvents()

    $script:MoInfo = $info
    $script:MoSources = Get-MomentSources -Info $info
    $script:MoTranscriptKey = ''
    if (-not $script:MoCache -or $script:MoCache.Path -ne $info.Path) { $script:MoCache = $null }
    $script:MoOutChosen = $false
    Update-MoOutDir
    Save-LastFolder $info.Path
    Set-SharedVideo $info.Path
    $script:SyncMo = $script:SharedStamp

    $moDrop.Sub.Text = Get-InfoLine $info
    if (-not $info.HasAudio) { $moSaveAs.SelectedIndex = 0 }
    Clear-MoList
    $moStatus.ForeColor = $Muted
    $moStatus.Text = 'Set the weights, then Find Moments.'
    try {
        $tuned = Get-ChannelWeights -Channel $script:MoSources.Channel
        if ($tuned) {
            foreach ($g in $moGroups.Keys) {
                if ($tuned.ContainsKey($g)) { $moW[$g].Value = [decimal][Math]::Max(0, [Math]::Min(100, [int]$tuned[$g])) }
            }
            $moStatus.Text = ('Using your tuned weights for {0}. Find Moments when ready.' -f $script:MoSources.Channel)
        }
    } catch { }
    $moOpen.Visible = $false
    Set-MoBusy 'idle'
}

function Select-MoSource {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Choose the video to find the best moments in'
    $dlg.Filter = 'Video files|*.mp4;*.mov;*.m4v;*.mkv;*.avi;*.wmv;*.webm|All files|*.*'
    $dlg.InitialDirectory = Get-StartFolder
    if ($dlg.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) { Set-MoSource $dlg.FileName }
}

function Get-MoTranscript {
    if (-not $script:MoInfo -or -not $script:MoSources.HasTranscript) { return $null }
    if ($script:MoTranscriptKey -eq $script:MoInfo.Path) { return $script:MoTranscript }
    $script:MoTranscript = Read-Transcript $script:MoInfo.Path
    $script:MoTranscriptKey = $script:MoInfo.Path
    return $script:MoTranscript
}

function Show-MoList {
    <#  Puts moments in the list, all ticked.  #>
    param($Moments)
    $script:MoMoments = @($Moments)
    $moList.BeginUpdate()
    try {
        $moList.Items.Clear()
        foreach ($m in $script:MoMoments) {
            $item = New-Object System.Windows.Forms.ListViewItem([string]$m.Rank)
            [void]$item.SubItems.Add(('{0} - {1}' -f (Format-TimeText $m.ClipStart), (Format-TimeText $m.ClipEnd)))
            [void]$item.SubItems.Add((Format-HMS ($m.ClipEnd - $m.ClipStart)))
            [void]$item.SubItems.Add(('{0:N2}' -f $m.Score))
            [void]$item.SubItems.Add('')
            [void]$item.SubItems.Add($m.Reason)
            $item.Checked = $true
            $item.Tag = $m.Rank
            if ($m.Rank % 2 -eq 0) { $item.BackColor = $Stripe }
            [void]$moList.Items.Add($item)
        }
    } finally { $moList.EndUpdate() }
    $moCut.Enabled = ($script:MoMoments.Count -gt 0) -and $script:MoPhase -eq 'idle'
    $moOpen.Visible = $false
}

function Show-MoMoments {
    <#  Scores the signals with the current weights and lists the moments.
        Quick - the slow listening was done once and is kept.  #>
    $info = $script:MoInfo
    $moStatus.ForeColor = $Muted
    $moStatus.Text = 'Weighing the signals...'
    [System.Windows.Forms.Application]::DoEvents()
    $tr = Get-MoTranscript
    $z = Get-MomentSignals -Job $script:MoCache.Job -Info $info -Sources $script:MoSources -Transcript $tr
    if ($z.Count -eq 0) {
        $moStatus.Text = ''
        Report-Problem 'This video has no sound, chat, most-replayed data or transcript to go on.' 'Best moments'
        Request-PipeStep 'mo-failed'
        return
    }
    $weights = Get-MoWeights
    $menuMask = $null
    if ($moSkipMenus.Checked -and $script:MoCache.Job.HasVideo) { $menuMask = $script:MoCache.Job.StaticMask }
    $combined = Get-CombinedScore -Z $z -Weights $weights -Bins $script:MoCache.Job.Bins -MenuMask $menuMask
    if ($combined.Factor.Count -eq 0 -or @($combined.Factor.Values | Where-Object { $_ -gt 0 }).Count -eq 0) {
        $moStatus.Text = ''
        Report-Problem 'Every weight for the signals this video has is 0. Raise at least one.' 'Best moments'
        Request-PipeStep 'mo-failed'
        return
    }
    $moments = @(Find-BestMoments -Z $z -Combined $combined -Info $info -Count ([int]$moCount.Value) `
        -Before ([double]$moBefore.Value) -After ([double]$moAfter.Value) -Transcript $tr -Snap:($moSnap.Checked))
    $script:MoWeightsUsed = $weights
    $script:MoSignalsUsed = @()
    foreach ($g in $moGroups.Keys) {
        if ($weights[$g] -gt 0 -and $moW[$g].Enabled) { $script:MoSignalsUsed += $moGroups[$g] }
    }
    $script:MoTrSource = ''
    if ($tr) { $script:MoTrSource = $tr.Source }
    Show-MoList $moments

    $total = 0.0
    foreach ($m in $moments) { $total += ($m.ClipEnd - $m.ClipStart) }
    if ($moments.Count -eq 0) {
        $moStatus.Text = 'Nothing stood out. Try other weights.'
    } else {
        $more = ''
        if ($moments.Count -lt [int]$moCount.Value) { $more = ' (fewer than asked: moments close together were merged)' }
        $moStatus.Text = ('{0} moment{1}, {2} in total{3}. Untick any you do not want, then Cut Selected.' -f `
            $moments.Count, $(if ($moments.Count -eq 1) { '' } else { 's' }), (Format-HMS $total), $more)
    }
    if ($moments.Count -gt 0) { Request-PipeStep 'mo-found' } else { Add-PipeLog 'nothing stood out'; Request-PipeStep 'mo-failed' }
}

function Get-MoChecked {
    $picked = @()
    foreach ($item in $moList.Items) {
        if ($item.Checked) { $picked += @($script:MoMoments | Where-Object { $_.Rank -eq [int]$item.Tag }) }
    }
    return $picked
}

function Stop-MoWithProblem {
    param([string]$Message)
    $moTimer.Stop()
    if ($script:MoSignalJob) { try { $script:MoSignalJob.Cancel() } catch { }; $script:MoSignalJob = $null }
    if ($script:MoClipJob) {
        Stop-ClipJob -Job $script:MoClipJob -CleanUp
        Save-MoResults $script:MoClipJob
        $moOpen.Visible = ($script:MoClipJob.Results.Count -gt 0)
        $script:MoClipJob = $null
    }
    Set-MoBusy 'idle'
    $moStatus.ForeColor = $Bad
    $moStatus.Text = 'Stopped before it could finish.'
    if (-not $script:Closing) { Report-Problem $Message 'Best moments' }
    Request-PipeStep 'mo-failed'
}

function Start-MoFind {
    <#  Finds the moments: listens first if this video hasn't been, then
        scores. Returns $false if it couldn't start.  #>
    if (-not $script:MoInfo -or $script:MoPhase -ne 'idle') { return $false }
    if ($script:MoCache -and $script:MoCache.Path -eq $script:MoInfo.Path) {
        try { Show-MoMoments } catch { Report-Problem $_.Exception.Message 'Best moments'; Request-PipeStep 'mo-failed' }
        return $true
    }
    Clear-MoList
    try {
        $script:MoSignalJob = Start-SignalJob -FFmpeg $script:Tools.FFmpeg -Info $script:MoInfo -Sources $script:MoSources `
            -WorkDir $script:WorkDir
    } catch {
        Report-Problem $_.Exception.Message "Couldn't start"
        return $false
    }
    Set-MoBusy 'analysing'
    $moBar.Value = 0
    $moStatus.ForeColor = $Muted
    $moStatus.Text = 'Listening to the soundtrack...'
    $script:MoStartedAt = [DateTime]::UtcNow
    $moTimer.Start()
    return $true
}

$moFind.Add_Click({ [void](Start-MoFind) })

function Get-MoCutVideos {
    <#  Full paths of the video files a cutting run made (none for audio).  #>
    param($Job)
    return @($Job.Results | Where-Object { $_.Ok -and $_.Name -like '*.mp4' } |
        ForEach-Object { Join-Path $Job.OutDir $_.Name })
}

function Save-MoResults {
    param($Job)
    $completed = @{}
    foreach ($r in $Job.Results) {
        if ($r.Ok) { $completed[$r.Number] = $r.Name }
    }
    $saved = @($Job.SelectedMoments | Where-Object { $completed.ContainsKey($_.Rank) })
    $script:MoLastFiles = @(Get-MoCutVideos $Job)
    $script:MoLastDir = $Job.OutDir
    foreach ($m in $saved) {
        $path = Join-Path $Job.OutDir $completed[$m.Rank]
        $m | Add-Member -NotePropertyName SavedPath -NotePropertyValue $path -Force
    }
    if ($saved.Count) {
        try {
            [void](Export-MomentReport -Moments $saved -Info $Job.Info -OutDir $Job.OutDir `
                -Weights $script:MoWeightsUsed -SignalsUsed $script:MoSignalsUsed -TranscriptSource $script:MoTrSource)
        } catch { $Job.Failures += ('Could not save the moments report: ' + $_.Exception.Message) }
    }
}

function Complete-MoCut {
    $job = $script:MoClipJob
    $moTimer.Stop()
    $script:MoClipJob = $null
    Set-MoBusy 'idle'
    if (-not $job) { return }
    $made = @($job.Results | Where-Object { $_.Ok }).Count
    $elapsed = ([DateTime]::UtcNow - $job.StartedAt).TotalSeconds
    Save-MoResults $job
    $moOpen.Visible = ($made -gt 0)
    if ($job.Failures.Count -eq 0 -and $made -eq $job.Total) {
        $moStatus.ForeColor = $Good
        $moStatus.Text = ('Done in {0}. {1} moment{2} cut, plus "best moments.txt" and ".csv".' -f `
            (Format-HMS $elapsed), $made, $(if ($made -eq 1) { '' } else { 's' }))
    } else {
        $moStatus.ForeColor = $Bad
        $moStatus.Text = ('{0} of {1} moments were cut.' -f $made, $job.Total)
        if (-not $script:Closing) { Report-Problem (@($job.Failures | Select-Object -First 8) -join "`r`n") 'Best moments' }
    }
    Add-PipeLog ('{0} moment{1} cut into {2}' -f $made, $(if ($made -eq 1) { '' } else { 's' }), $job.OutDir)
    Request-PipeStep 'mo-cut-done'
}

function Start-MoCut {
    <#  Cuts the ticked moments. Returns $false if it couldn't start.  #>
    if (-not $script:MoInfo -or $script:MoPhase -ne 'idle') { return $false }
    $picked = @(Get-MoChecked)
    if ($picked.Count -eq 0) { Report-Problem 'Tick at least one moment to cut.' 'Nothing to cut'; return $false }
    if (-not $script:MoOutDir) { Report-Problem 'Choose where to save the moments.' 'Best moments'; return $false }
    $output = Get-MoOutput
    if ($output -ne 'video' -and -not $script:MoInfo.HasAudio) { $output = 'video' }
    try {
        $plan = New-MomentClipPlan -Moments $picked -Info $script:MoInfo -Output $output
        if ($plan.Errors.Count -gt 0) { throw (($plan.Errors | Select-Object -First 6) -join "`r`n") }
        $seconds = 0.0
        foreach ($c in $plan.Clips) { $seconds += $c.Duration }
        $need = 0.0
        if ($output -ne 'audio') { $need += $script:MoInfo.SizeBytes * ($seconds / $script:MoInfo.Duration) }
        if ($output -ne 'video') { $need += $script:MoInfo.AudioBitRate / 8.0 * $seconds }
        if (-not $script:Pipe) {
            if (-not (Test-RoomOnDisk -NeedBytes $need -Dir $script:MoOutDir)) { return $false }
        }

        [void][IO.Directory]::CreateDirectory($script:MoOutDir)
        $stage = New-ExportStagingDirectory $script:MoOutDir
        try { $runDir = Publish-Export $stage (Join-Path $script:MoOutDir 'Run') -Directory }
        finally { if ([IO.Directory]::Exists($stage)) { [IO.Directory]::Delete($stage) } }
        $script:MoClipJob = New-ClipJob -FFmpeg $script:Tools.FFmpeg -Info $script:MoInfo `
            -OutDir $runDir -Clips $plan.Clips -WorkDir $script:WorkDir -Output $output
        $script:MoClipJob | Add-Member -NotePropertyName SelectedMoments -NotePropertyValue $picked
    } catch {
        $script:MoClipJob = $null
        Report-Problem $_.Exception.Message "Couldn't start"
        return $false
    }
    Set-MoBusy 'cutting'
    $moBar.Value = 0
    $moStatus.ForeColor = $Muted
    $moStatus.Text = 'Starting...'
    try {
        if (-not (Start-NextClip -Job $script:MoClipJob)) { Complete-MoCut; return $true }
    } catch {
        Stop-MoWithProblem $_.Exception.Message
        return $true
    }
    $moTimer.Start()
    return $true
}

$moCut.Add_Click({ [void](Start-MoCut) })

$moTimer.Add_Tick({
    try {
        if ($script:MoPhase -eq 'analysing') {
            $job = $script:MoSignalJob
            if (-not $job) { $moTimer.Stop(); return }
            $moBar.Value = [int][Math]::Min(1000, [Math]::Max(0, $job.Percent * 10))
            $eta = ''
            $elapsed = ([DateTime]::UtcNow - $script:MoStartedAt).TotalSeconds
            if ($job.Percent -gt 3 -and $job.Percent -lt 100) { $eta = '     ' + (Format-Approx (($elapsed / $job.Percent) * (100 - $job.Percent))) }
            $moStatus.Text = $job.Status + $eta
            if ($job.State -eq 1) { return }
            $moTimer.Stop()
            $script:MoSignalJob = $null
            if ($job.State -eq 2) {
                $script:MoCache = [PSCustomObject]@{ Path = $script:MoInfo.Path; Job = $job }
                Set-MoBusy 'idle'
                Show-MoMoments
            } elseif ($job.State -eq 3) {
                Stop-MoWithProblem $job.Error
            } else {
                Set-MoBusy 'idle'
                $moStatus.Text = 'Cancelled.'
                Request-PipeStep 'mo-failed'
            }
            return
        }
        if ($script:MoPhase -eq 'cutting') {
            $job = $script:MoClipJob
            if (-not $job) { $moTimer.Stop(); return }
            $p = Read-ClipProgress -Job $job
            $moBar.Value = [int][Math]::Min(1000, [Math]::Max(0, $p.Percent * 10))
            $moStatus.Text = ('Moment {0} of {1}          {2:N0}%          {3}' -f `
                $p.Number, $job.Total, $p.Percent, (Format-Approx $p.Eta))
            if (-not $p.Running) {
                Complete-Clip -Job $job -FFProbe $script:Tools.FFProbe
                if (-not (Start-NextClip -Job $job)) { Complete-MoCut }
            }
        }
    } catch {
        Stop-MoWithProblem $_.Exception.Message
    }
})

function Stop-MoRun {
    if ($script:MoPhase -eq 'analysing' -and $script:MoSignalJob) {
        $moTimer.Stop()
        try { $script:MoSignalJob.Cancel() } catch { }
        $script:MoSignalJob = $null
        Set-MoBusy 'idle'
        $moStatus.ForeColor = $Muted
        $moStatus.Text = 'Cancelled.'
    } elseif ($script:MoPhase -eq 'cutting' -and $script:MoClipJob) {
        $moTimer.Stop()
        $kept = @($script:MoClipJob.Results | Where-Object { $_.Ok }).Count
        Stop-ClipJob -Job $script:MoClipJob -CleanUp
        Save-MoResults $script:MoClipJob
        $script:MoClipJob = $null
        Set-MoBusy 'idle'
        $moStatus.ForeColor = $Muted
        $moStatus.Text = ('Cancelled. {0} moment{1} already cut were kept.' -f $kept, $(if ($kept -eq 1) { '' } else { 's' }))
        $moOpen.Visible = ($kept -gt 0)
    }
}

$moStop.Add_Click({
    if ($script:Pipe) { Stop-Pipeline; return }
    Stop-MoRun
})

# --- transcript search ----------------------------------------------------

function Show-MoSearch {
    $q = $moSearch.Text.Trim()
    if (-not $script:MoInfo -or $script:MoPhase -ne 'idle') { return }
    if (-not $q) { Show-Problem 'Type a word or phrase to look for, e.g.  no way, pentakill' 'Search the transcript'; return }
    $tr = Get-MoTranscript
    if (-not $tr) {
        Show-Problem "This video has no transcript yet. Make one on the Transcribe tab (or use its YouTube captions), then search." 'Search the transcript'
        return
    }
    $moments = @(Search-TranscriptMoments -Transcript $tr -Query $q -Info $script:MoInfo `
        -Before ([double]$moBefore.Value) -After ([double]$moAfter.Value) -Snap:($moSnap.Checked))
    $script:MoWeightsUsed = Get-MoWeights
    $script:MoSignalsUsed = @(('transcript search: ' + $q))
    $script:MoTrSource = $tr.Source
    Show-MoList $moments
    if ($moments.Count -eq 0) {
        $moStatus.ForeColor = $Muted
        $moStatus.Text = ('"{0}" isn''t said anywhere in the transcript.' -f $q)
    } else {
        $hits = 0
        foreach ($m in $moments) { $hits += [int]$m.Score }
        $moStatus.ForeColor = $Muted
        $moStatus.Text = ('{0} place{1} ({2} mention{3}), in time order. Untick any you do not want, then Cut Selected.' -f `
            $moments.Count, $(if ($moments.Count -eq 1) { '' } else { 's' }), $hits, $(if ($hits -eq 1) { '' } else { 's' }))
    }
}
$moSearchBtn.Add_Click({ try { Show-MoSearch } catch { Show-Problem $_.Exception.Message 'Search the transcript' } })
$moSearch.Add_KeyDown({
    param($sender, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
        $e.Handled = $true; $e.SuppressKeyPress = $true
        try { Show-MoSearch } catch { Show-Problem $_.Exception.Message 'Search the transcript' }
    }
})

# --- the selected moment: play, nudge, rate --------------------------------

function Get-MoSelected {
    if ($moList.SelectedItems.Count -eq 0) { return $null }
    $item = $moList.SelectedItems[0]
    $m = @($script:MoMoments | Where-Object { $_.Rank -eq [int]$item.Tag }) | Select-Object -First 1
    if (-not $m) { return $null }
    return [PSCustomObject]@{ Item = $item; Moment = $m }
}

function Move-MoEdge {
    <#  Moves the selected moment's start or end by $By seconds.  #>
    param([string]$Edge, [double]$By)
    if ($script:MoPhase -ne 'idle') { return }
    $sel = Get-MoSelected
    if (-not $sel) { $moStatus.ForeColor = $Muted; $moStatus.Text = 'Click a moment in the list first.'; return }
    $m = $sel.Moment
    $at = $m.ClipEnd + $By
    if ($Edge -eq 'start') { $at = $m.ClipStart + $By }
    Set-MomentEdge -Moment $m -Edge $Edge -At $at
}

function Set-MomentEdge {
    <#  Puts one moment's start or end at $At seconds (kept at least 5 s
        long and inside the video), and updates its row. Used by the nudge
        buttons and by the player's "Start here" / "End here".  #>
    param($Moment, [string]$Edge, [double]$At)
    if ($script:MoPhase -ne 'idle' -or -not $script:MoInfo -or $script:MoMoments -notcontains $Moment) { return }
    $m = $Moment
    $Rank = $m.Rank
    $dur = $script:MoInfo.Duration
    if ($Edge -eq 'start') {
        $m.ClipStart = [Math]::Max(0.0, [Math]::Min($m.ClipEnd - 5.0, $At))
    } else {
        $m.ClipEnd = [Math]::Min($dur, [Math]::Max($m.ClipStart + 5.0, $At))
    }
    # The file on disk (if any) no longer matches.
    $m.File = ''
    $m.Audio = ''
    if ($m.PSObject.Properties['SavedPath']) { $m.SavedPath = '' }
    $m.Text = @()
    Set-MomentText -Moments @($m) -Transcript (Get-MoTranscript)
    foreach ($item in $moList.Items) {
        if ([int]$item.Tag -ne $Rank) { continue }
        $item.SubItems[1].Text = ('{0} - {1}' -f (Format-TimeText $m.ClipStart), (Format-TimeText $m.ClipEnd))
        $item.SubItems[2].Text = (Format-HMS ($m.ClipEnd - $m.ClipStart))
    }
    $moStatus.ForeColor = $Muted
    $moStatus.Text = ('Moment {0} is now {1} - {2}.' -f $m.Rank, (Format-TimeText $m.ClipStart), (Format-TimeText $m.ClipEnd))
    if ($script:Player -and $script:Player.Moment -eq $m -and $script:Player.Path -eq $script:MoInfo.Path) {
        $script:Player.Start = $m.ClipStart
        $script:Player.End = $m.ClipEnd
        Update-PlayerLabel
    }
}

function Set-MoRating {
    param([int]$Rating)
    $sel = Get-MoSelected
    if (-not $sel) { $moStatus.ForeColor = $Muted; $moStatus.Text = 'Click a moment in the list first.'; return }
    $m = $sel.Moment
    if (-not $m.Groups) {
        $moStatus.ForeColor = $Muted
        $moStatus.Text = 'Only moments from Find Moments can be rated (search results have no signal scores).'
        return
    }
    $m.Rating = $Rating
    $sel.Item.SubItems[4].Text = $(if ($Rating -gt 0) { 'good' } else { 'bad' })
    try {
        $n = Save-MomentRating -Channel $script:MoSources.Channel -Info $script:MoInfo -Moment $m -Rating $Rating
        $moStatus.ForeColor = $Muted
        $moStatus.Text = ('Saved. {0} rating{1} for {2} so far - "Tune from my ratings" uses them.' -f `
            $n, $(if ($n -eq 1) { '' } else { 's' }), $script:MoSources.Channel)
    } catch {
        Show-Problem ("Couldn't save the rating.`r`n`r`n" + $_.Exception.Message) 'Rate'
    }
}

$moPlay.Add_Click({ Show-MomentPreview })
$moStartBack.Add_Click({ Move-MoEdge 'start' -5 })
$moStartFwd.Add_Click({ Move-MoEdge 'start' 5 })
$moEndBack.Add_Click({ Move-MoEdge 'end' -5 })
$moEndFwd.Add_Click({ Move-MoEdge 'end' 5 })
$moGood.Add_Click({ Set-MoRating 1 })
$moBad.Add_Click({ Set-MoRating -1 })

$moTune.Add_Click({
    if (-not $script:MoSources) { Show-Problem 'Load a video first, so the app knows whose stream it is.' 'Tune weights'; return }
    try {
        $t = Get-TunedWeights -Channel $script:MoSources.Channel
    } catch {
        Show-Problem $_.Exception.Message 'Tune weights'
        return
    }
    if (-not $t.Ok) { Show-Problem $t.Message 'Tune weights'; return }
    foreach ($g in $moGroups.Keys) {
        if ($t.Weights.ContainsKey($g)) { $moW[$g].Value = [decimal][Math]::Max(0, [Math]::Min(100, [int]$t.Weights[$g])) }
    }
    try { Save-ChannelWeights -Channel $script:MoSources.Channel -Weights (Get-MoWeights) } catch { }
    $moStatus.ForeColor = $Muted
    $moStatus.Text = $t.Message + ' Press Find Moments to use them.'
})

$moOutBtn.Add_Click({
    $start = $script:MoOutDir
    if (-not $start -or -not (Test-Path -LiteralPath $start)) {
        if ($script:MoInfo) { $start = Split-Path -Parent $script:MoInfo.Path } else { $start = Get-StartFolder }
    }
    $picked = Select-Folder -Title 'Choose the folder to save the best moments in' -StartIn $start
    if (-not $picked) { return }
    $script:MoOutDir = $picked
    $script:MoOutChosen = $true
    $moOut.Text = $picked
    $moOut.ForeColor = $Ink
})

$moAll.Add_Click({ foreach ($i in $moList.Items) { $i.Checked = $true } })
$moNone.Add_Click({ foreach ($i in $moList.Items) { $i.Checked = $false } })
$moOpen.Add_Click({ Open-InExplorer $script:MoLastDir })
$moToVt.Add_Click({
    $files = @($script:MoLastFiles | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    if ($files.Count -eq 0 -or $script:VtJob) { return }
    $main.SelectedTab = $pgVt
    Set-VtSource $files
})

# Weights or the count changing only needs a re-score, which is quick.
$onMoSetting = {
    if ($script:MoPhase -ne 'idle' -or -not $script:MoCache -or -not $script:MoInfo) { return }
    if ($script:MoCache.Path -ne $script:MoInfo.Path -or @($script:MoMoments).Count -eq 0) { return }
    $moStatus.ForeColor = $Muted
    $moStatus.Text = 'Settings changed - press Find Moments to update the list (instant now).'
}
foreach ($g in $moGroups.Keys) { $moW[$g].Add_ValueChanged($onMoSetting) }
$moCount.Add_ValueChanged($onMoSetting)
$moBefore.Add_ValueChanged($onMoSetting)
$moAfter.Add_ValueChanged($onMoSetting)
$moSkipMenus.Add_CheckedChanged($onMoSetting)
$moSnap.Add_CheckedChanged($onMoSetting)

# ===========================================================================
#  The in-app player: Windows Media Player's own control, in a window of the
#  app's. It plays a stretch of a video straight from the source - nothing
#  is cut first - and for a moment, "Start here" / "End here" move its
#  edges to wherever playback is. Where Windows has no Media Player (the "N"
#  editions, or it was removed), the default player is used instead.
# ===========================================================================

$script:PlayerSource = @'
using System;
using System.ComponentModel;
using System.Windows.Forms;

public class VsWmpHost : AxHost
{
    // Windows Media Player's ActiveX control.
    public VsWmpHost() : base("6BF52A52-394A-11d3-B153-00C04F79FAA6") { }
    public object Wmp { get { return GetOcx(); } }
    public void StartInit() { ((ISupportInitialize)this).BeginInit(); }
    public void FinishInit() { ((ISupportInitialize)this).EndInit(); }
}
'@
$script:Player = $null
$script:PlayerOk = $null              # untried / works / doesn't

function Initialize-PlayerType {
    if ($null -ne $script:PlayerOk) { return $script:PlayerOk }
    $script:PlayerOk = $false
    try {
        if (-not ('VsWmpHost' -as [type])) {
            Add-Type -TypeDefinition $script:PlayerSource -Language CSharp `
                -ReferencedAssemblies System.Windows.Forms -ErrorAction Stop
        }
        $script:PlayerOk = $true
    } catch { }
    return $script:PlayerOk
}

function Update-PlayerLabel {
    $p = $script:Player
    if (-not $p -or $p.Form.IsDisposed) { return }
    $pos = 0.0
    try { $pos = [double]$p.Wmp.controls.currentPosition } catch { }
    $what = $p.Title
    if ($p.End -gt $p.Start) {
        $what += ('     {0} - {1}  ({2})' -f (Format-TimeText $p.Start), (Format-TimeText $p.End), (Format-HMS ($p.End - $p.Start)))
    }
    $canEdit = $p.Moment -and $p.Path -eq $script:MoInfo.Path -and $script:MoPhase -eq 'idle' -and $script:MoMoments -contains $p.Moment
    $p.BtnStart.Enabled = $canEdit
    $p.BtnEnd.Enabled = $canEdit
    $p.Label.Text = $what + ('     now at {0}' -f (Format-TimeText $pos))
    $playing = $false
    try { $playing = ([int]$p.Wmp.playState -eq 3) } catch { }
    $p.BtnPause.Text = $(if ($playing) { 'Pause' } else { 'Play' })
}

function New-PlayerWindow {
    <#  Builds and shows the player window. Throws if Media Player can't be
        loaded, so the caller can fall back to the default player.  #>
    $s = Get-Scale
    $f = New-Object System.Windows.Forms.Form
    $f.Text = 'Video Splitter - player'
    $f.AutoScaleMode = 'None'
    $f.ClientSize = New-Object System.Drawing.Size([int](960 * $s), [int](620 * $s))
    $f.MinimumSize = New-Object System.Drawing.Size([int](560 * $s), [int](380 * $s))
    $f.StartPosition = 'CenterScreen'
    $f.BackColor = $Page
    $f.Font = New-Font 9
    $f.KeyPreview = $true
    if ($form.Icon) { $f.Icon = $form.Icon }

    $ax = New-Object VsWmpHost
    $ax.Dock = 'Fill'
    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = 'Bottom'
    $bar.Height = [int](82 * $s)
    $bar.BackColor = $Card
    $bar.Padding = New-Object System.Windows.Forms.Padding([int](10 * $s), [int](4 * $s), [int](10 * $s), [int](4 * $s))

    $lbl = New-Label '' 0 0 100 ([int](26 * $s)) (New-Font 9.5 'Regular' 'Segoe UI Semibold') $Ink
    $lbl.Dock = 'Top'
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.Dock = 'Fill'
    $flow.WrapContents = $false
    $flow.BackColor = $Card

    $bh = [int](30 * $s)
    $bReplay = New-SmallButton 'Replay' 0 0 ([int](80 * $s)) $bh
    $bPause  = New-SmallButton 'Pause' 0 0 ([int](70 * $s)) $bh
    $bBack   = New-SmallButton '<< 5 s' 0 0 ([int](66 * $s)) $bh
    $bFwd    = New-SmallButton '5 s >>' 0 0 ([int](66 * $s)) $bh
    $bStart  = New-SmallButton 'Start here' 0 0 ([int](92 * $s)) $bh
    $bEnd    = New-SmallButton 'End here' 0 0 ([int](86 * $s)) $bh
    $bOpen   = New-SmallButton 'Open in my player' 0 0 ([int](140 * $s)) $bh
    $loop = New-Object System.Windows.Forms.CheckBox
    $loop.Text = 'Loop'
    $loop.Font = New-Font 9
    $loop.Size = New-Object System.Drawing.Size([int](64 * $s), $bh)
    $loop.Margin = New-Object System.Windows.Forms.Padding([int](10 * $s), 3, 3, 3)
    foreach ($b in @($bPause, $bStart, $bEnd)) { $b.Font = New-Font 9 'Regular' 'Segoe UI Semibold'; $b.ForeColor = $Accent }
    $tips.SetToolTip($bStart, "Move this moment's start to where the video is now")
    $tips.SetToolTip($bEnd, "Move this moment's end to where the video is now")
    $tips.SetToolTip($bReplay, 'Back to the start of the stretch')
    foreach ($c in @($bReplay, $bPause, $bBack, $bFwd, $loop, $bStart, $bEnd, $bOpen)) { $flow.Controls.Add($c) }
    $bar.Controls.Add($flow)
    $bar.Controls.Add($lbl)

    # Docking runs from the last control added back to the first, so the bar
    # claims the bottom before the picture fills what is left.
    $ax.StartInit()
    $f.Controls.Add($ax)
    $f.Controls.Add($bar)
    $ax.FinishInit()

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 200

    $p = [PSCustomObject]@{
        Form = $f; Ax = $ax; Wmp = $null; Timer = $timer; Label = $lbl; Loop = $loop
        BtnPause = $bPause; BtnStart = $bStart; BtnEnd = $bEnd
        Path = ''; Start = 0.0; End = 0.0; Moment = $null; Title = ''; Seeked = $true
    }

    $bReplay.Add_Click({
        $p = $script:Player; if (-not $p) { return }
        try { $p.Wmp.controls.currentPosition = $p.Start; $p.Wmp.controls.play() } catch { }
    })
    $bPause.Add_Click({ Switch-PlayerPause })
    $bBack.Add_Click({ Move-PlayerBy -5 })
    $bFwd.Add_Click({ Move-PlayerBy 5 })
    $bStart.Add_Click({
        $p = $script:Player; if (-not $p -or -not $p.Moment -or $p.Path -ne $script:MoInfo.Path) { return }
        try { $pos = [double]$p.Wmp.controls.currentPosition } catch { return }
        Set-MomentEdge -Moment $p.Moment -Edge 'start' -At $pos
    })
    $bEnd.Add_Click({
        $p = $script:Player; if (-not $p -or -not $p.Moment -or $p.Path -ne $script:MoInfo.Path) { return }
        try { $pos = [double]$p.Wmp.controls.currentPosition } catch { return }
        Set-MomentEdge -Moment $p.Moment -Edge 'end' -At $pos
    })
    $bOpen.Add_Click({
        $p = $script:Player; if (-not $p) { return }
        try { $p.Wmp.controls.pause() } catch { }
        Open-WithDefaultApp $p.Path
    })
    $f.Add_KeyDown({
        param($sender, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Space) { $e.Handled = $true; $e.SuppressKeyPress = $true; Switch-PlayerPause }
        elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Left) { $e.Handled = $true; Move-PlayerBy -5 }
        elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Right) { $e.Handled = $true; Move-PlayerBy 5 }
    })
    $timer.Add_Tick({ Step-Player })
    $f.Add_FormClosed({
        $p = $script:Player
        $script:Player = $null
        if ($p) {
            try { $p.Timer.Stop(); $p.Timer.Dispose() } catch { }
            try { $p.Wmp.close() } catch { }
        }
    })

    $f.Show($form)
    $p.Wmp = $ax.Wmp
    if ($null -eq $p.Wmp) { throw 'Windows Media Player could not be loaded.' }
    $p.Wmp.uiMode = 'full'
    $p.Wmp.stretchToFit = $true
    $p.Wmp.enableContextMenu = $false
    $p.Wmp.settings.autoStart = $false
    return $p
}

function Step-Player {
    <#  The player's timer: jumps to the start once the file is open, and
        stops (or loops) at the end of the stretch.  #>
    $p = $script:Player
    if (-not $p -or $p.Form.IsDisposed) { return }
    try {
        $w = $p.Wmp
        if (-not $p.Seeked) {
            if ([int]$w.openState -eq 13) {          # MediaOpen
                $p.Seeked = $true
                if ($p.Start -gt 0) { $w.controls.currentPosition = $p.Start }
                $w.controls.play()
            }
        } elseif ($p.End -gt $p.Start -and [int]$w.playState -eq 3) {
            if ([double]$w.controls.currentPosition -ge $p.End) {
                if ($p.Loop.Checked) { $w.controls.currentPosition = $p.Start }
                else { $w.controls.pause() }
            }
        }
    } catch { }
    Update-PlayerLabel
}

function Switch-PlayerPause {
    $p = $script:Player; if (-not $p) { return }
    try {
        if ([int]$p.Wmp.playState -eq 3) { $p.Wmp.controls.pause() }
        else {
            # Pressing Play at the end of the stretch starts it again.
            if ($p.End -gt $p.Start -and [double]$p.Wmp.controls.currentPosition -ge $p.End - 0.3) {
                $p.Wmp.controls.currentPosition = $p.Start
            }
            $p.Wmp.controls.play()
        }
    } catch { }
    Update-PlayerLabel
}

function Move-PlayerBy {
    param([double]$By)
    $p = $script:Player; if (-not $p) { return }
    try { $p.Wmp.controls.currentPosition = [Math]::Max(0.0, [double]$p.Wmp.controls.currentPosition + $By) } catch { }
    Update-PlayerLabel
}

function Show-Player {
    <#  Plays $Path in the in-app player, from $Start to $End when given
        (0 and 0 = the whole file). $Moment ties it to a Best moments row, which
        turns on "Start here" / "End here". Returns $false if the player
        can't be used here, so the caller falls back to the default player.  #>
    param([string]$Path, [double]$Start = 0, [double]$End = 0, [string]$Title = '', $Moment = $null)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    if (-not (Initialize-PlayerType)) { return $false }
    try {
        if (-not $script:Player -or $script:Player.Form.IsDisposed) { $script:Player = New-PlayerWindow }
        $p = $script:Player
        $p.Path = $Path
        $p.Start = [Math]::Max(0.0, $Start)
        $p.End = $End
        $p.Moment = $Moment
        $p.Title = $(if ($Title) { $Title } else { [System.IO.Path]::GetFileName($Path) })
        $p.Seeked = $false
        $p.BtnStart.Visible = ($null -ne $Moment)
        $p.BtnEnd.Visible = ($null -ne $Moment)
        $p.Form.Text = ('{0} - Video Splitter player' -f [System.IO.Path]::GetFileName($Path))
        $p.Wmp.URL = $Path
        $p.Timer.Start()
        if (-not $p.Form.Visible) { $p.Form.Show($form) }
        if ($p.Form.WindowState -eq 'Minimized') { $p.Form.WindowState = 'Normal' }
        $p.Form.Activate()
        Update-PlayerLabel
        return $true
    } catch {
        $script:PlayerOk = $false
        try { if ($script:Player) { $script:Player.Form.Dispose() } } catch { }
        $script:Player = $null
        return $false
    }
}

function Clear-Previews {
    <#  Throwaway preview copies from earlier. One still open in a player is
        locked, and simply stays until next time.  #>
    Get-ChildItem -LiteralPath $script:WorkDir -Filter 'preview_*.mp4' -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

function Show-MomentPreview {
    <#  Plays the selected moment in the in-app player, straight from the
        video. Without one: the cut file if it has been made, otherwise a
        quick throwaway copy of that stretch, in the default player.  #>
    if (-not $script:MoInfo) { return }
    if ($moList.SelectedItems.Count -eq 0) { $moStatus.ForeColor = $Muted; $moStatus.Text = 'Click a moment in the list first.'; return }
    $rank = [int]$moList.SelectedItems[0].Tag
    $m = @($script:MoMoments | Where-Object { $_.Rank -eq $rank }) | Select-Object -First 1
    if (-not $m) { return }
    $moStatus.ForeColor = $Muted
    if (Show-Player -Path $script:MoInfo.Path -Start $m.ClipStart -End $m.ClipEnd -Title ('Moment {0}' -f $rank) -Moment $m) {
        $moStatus.Text = ('Playing moment {0}. "Start here" and "End here" in the player move its edges.' -f $rank)
        return
    }
    if ($m.SavedPath -and (Test-Path -LiteralPath $m.SavedPath)) { Open-WithDefaultApp $m.SavedPath; return }
    if ($script:MoPhase -ne 'idle') { return }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    New-Item -ItemType Directory -Force -Path $script:WorkDir | Out-Null
    Clear-Previews
    # A new name every time: an older preview may still be open (and locked)
    # in the player, and must never be shown in place of this one.
    $prev = Join-Path $script:WorkDir ('preview_moment{0:00}_{1}.mp4' -f $rank, [Guid]::NewGuid().ToString('N').Substring(0, 8))
    $argList = @('-hide_banner', '-nostdin', '-y', '-loglevel', 'error',
        '-ss', [string]::Format($inv, '{0:F3}', $m.ClipStart), '-i', $script:MoInfo.Path,
        '-t', [string]::Format($inv, '{0:F3}', ($m.ClipEnd - $m.ClipStart))) +
        (Get-StreamMaps -Info $script:MoInfo -Kind 'video') + @('-c', 'copy', $prev)
    $moStatus.Text = ('Making a preview of moment {0}...' -f $rank)
    $proc = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:Tools.FFmpeg
        $psi.Arguments = ConvertTo-ArgString $argList
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $until = [DateTime]::UtcNow.AddSeconds(30)
        while (-not $proc.HasExited -and [DateTime]::UtcNow -lt $until) {
            Start-Sleep -Milliseconds 100
            [System.Windows.Forms.Application]::DoEvents()
        }
        $ok = $proc.HasExited -and $proc.ExitCode -eq 0
        if (-not $proc.HasExited) { try { $proc.Kill(); $proc.WaitForExit(3000) | Out-Null } catch { } }
        if ($ok -and (Test-Path -LiteralPath $prev)) {
            Open-WithDefaultApp $prev
            $moStatus.Text = ('Previewing moment {0}.' -f $rank)
        } else {
            Remove-Item -LiteralPath $prev -Force -ErrorAction SilentlyContinue
            $moStatus.Text = "The preview couldn't be made."
        }
    } catch {
        Remove-Item -LiteralPath $prev -Force -ErrorAction SilentlyContinue
        $moStatus.Text = "The preview couldn't be made."
    } finally {
        if ($proc) { try { $proc.Dispose() } catch { } }
    }
}
$moList.Add_DoubleClick({ Show-MomentPreview })

foreach ($c in @($moDrop.Panel, $moDrop.Title, $moDrop.Sub, $moDrop.Keys)) {
    $c.Add_Click({ if ($script:MoPhase -eq 'idle' -and $script:Tools.Ready) { Select-MoSource } })
}
Add-DropHandlers -Drop $moDrop -Page $pgMo -CanDrop { ($script:MoPhase -eq 'idle') -and $script:Tools.Ready } -OnFiles {
    param($files)
    Set-MoSource $files[0]
}

# ===========================================================================
#  The one-click pipeline: download (optional) -> transcribe -> find and cut
#  the best moments, for one video or a whole list, with nobody watching.
#  Each tab's own code does the work; the pipeline only starts the next step
#  when the last one reports back, and writes problems to its log instead of
#  stopping at a message box.
# ===========================================================================

$script:Pipe = $null
$pipeTimer = New-Object System.Windows.Forms.Timer
$pipeTimer.Interval = 400

function Add-PipeLog {
    param([string]$Text)
    if (-not $script:Pipe -or -not $Text) { return }
    $name = ''
    if ($script:Pipe.Index -ge 0 -and $script:Pipe.Index -lt $script:Pipe.Files.Count) {
        $name = [System.IO.Path]::GetFileName($script:Pipe.Files[$script:Pipe.Index])
    }
    [void]$script:Pipe.Log.Add(('{0}  {1}: {2}' -f (Get-Date).ToString('HH:mm'), $name, $Text))
}

function Report-Problem {
    <#  A message box normally; during a pipeline run, a line in its log
        (nobody may be there to click OK).  #>
    param([string]$Message, [string]$Title = 'Video Splitter')
    if ($script:Pipe) {
        $short = @(($Message -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 2) -join ' '
        Add-PipeLog ('PROBLEM - ' + $short)
        $script:Pipe.Problems++
        return
    }
    Show-Problem $Message $Title
}

function Request-PipeStep {
    <#  Called by the tabs when a step ends. The pipeline acts on it a
        moment later, from its own timer, so no tab is mid-handler.  #>
    param([string]$Event)
    if (-not $script:Pipe) { return }
    $script:Pipe.Event = $Event
    $pipeTimer.Stop()
    $pipeTimer.Start()
}

function Set-PipeStatus {
    param([string]$Text)
    if (-not $script:Pipe) { return }
    $dlPipeStatus.Text = ('Video {0} of {1}: {2}' -f ($script:Pipe.Index + 1), $script:Pipe.Files.Count, $Text)
}

function Start-Pipeline {
    <#  -Unattended: started by a finished download, when nobody may be at
        the PC - so nothing here may stop and wait for a click.  #>
    param([string[]]$Files, [bool]$DoTr, [bool]$DoMo, [switch]$Unattended)
    $Files = @($Files | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($Files.Count -eq 0) { return }
    if ($script:Pipe) {
        # A run is already going (e.g. another download finished): queue it.
        $script:Pipe.Files = @($script:Pipe.Files) + $Files
        Add-PipeLog ('{0} more video{1} queued' -f $Files.Count, $(if ($Files.Count -eq 1) { '' } else { 's' }))
        return
    }
    if (-not $DoTr -and -not $DoMo) {
        Show-Problem 'Tick "Then transcribe it" and/or "Then find and cut the best moments" first.' 'Run'
        return
    }
    if ($script:TrBusy -or $script:MoPhase -ne 'idle') {
        $busyMsg = 'The Transcribe or Best moments tab is busy. Wait for it to finish, then try again.'
        if ($Unattended) { $dlPipeStatus.Text = 'Not started: ' + $busyMsg; return }
        Show-Problem $busyMsg 'Run'
        return
    }
    $note = ''
    if ($DoTr) {
        if ($Unattended) {
            # The Download button already fetched what transcribing needs. If
            # it still isn't there (the model was changed since), carry on
            # without transcribing rather than wait on a question.
            if (-not (Test-WhisperReady (Get-TrKey))) {
                $DoTr = $false
                $note = 'speech-to-text was not downloaded, so this run did not transcribe'
                if (-not $DoMo) { $dlPipeStatus.Text = 'Not started: ' + $note + '.'; return }
            }
        } else {
            # Downloads (if needed) happen now, while someone is here to say yes.
            $main.SelectedTab = $pgTr
            if (-not (Initialize-Whisper (Get-TrKey))) { return }
        }
    }
    $script:Pipe = [PSCustomObject]@{
        Files = $Files; Index = -1; DoTr = $DoTr; DoMo = $DoMo
        Log = (New-Object System.Collections.ArrayList); Problems = 0; Event = ''
        Stage = ''; StartedAt = [DateTime]::UtcNow; Model = (Get-TrKey)
    }
    if ($note) { [void]$script:Pipe.Log.Add(('{0}  {1}' -f (Get-Date).ToString('HH:mm'), $note)) }
    $dlPipeStop.Visible = $true
    $dlBatch.Enabled = $false
    Move-PipeNext
}

function Move-PipeNext {
    $p = $script:Pipe
    if (-not $p) { return }
    $p.Index++
    if ($p.Index -ge $p.Files.Count) { Complete-Pipeline; return }
    $v = $p.Files[$p.Index]
    $hasTranscript = $p.DoTr -and ($null -ne (Read-SavedTranscript $v -RequireOutputs))
    if ($p.DoTr -and -not $hasTranscript) {
        $p.Stage = 'tr'
        Set-PipeStatus 'transcribing'
        $main.SelectedTab = $pgTr
        $script:TrFiles = @()
        Set-TrSource @($v)
        if (@($script:TrFiles).Count -ne 1 -or -not (Start-TrRun $p.Model)) {
            Add-PipeLog 'could not start transcribing - skipped'
            $p.Problems++
            Move-PipeNext
        }
        return
    }
    if ($p.DoTr -and $hasTranscript) { Add-PipeLog 'already had a transcript' }
    Start-PipeMoments
}

function Start-PipeMoments {
    $p = $script:Pipe
    if (-not $p) { return }
    if (-not $p.DoMo) { Move-PipeNext; return }
    $v = $p.Files[$p.Index]
    $p.Stage = 'mo-find'
    Set-PipeStatus 'finding the best moments'
    $main.SelectedTab = $pgMo
    Set-MoSource $v
    if (-not $script:MoInfo -or $script:MoInfo.Path -ne (Get-Item -LiteralPath $v).FullName) {
        Add-PipeLog 'could not load it on the Best moments tab - skipped'
        $p.Problems++
        Move-PipeNext
        return
    }
    if (-not (Start-MoFind)) { Move-PipeNext }
}

$pipeTimer.Add_Tick({
    $pipeTimer.Stop()
    $p = $script:Pipe
    if (-not $p) { return }
    $ev = $p.Event
    $p.Event = ''
    try {
        switch ($ev) {
            'tr-done'     { if ($p.Stage -eq 'tr') { Start-PipeMoments } }
            'tr-failed'   { if ($p.Stage -eq 'tr') { Move-PipeNext } }
            'mo-found'    {
                if ($p.Stage -eq 'mo-find') {
                    $p.Stage = 'mo-cut'
                    Set-PipeStatus 'cutting the moments'
                    if (-not (Start-MoCut)) { Move-PipeNext }
                }
            }
            'mo-failed'   { if ($p.Stage -like 'mo-*') { Move-PipeNext } }
            'mo-cut-done' { if ($p.Stage -eq 'mo-cut') { Move-PipeNext } }
        }
    } catch {
        Add-PipeLog ('PROBLEM - ' + $_.Exception.Message)
        $p.Problems++
        Move-PipeNext
    }
})

function Complete-Pipeline {
    $p = $script:Pipe
    $script:Pipe = $null
    $pipeTimer.Stop()
    $dlPipeStop.Visible = $false
    $dlBatch.Enabled = $true
    $dlGo.Enabled = -not $script:Dl.Busy
    if (-not $p) { return }
    $elapsed = ([DateTime]::UtcNow - $p.StartedAt).TotalSeconds
    $head = ('Run finished: {0} video{1} in {2}' -f $p.Files.Count, $(if ($p.Files.Count -eq 1) { '' } else { 's' }), (Format-HMS $elapsed))
    if ($p.Problems -gt 0) { $head += (', {0} problem{1} - see below' -f $p.Problems, $(if ($p.Problems -eq 1) { '' } else { 's' })) }
    $dlPipeStatus.Text = $head + '.'
    $dlDoneHead.Text = $head
    $dlDoneHead.ForeColor = $(if ($p.Problems -gt 0) { $Bad } else { $Good })
    $dlDoneHead.Visible = $true
    $dlResult.Lines = @($p.Log)
    $dlResult.Visible = $true
    foreach ($c in @($dlOpen, $dlNextLbl, $dlToSplit, $dlToTr, $dlToMo)) { $c.Visible = $false }
    $main.SelectedTab = $pgDl
}

function Stop-Pipeline {
    <#  Stops the run: the step under way is cancelled, nothing more starts.  #>
    $p = $script:Pipe
    if (-not $p) { return }
    Add-PipeLog 'stopped by you'
    $script:Pipe = $null
    $pipeTimer.Stop()
    if ($script:TrBusy) { Stop-TrRun }
    if ($script:MoPhase -ne 'idle') { Stop-MoRun }
    $script:Pipe = $p
    $p.Index = $p.Files.Count
    Complete-Pipeline
}

$dlPipeStop.Add_Click({ Stop-Pipeline })

$dlBatch.Add_Click({
    if ($script:Pipe) { return }
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Choose the videos to run (transcribe and/or find the best moments)'
    $dlg.Filter = 'Video files|*.mp4;*.mov;*.m4v;*.mkv;*.avi;*.wmv;*.webm|All files|*.*'
    $dlg.Multiselect = $true
    $dlg.InitialDirectory = Get-StartFolder
    if ($dlg.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    if (-not $dlAutoTr.Checked -and -not $dlAutoMo.Checked) {
        # The two boxes above say what to do; with neither ticked, do both.
        $dlAutoTr.Checked = $true
        $dlAutoMo.Checked = $true
    }
    Save-LastFolder $dlg.FileNames[0]
    Start-Pipeline -Files $dlg.FileNames -DoTr $dlAutoTr.Checked -DoMo $dlAutoMo.Checked
})

# ===========================================================================
#  Tab 5: Vertical - behaviour
# ===========================================================================

$script:VtFiles = @()
$script:VtJob = $null
$script:VtOutDir = ''                  # '' = next to each video
$script:VtLastOut = @()
$vtTimer = New-Object System.Windows.Forms.Timer
$vtTimer.Interval = 400

function Get-VtStyle {
    foreach ($k in $vtRadios.Keys) { if ($vtRadios[$k].Checked) { return $k } }
    return 'crop'
}

function Update-VtControls {
    $busy = ($null -ne $script:VtJob)
    $one = (@($script:VtFiles).Count -eq 1)
    foreach ($r in $vtRadios.Values) { $r.Enabled = -not $busy }
    $vtPos.Enabled = (-not $busy) -and (Get-VtStyle) -eq 'crop'
    $vtPosLbl.ForeColor = $(if ($vtPos.Enabled) { $Muted } else { $LineStrong })
    $vtRange.Enabled = (-not $busy) -and $one
    if (-not $one) { $vtRange.Checked = $false }
    $vtStart.Enabled = $vtRange.Enabled -and $vtRange.Checked
    $vtEnd.Enabled = $vtStart.Enabled
    $vtQual.Enabled = -not $busy
    $vtOutBtn.Enabled = -not $busy
    $vtOutReset.Enabled = (-not $busy) -and [bool]$script:VtOutDir
    $vtGo.Enabled = (-not $busy) -and @($script:VtFiles).Count -gt 0 -and $script:Tools.Ready
    $vtStop.Visible = $busy
    $vtBar.Visible = $busy
    if ($busy) { $vtDrop.Panel.Cursor = [System.Windows.Forms.Cursors]::Default }
    else { $vtDrop.Panel.Cursor = [System.Windows.Forms.Cursors]::Hand }
}

function Set-VtSource {
    param([string[]]$Paths)
    $Paths = @($Paths | Where-Object { $_ })
    if ($Paths.Count -eq 0 -or -not $script:Tools.Ready -or $script:VtJob) { return }
    $infos = @()
    foreach ($p in $Paths) {
        try {
            $i = Get-VideoInfo -FFProbe $script:Tools.FFProbe -Path $p
        } catch {
            Show-Problem $_.Exception.Message "Can't use that file"
            return
        }
        if ($i.Width -le 0) { Show-Problem ("This has no picture to turn vertical:`r`n" + $i.Name) "Can't use that file"; return }
        $infos += $i
    }
    $script:VtFiles = @($infos | ForEach-Object { $_.Path })
    Save-LastFolder $infos[0].Path
    $total = 0.0
    foreach ($i in $infos) { $total += $i.Duration }
    if ($infos.Count -eq 1) {
        $vtDrop.Title.Text = $infos[0].Name
        $vtDrop.Sub.Text = Get-InfoLine $infos[0]
        $vtDrop.Keys.Text = ('Saved as {0}_vertical.mp4, 1080 x 1920.' -f (Get-OutputStem $infos[0].Stem))
        $script:SyncVt = $script:SharedStamp
    } else {
        $vtDrop.Title.Text = ('{0} videos' -f $infos.Count)
        $vtDrop.Sub.Text = ('{0} in total   -   {1} ... {2}' -f (Format-HMS $total), $infos[0].Name, $infos[$infos.Count - 1].Name)
        $vtDrop.Keys.Text = 'Each gets a _vertical.mp4 copy, 1080 x 1920.'
    }
    $vtDrop.Title.ForeColor = $Ink
    $vtDoneHead.Visible = $false
    $vtResult.Visible = $false
    $vtOpen.Visible = $false
    $vtPlay.Visible = $false
    $vtStatus.ForeColor = $Muted
    $vtStatus.Text = 'This one re-encodes the picture, so it takes a while: roughly real time for the standard quality.'
    Update-VtControls
}

function Select-VtSource {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Choose the video(s) to make vertical copies of'
    $dlg.Filter = 'Video files|*.mp4;*.mov;*.m4v;*.mkv;*.avi;*.wmv;*.webm|All files|*.*'
    $dlg.Multiselect = $true
    $dlg.InitialDirectory = Get-StartFolder
    if ($dlg.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) { Set-VtSource @($dlg.FileNames) }
}

function Complete-VtRun {
    $job = $script:VtJob
    $vtTimer.Stop()
    $script:VtJob = $null
    Update-VtControls
    if (-not $job) { return }
    $lines = @()
    $ok = @()
    foreach ($it in $job.Items) {
        if ($it.Ok) {
            $ok += $it.Out
            $lines += ('{0,-52}{1,8}{2,11}' -f (Format-FileFit ([System.IO.Path]::GetFileName($it.Out)) 51),
                (Format-HMS $it.Actual), (Format-Size $it.Bytes))
        } elseif ($it.Error) {
            $lines += ('{0,-52}FAILED - {1}' -f (Format-FileFit ([System.IO.Path]::GetFileName($it.Out)) 51), $it.Error)
        }
    }
    $script:VtLastOut = $ok
    $vtResult.Lines = $lines
    $vtResult.Visible = $true
    $vtDoneHead.Visible = $true
    $vtOpen.Visible = ($ok.Count -gt 0)
    $vtPlay.Visible = ($ok.Count -gt 0)
    $elapsed = ([DateTime]::UtcNow - $job.StartedAt).TotalSeconds
    if ($ok.Count -eq $job.Total) {
        $vtDoneHead.ForeColor = $Good
        $vtDoneHead.Text = ('Done. {0} vertical cop{1} made.' -f $ok.Count, $(if ($ok.Count -eq 1) { 'y' } else { 'ies' }))
        $vtStatus.ForeColor = $Muted
        $vtStatus.Text = ('Finished in {0}.' -f (Format-HMS $elapsed))
    } else {
        $vtDoneHead.ForeColor = $Bad
        $vtDoneHead.Text = ('{0} of {1} made - see the list.' -f $ok.Count, $job.Total)
        $vtStatus.ForeColor = $Bad
        $vtStatus.Text = 'Some did not come out.'
    }
}

$vtGo.Add_Click({
    if ($script:VtJob -or @($script:VtFiles).Count -eq 0) { return }
    $st = 0.0; $en = 0.0
    if ($vtRange.Checked -and @($script:VtFiles).Count -eq 1) {
        $a = ConvertFrom-TimeText $vtStart.Text
        $b = ConvertFrom-TimeText $vtEnd.Text
        if ($null -eq $a -or $null -eq $b -or $b -le $a) {
            Show-Problem 'Type a start and an end time, like 1:30 and 2:45, with the end after the start.' 'Only part of it'
            return
        }
        $st = $a; $en = $b
    }
    $quality = 'fast'
    if ($vtQual.SelectedIndex -eq 1) { $quality = 'best' }
    try {
        $job = New-VerticalJob -FFmpeg $script:Tools.FFmpeg -FFProbe $script:Tools.FFProbe -Inputs $script:VtFiles `
            -Style (Get-VtStyle) -Position ([double]$vtPos.SelectedIndex / 4.0) -Quality $quality `
            -OutDir $script:VtOutDir -Start $st -End $en -WorkDir $script:WorkDir
    } catch {
        Show-Problem $_.Exception.Message "Couldn't start"
        return
    }
    # About 1 MB a second of tall 1080p, as a generous guess.
    if (-not (Test-RoomOnDisk -NeedBytes ($job.TotalSeconds * 1MB) -Dir (Split-Path -Parent $job.Items[0].Out))) { return }
    $script:VtJob = $job
    $vtDoneHead.Visible = $false; $vtResult.Visible = $false; $vtOpen.Visible = $false; $vtPlay.Visible = $false
    $vtBar.Value = 0
    $vtStatus.ForeColor = $Muted
    $vtStatus.Text = 'Starting...'
    Update-VtControls
    try {
        if (-not (Start-NextVertical -Job $job)) { Complete-VtRun; return }
    } catch {
        Stop-VerticalJob -Job $job
        $script:VtJob = $null
        Update-VtControls
        Show-Problem $_.Exception.Message "Couldn't start"
        return
    }
    $vtTimer.Start()
})

$vtTimer.Add_Tick({
    try {
        $job = $script:VtJob
        if (-not $job) { $vtTimer.Stop(); return }
        $p = Read-VerticalProgress -Job $job
        $vtBar.Value = [int][Math]::Min(1000, [Math]::Max(0, $p.Percent * 10))
        $vtStatus.Text = ('Video {0} of {1}          {2:N0}%          {3}' -f $p.Number, $job.Total, $p.Percent, (Format-Approx $p.Eta))
        if (-not $p.Running) {
            Complete-Vertical -Job $job
            if (-not (Start-NextVertical -Job $job)) { Complete-VtRun }
        }
    } catch {
        if ($script:VtJob) { Stop-VerticalJob -Job $script:VtJob }
        $vtTimer.Stop()
        $script:VtJob = $null
        Update-VtControls
        $vtStatus.ForeColor = $Bad
        $vtStatus.Text = 'Stopped before it could finish.'
        Show-Problem $_.Exception.Message 'Vertical'
    }
})

$vtStop.Add_Click({
    $job = $script:VtJob
    if (-not $job) { return }
    $vtTimer.Stop()
    Stop-VerticalJob -Job $job
    $script:VtJob = $null
    $made = @($job.Items | Where-Object { $_.Ok }).Count
    Update-VtControls
    $vtStatus.ForeColor = $Muted
    $vtStatus.Text = 'Cancelled. The half-made copy was removed.'
    if ($made -gt 0) {
        $vtStatus.Text = ('Cancelled. The {0} finished cop{1} were kept.' -f $made, $(if ($made -eq 1) { 'y' } else { 'ies' }))
        $script:VtLastOut = @($job.Items | Where-Object { $_.Ok } | ForEach-Object { $_.Out })
        $vtOpen.Visible = $true
        $vtPlay.Visible = $true
    }
})

$vtOutBtn.Add_Click({
    $start = $script:VtOutDir
    if (-not $start -and @($script:VtFiles).Count -gt 0) { $start = Split-Path -Parent $script:VtFiles[0] }
    $picked = Select-Folder -Title 'Choose where to save the vertical copies' -StartIn (Get-StartFolder $start)
    if (-not $picked) { return }
    $script:VtOutDir = $picked
    $vtOut.Text = $picked
    $vtOut.ForeColor = $Ink
    Update-VtControls
})
$vtOutReset.Add_Click({
    $script:VtOutDir = ''
    $vtOut.Text = 'Next to each video'
    $vtOut.ForeColor = $Muted
    Update-VtControls
})
$vtOpen.Add_Click({ if (@($script:VtLastOut).Count -gt 0) { Open-InExplorer $script:VtLastOut[0] } })
$vtPlay.Add_Click({
    $f = @($script:VtLastOut | Where-Object { Test-Path -LiteralPath $_ })
    if ($f.Count -eq 0) { return }
    $pick = $f[0]
    if ($f.Count -gt 1) {
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = 'Choose a vertical copy to play'
        $dlg.Filter = 'MP4|*.mp4|All files|*.*'
        $dlg.InitialDirectory = Split-Path -Parent $f[0]
        if ($dlg.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $pick = $dlg.FileName
    }
    if (-not (Show-Player -Path $pick)) { Open-WithDefaultApp $pick }
})
foreach ($r in $vtRadios.Values) { $r.Add_CheckedChanged({ Update-VtControls }) }
$vtRange.Add_CheckedChanged({ Update-VtControls })
foreach ($c in @($vtDrop.Panel, $vtDrop.Title, $vtDrop.Sub, $vtDrop.Keys)) {
    $c.Add_Click({ if (-not $script:VtJob -and $script:Tools.Ready) { Select-VtSource } })
}
Add-DropHandlers -Drop $vtDrop -Page $pgVt -CanDrop { (-not $script:VtJob) -and $script:Tools.Ready } -OnFiles {
    param($files)
    Set-VtSource $files
}

# ===========================================================================
#  Remembering settings between sessions (%APPDATA%\VideoSplitter)
# ===========================================================================

function Get-SettingsPath { return (Join-Path (Get-VsDataDir) 'settings.json') }

function Save-Settings {
    try {
        $d = New-Object 'System.Collections.Generic.Dictionary[string,object]'
        $d['dlDir'] = $dlDir.Text
        $d['dlExtras'] = $dlExtras.Checked
        $d['dlAutoTr'] = $dlAutoTr.Checked
        $d['dlAutoMo'] = $dlAutoMo.Checked
        $d['lastFolder'] = [string]$script:LastFolder
        $d['splitSave'] = $saveAs.SelectedIndex
        $d['splitPieces'] = [int]$spin.Value
        $d['trModel'] = Get-TrKey
        $d['trGpu'] = $trGpu.Checked
        $d['trVad'] = $trVad.Checked
        $d['vtStyle'] = Get-VtStyle
        $d['vtPos'] = $vtPos.SelectedIndex
        $d['vtQuality'] = $vtQual.SelectedIndex
        $d['moCount'] = [int]$moCount.Value
        $d['moBefore'] = [int]$moBefore.Value
        $d['moAfter'] = [int]$moAfter.Value
        $d['moSave'] = $moSaveAs.SelectedIndex
        $d['moSkipMenus'] = $moSkipMenus.Checked
        $d['moSnap'] = $moSnap.Checked
        $w = New-Object 'System.Collections.Generic.Dictionary[string,object]'
        foreach ($g in $moGroups.Keys) { $w[$g] = [int]$moW[$g].Value }
        $d['weights'] = $w
        Write-JsonData (Get-SettingsPath) $d
    } catch { }
}

function Restore-Settings {
    $path = Get-SettingsPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $d = $null
    try { $d = Read-JsonFile $path } catch { return }
    if (-not ($d -is [System.Collections.IDictionary])) { return }
    $set = {
        param([string]$Key, [scriptblock]$Apply)
        if ($d.ContainsKey($Key) -and $null -ne $d[$Key]) { try { & $Apply $d[$Key] } catch { } }
    }
    & $set 'dlDir' { param($v) if (Test-Path -LiteralPath $v) { $dlDir.Text = $v; $script:YtDir = $v } }
    & $set 'dlExtras' { param($v) $dlExtras.Checked = [bool]$v }
    & $set 'dlAutoTr' { param($v) $dlAutoTr.Checked = [bool]$v }
    & $set 'dlAutoMo' { param($v) $dlAutoMo.Checked = [bool]$v }
    & $set 'lastFolder' { param($v) if ($v -and (Test-Path -LiteralPath $v)) { $script:LastFolder = $v } }
    & $set 'splitSave' { param($v) $saveAs.SelectedIndex = [Math]::Max(0, [Math]::Min(2, [int]$v)) }
    & $set 'splitPieces' { param($v) $spin.Value = [decimal][Math]::Max(2, [Math]::Min(99, [int]$v)) }
    & $set 'trModel' { param($v) if ($trRadios.Contains([string]$v)) { $trRadios[[string]$v].Checked = $true } }
    & $set 'trGpu' { param($v) $trGpu.Checked = [bool]$v }
    & $set 'trVad' { param($v) $trVad.Checked = [bool]$v }
    & $set 'vtStyle' { param($v) if ($vtRadios.Contains([string]$v)) { $vtRadios[[string]$v].Checked = $true } }
    & $set 'vtPos' { param($v) $vtPos.SelectedIndex = [Math]::Max(0, [Math]::Min(4, [int]$v)) }
    & $set 'vtQuality' { param($v) $vtQual.SelectedIndex = [Math]::Max(0, [Math]::Min(1, [int]$v)) }
    & $set 'moCount' { param($v) $moCount.Value = [decimal][Math]::Max(1, [Math]::Min(100, [int]$v)) }
    & $set 'moBefore' { param($v) $moBefore.Value = [decimal][Math]::Max(0, [Math]::Min(600, [int]$v)) }
    & $set 'moAfter' { param($v) $moAfter.Value = [decimal][Math]::Max(0, [Math]::Min(600, [int]$v)) }
    & $set 'moSave' { param($v) $moSaveAs.SelectedIndex = [Math]::Max(0, [Math]::Min(2, [int]$v)) }
    & $set 'moSkipMenus' { param($v) $moSkipMenus.Checked = [bool]$v }
    & $set 'moSnap' { param($v) $moSnap.Checked = [bool]$v }
    & $set 'weights' {
        param($v)
        foreach ($g in $moGroups.Keys) {
            if ($v.ContainsKey($g)) { $moW[$g].Value = [decimal][Math]::Max(0, [Math]::Min(100, [int]$v[$g])) }
        }
    }
}

# --- Split tab: play a finished piece or clip -----------------------------

$playOut = New-SmallButton 'Play...' 0 0 112 30
$playOut.Visible = $false
$pgSplit.Controls.Add($playOut)
$playOut.Add_Click({
    if (-not $script:OutDir -or -not (Test-Path -LiteralPath $script:OutDir)) { return }
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Choose a piece or clip to play'
    $dlg.Filter = 'Video and audio|*.mp4;*.m4a;*.mp3;*.aac;*.opus;*.ogg;*.wav;*.mka;*.flac|All files|*.*'
    $dlg.InitialDirectory = $script:OutDir
    if ($dlg.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    if (-not (Show-Player -Path $dlg.FileName)) { Open-WithDefaultApp $dlg.FileName }
})
$openFolder.Add_VisibleChanged({ $playOut.Visible = $openFolder.Visible })
$openFolder.Add_LocationChanged({
    $s = Get-Scale
    $playOut.SetBounds($openFolder.Left - $openFolder.Width - [int](8 * $s), $openFolder.Top, $openFolder.Width, $openFolder.Height)
})

# --- switching main tabs --------------------------------------------------

function Set-ToggleLook {
    <#  Selected: soft accent fill, accent text. Others: plain.  #>
    param($Button, [bool]$On, $Plain)
    if ($On) {
        $Button.BackColor = $AccentSoft
        $Button.ForeColor = $Accent
        $Button.FlatAppearance.MouseOverBackColor = $AccentSoft
        $Button.FlatAppearance.BorderColor = $AccentSoft
    } else {
        $Button.BackColor = $Plain
        $Button.ForeColor = $Muted
        $Button.FlatAppearance.MouseOverBackColor = $Hover
        $Button.FlatAppearance.BorderColor = $LineStrong
    }
    $Button.Invalidate()
}

function Set-NavState {
    foreach ($b in $navButtons) { Set-ToggleLook $b ([int]$b.Tag -eq $main.SelectedIndex) $Card }
}

function Set-SegState {
    Set-ToggleLook $segEven ($tabs.SelectedIndex -eq 0) $Card
    Set-ToggleLook $segClips ($tabs.SelectedIndex -eq 1) $Card
}

foreach ($b in $navButtons) {
    $b.Add_Click({ param($sender, $e) $main.SelectedIndex = [int]$sender.Tag })
}
$segEven.Add_Click({ if ($tabs.Enabled -and $script:Phase -ne 'running') { $tabs.SelectedIndex = 0 } })
$segClips.Add_Click({ if ($tabs.Enabled -and $script:Phase -ne 'running') { $tabs.SelectedIndex = 1 } })
$tabs.Add_SelectedIndexChanged({ Set-SegState })
$main.Add_SelectedIndexChanged({ Set-NavState })

$main.Add_SelectedIndexChanged({
    try {
        $page = $main.SelectedTab
        if ($page -eq $pgDl) { Set-DownloadLayout; Use-ClipboardLink }
        elseif ($page -eq $pgSplit) { Set-SplitLayout; Set-ClipsLayout }
        elseif ($page -eq $pgTr) { Set-TranscribeLayout; Update-TrChoices }
        elseif ($page -eq $pgMo) { Set-MomentsLayout }
        elseif ($page -eq $pgVt) { Set-VerticalLayout; Update-VtControls }
        Sync-TabVideo
    } catch {
        Show-Problem $_.Exception.Message
    }
})

# Dropping a file anywhere else on the window goes to the tab on show.
$form.Add_DragEnter({
    param($sender, $e)
    if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    }
})
$form.Add_DragDrop({
    param($sender, $e)
    $files = @($e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop))
    if ($files.Count -eq 0) { return }
    $page = $main.SelectedTab
    if ($page -eq $pgTr) { if (-not $script:TrBusy) { Set-TrSource $files } }
    elseif ($page -eq $pgMo) { if ($script:MoPhase -eq 'idle') { Set-MoSource $files[0] } }
    elseif ($page -eq $pgVt) { if (-not $script:VtJob) { Set-VtSource $files } }
    else {
        if (Test-CanBrowse) {
            if ($page -ne $pgSplit) {
                # Switching tabs loads the shared video into Split.
                Set-SharedVideo ([string]$files[0])
                $main.SelectedTab = $pgSplit
            } else {
                Set-Source $files[0]
            }
        }
    }
})

function Get-BusyWork {
    <#  What is still running, in words, for the close prompt.  #>
    $busy = @()
    if ($script:Phase -eq 'running') { $busy += 'splitting' }
    if ($script:Dl.Busy) { $busy += 'downloading' }
    if ($script:TrBusy) { $busy += 'transcribing' }
    if ($script:MoPhase -eq 'analysing') { $busy += 'finding moments' }
    if ($script:MoPhase -eq 'cutting') { $busy += 'cutting moments' }
    if ($script:VtJob) { $busy += 'making vertical copies' }
    return $busy
}

$form.Add_FormClosing({
    param($sender, $e)
    $busy = @(Get-BusyWork)
    if ($script:Pipe) { $busy += 'running the batch' }
    if ($busy.Count -gt 0) {
        $answer = [System.Windows.Forms.MessageBox]::Show($form,
            ('Still {0}. Close anyway and throw away what is half-done?' -f ($busy -join ' and ')),
            'Still working', [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) {
            $e.Cancel = $true
            return
        }
        $script:Closing = $true
        $script:Pipe = $null
        foreach ($t in @($timer, $dlTimer, $trTimer, $moTimer, $pipeTimer, $vtTimer)) { try { $t.Stop() } catch { } }
        if ($script:Phase -eq 'running') {
            $script:Phase = 'idle'
            if ($script:ClipJob) { Stop-ClipJob -Job $script:ClipJob -CleanUp; $script:ClipJob = $null }
            if ($script:Job) { Stop-SplitJob -Job $script:Job -CleanUp; $script:Job = $null }
        }
        if ($script:Dl.Job) { try { Stop-YtDlp -Job $script:Dl.Job } catch { }; $script:Dl.Job = $null }
        $script:TrStopAsked = $true
        if ($script:TrJob) { try { Stop-TranscribeJob -Job $script:TrJob } catch { }; $script:TrJob = $null }
        if ($script:MoSignalJob) { try { $script:MoSignalJob.Cancel() } catch { }; $script:MoSignalJob = $null }
        if ($script:MoClipJob) { Stop-MoRun }
        if ($script:VtJob) { try { Stop-VerticalJob -Job $script:VtJob } catch { }; $script:VtJob = $null }
    } elseif (-not $script:Finishing) {
        $script:Closing = $true
        $script:Pipe = $null
        if ($script:Job) { Remove-SplitJob -Job $script:Job; $script:Job = $null }
        if ($script:ClipJob) { Remove-ClipJob -Job $script:ClipJob; $script:ClipJob = $null }
    }
})


# --- first-run setup ------------------------------------------------------

$setupBtn.Add_Click({
    $setupBtn.Enabled = $false
    $setupBar.Value = 0
    $setupBar.Visible = $true
    $setupStatus.ForeColor = $Muted

    try {
        $script:Tools = Install-FFmpeg -AppRoot $AppRoot -OnProgress {
            param($pct, $text)
            $setupBar.Value = [int][Math]::Min(1000, [Math]::Max(0, $pct * 10))
            $setupStatus.Text = $text
            [System.Windows.Forms.Application]::DoEvents()
        }
    } catch {
        $setupStatus.ForeColor = $Bad
        $setupStatus.Text = 'Download failed.'
        $setupBar.Visible = $false
        $setupBtn.Enabled = $true
        Show-Problem $_.Exception.Message 'Setup'
        return
    }

    if ($script:Tools.Ready) {
        $setup.Visible = $false
        if ($OpenFile) { Set-Source $OpenFile }
    } else {
        $setupStatus.ForeColor = $Bad
        $setupStatus.Text = 'Still not working - please try again.'
        $setupBar.Visible = $false
        $setupBtn.Enabled = $true
    }
})

$form.Add_Shown({
  try {
    # Never let the layout shrink below its designed height. On a laptop with
    # scaling at 125-150% the window is taller than the screen; without this
    # the stretchy parts - the clip list, the moments list - got squeezed to
    # almost nothing. With it, the window scrolls instead.
    try {
        $scale = Get-Scale
        $form.AutoScrollMinSize = New-Object System.Drawing.Size(0, [int]($DesignH * $scale))
    } catch { }

    # On a scaled display the window may now be taller than the screen.
    try {
        $area = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
        $w = [Math]::Min($form.Width, $area.Width)
        # Room to spare? Use some of it - the extra goes to the lists.
        $wanted = [Math]::Min($form.Height + 120, $area.Height - 40)
        $h = [Math]::Min([Math]::Max($form.Height, $wanted), $area.Height)
        if ($w -ne $form.Width -or $h -ne $form.Height) {
            $form.Size = New-Object System.Drawing.Size($w, $h)
            $form.Location = New-Object System.Drawing.Point(
                ($area.X + [Math]::Max(0, [int](($area.Width - $w) / 2))),
                ($area.Y + [Math]::Max(0, [int](($area.Height - $h) / 2))))
        }
    } catch { }

    $form.Activate()
    Set-HeaderLayout
    Restore-Settings
    Set-DownloadLayout
    Set-SplitLayout
    Set-ClipsLayout
    Set-TranscribeLayout
    Set-MomentsLayout
    Set-VerticalLayout
    Update-VtControls
    Set-NavState
    Set-SegState
    Update-GoText
    Update-TrChoices
    Update-MoSignals

    if (-not $script:Tools.Ready) {
        $setup.Visible = $true
        $setup.BringToFront()
    } elseif ($OpenFile) {
        # A file dragged onto the .bat opens in the Split tab.
        $main.SelectedTab = $pgSplit
        Set-Source $OpenFile
    } else {
        Use-ClipboardLink
    }
  } catch {
    Show-Problem $_.Exception.Message
  }
})

function Apply-UiScale {
    <#  Sizes the window and the few hand-placed groups (header, setup
        screen, the Even pieces tab) for the screen's DPI. Everything else
        is placed by the Set-*Layout functions, which scale as they go.  #>
    $s = Get-Scale
    $form.ClientSize = New-Object System.Drawing.Size([int]($DesignW * $s), [int]($DesignH * $s))
    $form.MinimumSize = New-Object System.Drawing.Size([int](640 * $s), [int](560 * $s))
    Set-HeaderLayout
    $top = $header.Height
    $cw = $form.ClientSize.Width
    $ch = $form.ClientSize.Height
    $main.SetBounds(0, $top, $cw, $ch - $top)
    if ($s -ne 1.0) {
        $sf = New-Object System.Drawing.SizeF([single]$s, [single]$s)
        foreach ($c in @($setup.Controls)) { $c.Scale($sf) }
        foreach ($c in @($tabEven.Controls)) { $c.Scale($sf) }
    }
    $setup.SetBounds(0, $top, $cw, $ch - $top)
}
Apply-UiScale

$form.Add_FormClosed({ Save-Settings; try { Clear-Previews } catch { } })

[void]$form.ShowDialog()

foreach ($t in @($timer, $dlTimer, $trTimer, $moTimer, $pipeTimer, $vtTimer)) { try { $t.Dispose() } catch { } }
try { if ($script:Job) { Remove-SplitJob -Job $script:Job } } catch { }
try { if ($script:ClipJob) { Remove-ClipJob -Job $script:ClipJob } } catch { }
$form.Dispose()

} catch {
    # Nothing else can report this - the console is hidden - so say it here.
    $detail = $_.Exception.Message
    if ($_.InvocationInfo -and $_.InvocationInfo.PositionMessage) {
        $detail = $detail + "`r`n`r`n" + $_.InvocationInfo.PositionMessage.Trim()
    }
    [System.Windows.Forms.MessageBox]::Show(
        ("Video Splitter couldn't start.`r`n`r`n" + $detail),
        'Video Splitter', [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
}
