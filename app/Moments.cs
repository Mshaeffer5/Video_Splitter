// ============================================================================
//  Moments.cs - the number crunching behind the "Best moments" tab.
//  Compiled by Moments.ps1 with Add-Type on first use. Kept to C# 5 so the
//  compiler built into Windows (.NET Framework 4.x) accepts it.
//
//  VsSignalJob   reads the video's sound (decoded by ffmpeg to 8 kHz mono)
//                and the chat replay on a background thread, so the window
//                never freezes. The window polls Percent / Status / State.
//  VsScore       small array helpers: smoothing, local baselines, robust
//                z-scores, and picking + merging the moments.
// ============================================================================

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

public class VsMoment
{
    public double Start;      // the moment itself, before padding (seconds)
    public double End;
    public double Peak;       // where the score is highest
    public double Score;      // combined score at the peak
    public int PeakBin;
    public int FirstBin;
    public int LastBin;
}

public class VsSignalJob
{
    public const int Rate = 8000;          // samples per second fed by ffmpeg
    public double BinSec = 0.5;
    public int Bins;

    // Sound, one value per bin
    public double[] LoudDb;                // average loudness, dB
    public double[] Centroid;              // spectral centroid, Hz ("brightness")
    public double[] Flux;                  // spectral flux (how fast the sound changes)
    public double[] LaughMod;              // 4-7 Hz energy rhythm, a laughter heuristic
    public bool HasAudio;

    // The picture, sampled at every keyframe (a few seconds apart)
    public bool HasVideo;
    public double[] DeathMask;             // 1 while the screen is grey (dead)
    public double[] StaticMask;            // 1 on menus, lobby, loading screens
    public double[] DeathOnsets = new double[0];   // seconds where a death starts
    public int VideoSamples;

    // Chat replay, messages per bin
    public double[] ChatMsgs;
    public double[] ChatLaugh;
    public double[] ChatHype;
    public double[] ChatClip;
    public bool HasChat;
    public int ChatTotal;

    // 0 idle, 1 running, 2 done, 3 failed, 4 cancelled
    private volatile int state;
    private volatile string status = "";
    private volatile int permille;
    private volatile bool cancel;
    public string Error = "";

    private Process proc;
    private Thread worker;
    private string ffmpegPath, ffmpegArgs, chatPath, workDir, statsName;
    private bool expectAudio;
    private double duration, chatShift;

    public int State { get { return state; } }
    public string Status { get { return status; } }
    public double Percent { get { return permille / 10.0; } }

    // ffmpeg's arguments come ready-quoted from PowerShell. It writes the
    // sound to stdout (when expectSound) and, when stats is not "", the
    // picture statistics to that file name inside work (its working folder).
    // Pass "" for no ffmpeg run or no chat.
    public void Start(string ffmpeg, string args, bool expectSound, string work, string stats,
                      double durationSec, string chat, double chatShiftSec)
    {
        ffmpegPath = ffmpeg;
        ffmpegArgs = args;
        expectAudio = expectSound;
        workDir = work;
        statsName = stats;
        duration = Math.Max(1.0, durationSec);
        chatPath = chat;
        chatShift = chatShiftSec;
        Bins = (int)Math.Ceiling(duration / BinSec) + 1;
        state = 1;
        status = "Starting...";
        worker = new Thread(Run);
        worker.IsBackground = true;
        worker.Start();
    }

    public void Cancel()
    {
        cancel = true;
        try { if (proc != null && !proc.HasExited) proc.Kill(); } catch { }
        try { if (worker != null) worker.Join(5000); } catch { }
        if (state == 1) state = 4;
    }

    private void Run()
    {
        try
        {
            if (!string.IsNullOrEmpty(ffmpegArgs)) ReadAudio();
            if (cancel) { state = 4; return; }
            if (!string.IsNullOrEmpty(statsName)) ReadVideoStats();
            if (cancel) { state = 4; return; }
            if (!string.IsNullOrEmpty(chatPath) && File.Exists(chatPath)) ReadChat();
            if (cancel) { state = 4; return; }
            permille = 1000;
            status = "Done.";
            state = 2;
        }
        catch (Exception ex)
        {
            if (cancel) { state = 4; return; }
            Error = ex.Message;
            state = 3;
        }
    }

    // ------------------------------------------------------------------ sound

