// ============================================================================
//  Ui.cs - a few custom-drawn controls that give the window a modern look:
//  rounded buttons, a slim progress bar, a dashed drop zone, and tab
//  controls without the old-style tab strip (the app draws its own).
//  Compiled by VideoSplitter.ps1 at start-up. If that ever fails the app
//  falls back to the standard Windows controls and still works.
//  Kept to C# 5 for the compiler built into Windows.
// ============================================================================

using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class VsUi
{
    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();

    public static GraphicsPath Round(RectangleF r, float radius)
    {
        GraphicsPath p = new GraphicsPath();
        float d = Math.Min(radius * 2, Math.Min(r.Width, r.Height));
        if (d < 1) { p.AddRectangle(r); return p; }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    public static Color Mix(Color a, Color b, double t)
    {
        return Color.FromArgb(
            (int)(a.R + (b.R - a.R) * t),
            (int)(a.G + (b.G - a.G) * t),
            (int)(a.B + (b.B - a.B) * t));
    }

    public static Color BackOf(Control c)
    {
        Control p = c.Parent;
        while (p != null && p.BackColor.A < 255) p = p.Parent;
        return p != null ? p.BackColor : SystemColors.Control;
    }
}

// A flat button with rounded corners. Colours come from BackColor,
// ForeColor and FlatAppearance (BorderSize, BorderColor, MouseOverBackColor),
// so code that styles a normal flat button styles this one the same way.
public class VsButton : Button
{
    private bool hover, down;
    public int Radius = 8;

    public VsButton()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        Cursor = Cursors.Hand;
    }

    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = false; down = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { down = true; Invalidate(); base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { down = false; Invalidate(); base.OnMouseUp(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        Color outside = VsUi.BackOf(this);
        g.Clear(outside);
        g.SmoothingMode = SmoothingMode.AntiAlias;

        Color back = BackColor.A == 0 ? outside : BackColor;
        Color fore = ForeColor;
        Color hoverBack = FlatAppearance.MouseOverBackColor;
        if (!Enabled)
        {
            back = VsUi.Mix(back, outside, 0.45);
            fore = VsUi.Mix(fore, back, 0.55);
        }
        else if (down)
        {
            back = VsUi.Mix(hoverBack.IsEmpty ? back : hoverBack, Color.Black, 0.08);
        }
        else if (hover)
        {
            back = hoverBack.IsEmpty ? VsUi.Mix(back, Color.Black, 0.05) : hoverBack;
        }

        RectangleF r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        float rad = Radius * DpiOf(g) / 96f;
        using (GraphicsPath p = VsUi.Round(r, rad))
        {
            using (SolidBrush b = new SolidBrush(back)) g.FillPath(b, p);
            if (FlatAppearance.BorderSize > 0 && !FlatAppearance.BorderColor.IsEmpty)
            {
                Color bc = Enabled ? FlatAppearance.BorderColor : VsUi.Mix(FlatAppearance.BorderColor, outside, 0.5);
                using (Pen pen = new Pen(bc, 1f)) g.DrawPath(pen, p);
            }
        }
        TextFormatFlags f = TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter |
                            TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis;
        Rectangle tr = ClientRectangle;
        tr.Inflate(-4, 0);
        TextRenderer.DrawText(g, Text, Font, tr, fore, f);
    }

    private static float DpiOf(Graphics g) { return g.DpiY > 0 ? g.DpiY : 96f; }
}

// A slim, rounded progress bar. Same members the code uses on the standard
// one: Minimum, Maximum, Value and Style (Continuous / Marquee).
public class VsBar : Control
{
    private int min = 0, max = 100, val = 0, phase = 0;
    private ProgressBarStyle style = ProgressBarStyle.Continuous;
    private Timer timer;
    public Color TrackColor = Color.FromArgb(229, 231, 235);

    public VsBar()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        ForeColor = Color.FromArgb(79, 70, 229);
        timer = new Timer();
        timer.Interval = 30;
        timer.Tick += delegate (object s, EventArgs e) { phase = (phase + 2) % 200; Invalidate(); };
    }

    public int Minimum { get { return min; } set { min = value; Invalidate(); } }
    public int Maximum { get { return max; } set { max = value; Invalidate(); } }
    public int Value
    {
        get { return val; }
        set { int v = Math.Max(min, Math.Min(max, value)); if (v != val) { val = v; Invalidate(); } }
    }
    public ProgressBarStyle Style
    {
        get { return style; }
        set { style = value; UpdateTimer(); Invalidate(); }
    }

    private void UpdateTimer()
    {
        bool run = style == ProgressBarStyle.Marquee && Visible;
        if (run && !timer.Enabled) timer.Start();
        if (!run && timer.Enabled) timer.Stop();
    }

    protected override void OnVisibleChanged(EventArgs e) { UpdateTimer(); base.OnVisibleChanged(e); }

    protected override void Dispose(bool disposing)
    {
        if (disposing && timer != null) { timer.Stop(); timer.Dispose(); timer = null; }
        base.Dispose(disposing);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.Clear(VsUi.BackOf(this));
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float h = Math.Min(Height - 1f, Math.Max(4f, Height * 0.6f));
        RectangleF track = new RectangleF(0.5f, (Height - h) / 2f, Width - 1.5f, h);
        using (GraphicsPath p = VsUi.Round(track, h / 2f))
        using (SolidBrush b = new SolidBrush(TrackColor)) g.FillPath(b, p);

        RectangleF fill;
        if (style == ProgressBarStyle.Marquee)
        {
            float w = track.Width * 0.28f;
            float x = track.X - w + (track.Width + w) * (phase / 200f);
            fill = RectangleF.Intersect(new RectangleF(x, track.Y, w, h), track);
        }
        else
        {
            double t = max > min ? (val - min) / (double)(max - min) : 0;
            fill = new RectangleF(track.X, track.Y, (float)(track.Width * t), h);
        }
        if (fill.Width >= 1)
        {
            if (fill.Width < h) fill.Width = Math.Min(track.Width, h);
            using (GraphicsPath p = VsUi.Round(fill, h / 2f))
            using (SolidBrush b = new SolidBrush(ForeColor)) g.FillPath(b, p);
        }
    }
}

// The "drag a file here" box: rounded, with a dashed outline.
public class VsDropPanel : Panel
{
    public Color BorderColor = Color.FromArgb(165, 180, 252);

    public VsDropPanel()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.Clear(VsUi.BackOf(this));
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float scale = g.DpiY > 0 ? g.DpiY / 96f : 1f;
        RectangleF r = new RectangleF(1f, 1f, Width - 2.5f, Height - 2.5f);
        using (GraphicsPath p = VsUi.Round(r, 10f * scale))
        {
            using (SolidBrush b = new SolidBrush(BackColor)) g.FillPath(b, p);
            using (Pen pen = new Pen(BorderColor, 1.5f * scale))
            {
                pen.DashStyle = DashStyle.Dash;
                g.DrawPath(pen, p);
            }
        }
    }

    protected override void OnBackColorChanged(EventArgs e) { Invalidate(true); base.OnBackColorChanged(e); }
}

// A rounded white card drawn behind a group of controls.
public class VsCard : Panel
{
    public Color BorderColor = Color.FromArgb(229, 231, 235);

    public VsCard()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.Clear(VsUi.BackOf(this));
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float scale = g.DpiY > 0 ? g.DpiY / 96f : 1f;
        RectangleF r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        using (GraphicsPath p = VsUi.Round(r, 10f * scale))
        {
            using (SolidBrush b = new SolidBrush(BackColor)) g.FillPath(b, p);
            using (Pen pen = new Pen(BorderColor, 1f)) g.DrawPath(pen, p);
        }
    }
}

// A tab control with no tab strip and no border: the pages fill it
// completely, and the app switches them from its own buttons.
public class VsTabs : TabControl
{
    protected override void WndProc(ref Message m)
    {
        // TCM_ADJUSTRECT: report the whole control as the page area.
        if (m.Msg == 0x1328 && !DesignMode) { m.Result = (IntPtr)1; return; }
        base.WndProc(ref m);
    }
}