    private void ReadAudio()
    {
        status = "Listening to the soundtrack and scanning the picture...";
        LoudDb = new double[Bins];
        Centroid = new double[Bins];
        Flux = new double[Bins];
        LaughMod = new double[Bins];

        int binSamples = (int)(Rate * BinSec);          // 4000
        const int envHop = 160;                         // 20 ms
        const int fftN = 256;
        const int fftHop = 500;                         // 8 spectra per bin
        long expected = (long)(duration * Rate);

        // 20 ms energy envelope (dB) for the laughter rhythm
        List<float> env = new List<float>((int)(duration * 50) + 64);
        double envAcc = 0; int envCount = 0;

        double binSq = 0; int binCount = 0; int bin = 0;
        double cenAcc = 0, cenW = 0, fluxAcc = 0; int fluxN = 0;

        double[] ring = new double[fftN]; int ringPos = 0; int sinceFft = 0; long total = 0;
        double[] win = new double[fftN];
        for (int i = 0; i < fftN; i++) win[i] = 0.5 - 0.5 * Math.Cos(2 * Math.PI * i / (fftN - 1));
        double[] re = new double[fftN], im = new double[fftN];
        double[] mag = new double[fftN / 2], prev = new double[fftN / 2];
        bool havePrev = false;

        ProcessStartInfo psi = new ProcessStartInfo(ffmpegPath, ffmpegArgs);
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = true;
        if (!string.IsNullOrEmpty(workDir)) psi.WorkingDirectory = workDir;
        proc = Process.Start(psi);
        System.Threading.Tasks.Task<string> errTask = proc.StandardError.ReadToEndAsync();
        Stream s = proc.StandardOutput.BaseStream;

        byte[] buf = new byte[1 << 16];
        int carry = -1;                                 // odd byte left over
        int read;
        while ((read = s.Read(buf, 0, buf.Length)) > 0)
        {
            if (cancel) return;
            int i = 0;
            while (i < read)
            {
                int v;
                if (carry >= 0) { v = (short)(carry | (buf[i] << 8)); carry = -1; i += 1; }
                else if (i + 1 < read) { v = (short)(buf[i] | (buf[i + 1] << 8)); i += 2; }
                else { carry = buf[i]; i += 1; continue; }

                double x = v / 32768.0;
                double sq = x * x;
                total++;

                envAcc += sq; envCount++;
                if (envCount == envHop)
                {
                    env.Add((float)(10.0 * Math.Log10(envAcc / envHop + 1e-10)));
                    envAcc = 0; envCount = 0;
                }

                ring[ringPos] = x; ringPos = (ringPos + 1) % fftN;
                sinceFft++;
                if (sinceFft >= fftHop && total >= fftN)
                {
                    sinceFft = 0;
                    double e = 0;
                    for (int k = 0; k < fftN; k++)
                    {
                        double y = ring[(ringPos + k) % fftN] * win[k];
                        re[k] = y; im[k] = 0; e += y * y;
                    }
                    Fft(re, im);
                    double sum = 0, wsum = 0;
                    for (int k = 1; k < fftN / 2; k++)
                    {
                        double m = Math.Sqrt(re[k] * re[k] + im[k] * im[k]);
                        mag[k] = m; sum += m; wsum += m * (k * (double)Rate / fftN);
                    }
                    if (sum > 1e-9)
                    {
                        double c = wsum / sum;
                        cenAcc += c * e; cenW += e;
                        if (havePrev)
                        {
                            double f = 0;
                            for (int k = 1; k < fftN / 2; k++)
                            {
                                double d = mag[k] / sum - prev[k];
                                if (d > 0) f += d;
                            }
                            fluxAcc += f; fluxN++;
                        }
                        for (int k = 1; k < fftN / 2; k++) prev[k] = mag[k] / sum;
                        havePrev = true;
                    }
                }

                binSq += sq; binCount++;
                if (binCount == binSamples)
                {
                    CloseBin(bin, binSq, binCount, cenAcc, cenW, fluxAcc, fluxN);
                    bin++; binSq = 0; binCount = 0; cenAcc = 0; cenW = 0; fluxAcc = 0; fluxN = 0;
                    if ((bin & 63) == 0 && expected > 0)
                        permille = (int)Math.Min(880, 880.0 * total / expected);
                }
            }
        }
        if (binCount > 0) CloseBin(bin, binSq, binCount, cenAcc, cenW, fluxAcc, fluxN);
        try { proc.WaitForExit(10000); } catch { }
        if (cancel) return;
        if (!expectAudio) return;
        if (total < Rate)
        {
            string err = "";
            try { if (errTask.Wait(3000)) err = errTask.Result.Trim(); } catch { }
            throw new Exception("Couldn't read the soundtrack. " + err);
        }
        // ffmpeg gave up part way (a damaged stretch of the file): the rest
        // would be scored as silence and quietly never picked, so say so.
        int exit = 0;
        try { if (proc.HasExited) exit = proc.ExitCode; } catch { }
        if (exit != 0 && expected > 0 && total < expected * 0.97)
        {
            string err = "";
            try { if (errTask.Wait(3000)) err = errTask.Result.Trim(); } catch { }
            if (err.Length > 300) err = err.Substring(0, 300);
            throw new Exception(string.Format(
                "The soundtrack could only be read up to {0:0} of {1:0} minutes - the file may be damaged there. {2}",
                total / (double)Rate / 60.0, duration / 60.0, err));
        }
        HasAudio = true;

        status = "Looking for laughter in the sound...";
        ComputeLaughRhythm(env);
        permille = 900;
    }

    // ------------------------------------------------------------------ picture

    // Reads ffmpeg's signalstats for each keyframe: SATAVG (how colourful)
    // and YDIF (how much changed since the previous sample).
    private void ReadVideoStats()
    {
        string path = Path.Combine(workDir, statsName);
        if (!File.Exists(path)) return;
        status = "Looking for menu screens...";
        List<double> t = new List<double>(), sat = new List<double>(), dif = new List<double>();
        double curT = -1, curS = -1, curD = -1;
        System.Globalization.CultureInfo inv = System.Globalization.CultureInfo.InvariantCulture;
        foreach (string line in File.ReadLines(path))
        {
            if (cancel) return;
            int k = line.IndexOf("pts_time:", StringComparison.Ordinal);
            if (k >= 0)
            {
                if (curT >= 0 && curS >= 0 && curD >= 0) { t.Add(curT); sat.Add(curS); dif.Add(curD); }
                curS = -1; curD = -1;
                string v = line.Substring(k + 9).Trim().Split(' ')[0];
                if (!double.TryParse(v, System.Globalization.NumberStyles.Float, inv, out curT)) curT = -1;
                continue;
            }
            int e = line.IndexOf('=');
            if (e < 0) continue;
            string key = line.Substring(0, e);
            double val;
            if (!double.TryParse(line.Substring(e + 1), System.Globalization.NumberStyles.Float, inv, out val)) continue;
            if (key.EndsWith(".SATAVG", StringComparison.Ordinal)) curS = val;
            else if (key.EndsWith(".YDIF", StringComparison.Ordinal)) curD = val;
        }
        if (curT >= 0 && curS >= 0 && curD >= 0) { t.Add(curT); sat.Add(curS); dif.Add(curD); }
        try { File.Delete(path); } catch { }
        VideoSamples = t.Count;
        if (t.Count < 3) return;
        if (dif.Count > 1) dif[0] = dif[1];          // the first sample has nothing to compare with

        DeathMask = new double[Bins];
        StaticMask = new double[Bins];
        int n = t.Count;

        // A death screen: the picture loses most of its colour (League greys
        // the screen) compared with the few minutes around it, for two
        // samples in a row or more. Not scored - only kept so a grey screen
        // is never mistaken for a menu below.
        List<double> onsets = new List<double>();
        bool[] grey = new bool[n];
        for (int i = 0; i < n; i++)
        {
            int a = i, b = i;
            while (a > 0 && t[i] - t[a - 1] <= 300) a--;
            while (b < n - 1 && t[b + 1] - t[i] <= 300) b++;
            List<double> w = new List<double>();
            for (int j = a; j <= b; j++) w.Add(sat[j]);
            w.Sort();
            double med = w[w.Count / 2];
            grey[i] = med > 4 && sat[i] < 0.6 * med;
        }
        for (int i = 0; i < n; i++)
        {
            if (!grey[i]) continue;
            int j = i;
            while (j + 1 < n && grey[j + 1]) j++;
            if (j > i)
            {
                // It went grey somewhere between the last colourful sample and this one.
                double start = i > 0 ? (t[i - 1] + t[i]) / 2.0 : t[i];
                double end = j + 1 < n ? (t[j] + t[j + 1]) / 2.0 : t[j];
                onsets.Add(start);
                VsScore.FillMax(DeathMask, start, end, 1.0, BinSec);
            }
            i = j;
        }
        DeathOnsets = onsets.ToArray();

        // A menu, lobby or loading screen: hardly anything changes between
        // samples for 24 s or more (gameplay changes all the time).
        double[] ds = dif.ToArray();
        Array.Sort(ds);
        double medDif = ds[ds.Length / 2];
        double limit = Math.Max(0.5, 0.25 * medDif);
        for (int i = 0; i < n; i++)
        {
            if (dif[i] >= limit) continue;
            int j = i;
            while (j + 1 < n && dif[j + 1] < limit) j++;
            double start = i > 0 ? t[i - 1] : t[i];
            if (t[j] - start >= 24)
            {
                for (int k = i; k <= j; k++)
                {
                    double s0 = k > 0 ? t[k - 1] : t[k];
                    if (VsScore.MaxIn(DeathMask, (int)(s0 / BinSec), (int)(t[k] / BinSec)) < 0.5)
                        VsScore.FillMax(StaticMask, s0, t[k], 1.0, BinSec);
                }
            }
            i = j;
        }
        HasVideo = true;
        permille = 920;
    }

    private void CloseBin(int bin, double sq, int n, double cenAcc, double cenW, double fluxAcc, int fluxN)
    {
        if (bin >= Bins) return;
        LoudDb[bin] = 10.0 * Math.Log10(sq / Math.Max(1, n) + 1e-10);
        Centroid[bin] = cenW > 1e-12 ? cenAcc / cenW : 0;
        Flux[bin] = fluxN > 0 ? fluxAcc / fluxN : 0;
    }

    // How much of the loudness envelope's wobble sits at 4-7 Hz - the rate of
    // "ha-ha-ha" - over a 2 s window. A heuristic, not a laughter detector.
    private void ComputeLaughRhythm(List<float> env)
    {
        const double envRate = 50.0;
        const int w = 100;                              // 2 s
        double[] freqs = new double[23];                // 1.0 .. 12.0 Hz
        for (int f = 0; f < freqs.Length; f++) freqs[f] = 1.0 + 0.5 * f;
        double[,] cs = new double[freqs.Length, w], sn = new double[freqs.Length, w];
        for (int f = 0; f < freqs.Length; f++)
            for (int n = 0; n < w; n++)
            {
                cs[f, n] = Math.Cos(2 * Math.PI * freqs[f] * n / envRate);
                sn[f, n] = Math.Sin(2 * Math.PI * freqs[f] * n / envRate);
            }
        double[] x = new double[w];
        int perBin = (int)(envRate * BinSec);           // 25
        for (int b = 0; b < Bins; b++)
        {
            if (cancel) return;
            int centre = b * perBin + perBin / 2;
            int a = centre - w / 2;
            if (a < 0 || a + w > env.Count) { LaughMod[b] = 0; continue; }
            double mean = 0;
            for (int n = 0; n < w; n++) { x[n] = env[a + n]; mean += x[n]; }
            mean /= w;
            double var = 0;
            for (int n = 0; n < w; n++) { x[n] -= mean; var += x[n] * x[n]; }
            double sd = Math.Sqrt(var / w);
            if (sd < 0.5 || mean < -60) { LaughMod[b] = 0; continue; }
            double band = 0, all = 0;
            for (int f = 0; f < freqs.Length; f++)
            {
                double r = 0, q = 0;
                for (int n = 0; n < w; n++) { r += x[n] * cs[f, n]; q += x[n] * sn[f, n]; }
                double p = r * r + q * q;
                all += p;
                if (freqs[f] >= 4.0 && freqs[f] <= 7.0) band += p;
            }
            double ratio = all > 1e-12 ? band / all : 0;
            // Steady sound can't be laughing; a lively envelope counts fully.
            LaughMod[b] = ratio * Math.Min(1.0, sd / 6.0);
        }
    }

    private static void Fft(double[] re, double[] im)
    {
        int n = re.Length;
        for (int i = 1, j = 0; i < n; i++)
        {
            int bit = n >> 1;
            for (; (j & bit) != 0; bit >>= 1) j ^= bit;
            j ^= bit;
            if (i < j) { double t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
        }
        for (int len = 2; len <= n; len <<= 1)
        {
            double ang = -2 * Math.PI / len;
            double wr = Math.Cos(ang), wi = Math.Sin(ang);
            for (int i = 0; i < n; i += len)
            {
                double cr = 1, ci = 0;
                for (int k = 0; k < len / 2; k++)
                {
                    int a = i + k, b = i + k + len / 2;
                    double tr = re[b] * cr - im[b] * ci, ti = re[b] * ci + im[b] * cr;
                    re[b] = re[a] - tr; im[b] = im[a] - ti;
                    re[a] += tr; im[a] += ti;
                    double ncr = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = ncr;
                }
            }
        }
    }

    // ------------------------------------------------------------------- chat

    // The same patterns Export-StreamSummary uses for its chat tallies.
    private static readonly Regex OffsetRx = new Regex(@"""videoOffsetTimeMsec""\s*:\s*""?(-?\d+)");
    private static readonly Regex TextRx = new Regex(@"""text""\s*:\s*""((?:[^""\\]|\\.)*)""");
    private static readonly Regex EmojiRx = new Regex(@"""shortcuts""\s*:\s*\[\s*""([^""]*)""");
    private static readonly Regex LaughRx = new Regex(
        @"(?i)(?<![a-z])(lol+|lmf?ao+|rofl|kekw?|omegalul|lulw?|icant|i cant|" +
        @"ha(?:ha)+h?|a?ha(?:ha)+|xd+|dead|crying|face.with.tears.of.joy|:joy:|rolling.on.the.floor.laughing|" +
        @":skull:|skull)(?![a-z])");
    private static readonly Regex HypeRx = new Regex(
        @"(?i)(?<![a-z])(pog\w*|w+|lets+ go+|let.s go+|gg+|clutch|insane|" +
        @"holy|omg|no way|wtf|what+|goated|cracked|nutty|fire|!!+)(?![a-z])");
    private static readonly Regex ClipRx = new Regex(@"(?i)(?<![a-z])(clip(?: ?it| that)?|clipped)(?![a-z])");

    private void ReadChat()
    {
        status = "Reading the chat replay...";
        ChatMsgs = new double[Bins]; ChatLaugh = new double[Bins];
        ChatHype = new double[Bins]; ChatClip = new double[Bins];
        long size = 1, done = 0;
        try { size = Math.Max(1, new FileInfo(chatPath).Length); } catch { }
        int lines = 0;
        foreach (string line in File.ReadLines(chatPath, Encoding.UTF8))
        {
            if (cancel) return;
            lines++;
            done += line.Length + 1;
            if ((lines & 1023) == 0)
            {
                permille = 920 + (int)Math.Min(79, 79.0 * done / size);
                status = string.Format("Reading the chat replay...   {0:N0} messages", ChatTotal);
            }
            if (line.IndexOf("liveChatTextMessageRenderer", StringComparison.Ordinal) < 0 &&
                line.IndexOf("liveChatPaidMessageRenderer", StringComparison.Ordinal) < 0) continue;
            Match om = OffsetRx.Match(line);
            if (!om.Success) continue;
            double ms;
            if (!double.TryParse(om.Groups[1].Value, System.Globalization.NumberStyles.Float,
                    System.Globalization.CultureInfo.InvariantCulture, out ms)) continue;
            if (ms < 0) continue;
            // People type a few seconds after the moment happens.
            double t = ms / 1000.0 - chatShift;
            if (t < 0) t = 0;
            int b = (int)(t / BinSec);
            if (b >= Bins) continue;

            StringBuilder words = new StringBuilder();
            foreach (Match m in TextRx.Matches(line)) { words.Append(' '); words.Append(m.Groups[1].Value); }
            foreach (Match m in EmojiRx.Matches(line)) { words.Append(' '); words.Append(m.Groups[1].Value); }
            string w = words.ToString();

            ChatTotal++;
            ChatMsgs[b] += 1;
            if (LaughRx.IsMatch(w)) ChatLaugh[b] += 1;
            if (HypeRx.IsMatch(w)) ChatHype[b] += 1;
            if (ClipRx.IsMatch(w)) ChatClip[b] += 1;
        }
        HasChat = ChatTotal > 0;
    }
}

public static class VsScore
{
    // Centred moving average over +/- radius bins.
    public static double[] Smooth(double[] x, int radius)
    {
        int n = x.Length;
        double[] o = new double[n];
        if (n == 0) return o;
        double[] pre = new double[n + 1];
        for (int i = 0; i < n; i++) pre[i + 1] = pre[i] + x[i];
        for (int i = 0; i < n; i++)
        {
            int a = Math.Max(0, i - radius), b = Math.Min(n - 1, i + radius);
            o[i] = (pre[b + 1] - pre[a]) / (b - a + 1);
        }
        return o;
    }

    // x minus its rolling median over +/- radius bins: "louder than the
    // last few minutes", rather than loud in absolute terms. The median is
    // taken every 'step' bins and held in between, which is plenty for a
    // baseline measured over minutes.
    public static double[] RelativeToLocal(double[] x, int radius)
    {
        int n = x.Length;
        double[] o = new double[n];
        if (n == 0) return o;
        int step = Math.Max(1, radius / 20);
        List<double> w = new List<double>(2 * radius + 2);
        double med = 0;
        for (int i = 0; i < n; i++)
        {
            if (i % step == 0)
            {
                int a = Math.Max(0, i - radius), b = Math.Min(n - 1, i + radius);
                w.Clear();
                for (int k = a; k <= b; k += Math.Max(1, step / 2)) w.Add(x[k]);
                w.Sort();
                med = w[w.Count / 2];
            }
            o[i] = x[i] - med;
        }
        return o;
    }

    // (x - median) / (1.4826 * MAD), falling back to the standard deviation
    // for sparse signals that are mostly zero.
    public static double[] RobustZ(double[] x)
    {
        int n = x.Length;
        double[] o = new double[n];
        if (n == 0) return o;
        double[] s = (double[])x.Clone();
        Array.Sort(s);
        double med = s[n / 2];
        double[] d = new double[n];
        for (int i = 0; i < n; i++) d[i] = Math.Abs(x[i] - med);
        Array.Sort(d);
        double scale = 1.4826 * d[n / 2];
        if (scale < 1e-9)
        {
            double mean = 0; for (int i = 0; i < n; i++) mean += x[i]; mean /= n;
            double v = 0; for (int i = 0; i < n; i++) v += (x[i] - mean) * (x[i] - mean);
            scale = Math.Sqrt(v / n);
            if (scale < 1e-9) return o;
        }
        for (int i = 0; i < n; i++) o[i] = (x[i] - med) / scale;
        return o;
    }

    // acc += weight * clamp(z, 0, 6)
    public static void AddScaled(double[] acc, double[] z, double weight)
    {
        int n = Math.Min(acc.Length, z.Length);
        for (int i = 0; i < n; i++)
        {
            double v = z[i];
            if (v < 0) v = 0; else if (v > 6) v = 6;
            acc[i] += weight * v;
        }
    }

    // Scales x down where words are being said: laughing has no words in
    // the transcript, fast talking ("yep, yep, yep") does. Below lo words a
    // second x is kept, above hi it is multiplied by floor, linear between.
    public static double[] WordGate(double[] x, double[] wordsPerSec, double lo, double hi, double floor)
    {
        double[] o = new double[x.Length];
        for (int i = 0; i < x.Length; i++)
        {
            double w = i < wordsPerSec.Length ? wordsPerSec[i] : 0;
            double f = 1.0;
            if (w >= hi) f = floor;
            else if (w > lo) f = 1.0 - (1.0 - floor) * (w - lo) / (hi - lo);
            o[i] = x[i] * f;
        }
        return o;
    }

    // score *= factor wherever mask is set.
    public static void ApplyMask(double[] score, double[] mask, double factor)
    {
        if (mask == null) return;
        int n = Math.Min(score.Length, mask.Length);
        for (int i = 0; i < n; i++) if (mask[i] > 0.5) score[i] *= factor;
    }

    public static void Scale(double[] x, double k)
    {
        for (int i = 0; i < x.Length; i++) x[i] *= k;
    }

    public static void Add(double[] acc, double[] x, double k)
    {
        int n = Math.Min(acc.Length, x.Length);
        for (int i = 0; i < n; i++) acc[i] += k * x[i];
    }

    // Adds 'value' to every bin from startSec to endSec.
    public static void FillAdd(double[] x, double startSec, double endSec, double value, double binSec)
    {
        int a = Math.Max(0, (int)Math.Floor(startSec / binSec));
        int b = Math.Min(x.Length - 1, (int)Math.Floor(Math.Max(startSec, endSec - 1e-6) / binSec));
        for (int i = a; i <= b; i++) x[i] += value;
    }

    // Raises every bin from startSec to endSec to at least 'value'.
    public static void FillMax(double[] x, double startSec, double endSec, double value, double binSec)
    {
        int a = Math.Max(0, (int)Math.Floor(startSec / binSec));
        int b = Math.Min(x.Length - 1, (int)Math.Floor(Math.Max(startSec, endSec - 1e-6) / binSec));
        for (int i = a; i <= b; i++) if (x[i] < value) x[i] = value;
    }

    public static double MaxIn(double[] x, int first, int last)
    {
        if (x == null || x.Length == 0) return 0;
        first = Math.Max(0, first); last = Math.Min(x.Length - 1, last);
        double m = double.NegativeInfinity;
        for (int i = first; i <= last; i++) if (x[i] > m) m = x[i];
        return double.IsNegativeInfinity(m) ? 0 : m;
    }

    public static double Median(double[] x)
    {
        if (x == null || x.Length == 0) return 0;
        double[] s = (double[])x.Clone();
        Array.Sort(s);
        return s[s.Length / 2];
    }

    // Picks up to 'count' moments from the combined score.
    //   - every local peak is a candidate, best first
    //   - a moment runs out from its peak while the score stays above half
    //     way between the typical level and the peak (at most 'reach' s
    //     each side, at least 1.5 s)
    //   - a candidate within 'mergeGap' seconds of a moment already chosen
    //     IS that moment: they merge into one longer one. The caller passes
    //     max(15, before + after) so padded clips can never overlap either.
    //   - stops once 'count' separate moments are chosen
    public static VsMoment[] Pick(double[] score, double binSec, int count, double mergeGap, double reach, double maxLen)
    {
        int n = score.Length;
        List<VsMoment> chosen = new List<VsMoment>();
        if (n < 3 || count < 1) return chosen.ToArray();
        double baseline = Median(score);

        List<int> peaks = new List<int>();
        for (int i = 1; i < n - 1; i++)
            if (score[i] > baseline && score[i] >= score[i - 1] && score[i] > score[i + 1]) peaks.Add(i);
        peaks.Sort(delegate (int a, int b) { return score[b].CompareTo(score[a]); });

        int maxReach = Math.Max(1, (int)(reach / binSec));
        int minReach = Math.Max(1, (int)(1.5 / binSec));
        foreach (int p in peaks)
        {
            double thr = baseline + 0.5 * (score[p] - baseline);
            int a = p, b = p;
            while (a > 0 && p - a < maxReach && score[a - 1] >= thr) a--;
            while (b < n - 1 && b - p < maxReach && score[b + 1] >= thr) b++;
            a = Math.Max(0, Math.Min(a, p - minReach));
            b = Math.Min(n - 1, Math.Max(b, p + minReach));

            double s0 = a * binSec, e0 = (b + 1) * binSec;

            // Every chosen moment this candidate is "the same moment" as.
            List<VsMoment> near = new List<VsMoment>();
            double us = s0, ue = e0;
            foreach (VsMoment c in chosen)
            {
                double gap = Math.Max(s0 - c.End, c.Start - e0);
                if (gap < mergeGap) { near.Add(c); us = Math.Min(us, c.Start); ue = Math.Max(ue, c.End); }
            }
            if (near.Count > 0)
            {
                // Growing a moment past maxLen would turn a busy stretch into
                // one endless clip; such a candidate is simply dropped.
                if (ue - us > maxLen) continue;
                VsMoment keep = near[0];
                foreach (VsMoment c in near)
                {
                    if (c.Score > keep.Score) keep = c;
                }
                foreach (VsMoment c in near)
                {
                    keep.FirstBin = Math.Min(keep.FirstBin, c.FirstBin);
                    keep.LastBin = Math.Max(keep.LastBin, c.LastBin);
                    if (c != keep) chosen.Remove(c);
                }
                keep.Start = us; keep.End = ue;
                keep.FirstBin = Math.Min(keep.FirstBin, a); keep.LastBin = Math.Max(keep.LastBin, b);
                continue;
            }
            if (chosen.Count >= count) break;
            VsMoment m = new VsMoment();
            m.Start = s0; m.End = e0; m.FirstBin = a; m.LastBin = b;
            m.Peak = (p + 0.5) * binSec; m.PeakBin = p; m.Score = score[p];
            chosen.Add(m);
        }
        chosen.Sort(delegate (VsMoment x, VsMoment y) { return y.Score.CompareTo(x.Score); });
        return chosen.ToArray();
    }
}
