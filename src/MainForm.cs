using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace IviMux
{
    static class Theme
    {
        public static readonly Color Bg = Color.FromArgb(18, 20, 24);
        public static readonly Color Surface = Color.FromArgb(27, 30, 37);
        public static readonly Color SurfaceHot = Color.FromArgb(30, 40, 60);
        public static readonly Color Border = Color.FromArgb(60, 66, 80);
        public static readonly Color Accent = Color.FromArgb(84, 144, 255);
        public static readonly Color Text = Color.FromArgb(236, 239, 245);
        public static readonly Color TextDim = Color.FromArgb(142, 149, 163);
        public static readonly Color Ok = Color.FromArgb(70, 200, 120);
        public static readonly Color Bad = Color.FromArgb(240, 86, 86);
        public static readonly Color Track = Color.FromArgb(38, 42, 52);
    }

    sealed class LogItem
    {
        public bool Ok;
        public string Text;
        public string Path;
        public override string ToString() { return Text; }
    }

    sealed class MainForm : Form
    {
        static readonly string[] AudioExt = { ".wav", ".wave", ".bwf", ".rf64", ".w64", ".aif", ".aiff", ".aifc", ".flac" };

        readonly DropZone drop;
        readonly ThinProgress bar;
        readonly Label status;
        readonly ListBox log;
        readonly string[] startupArgs;

        readonly object gate = new object();
        readonly Queue<string> queue = new Queue<string>();
        Thread worker;
        AudioConverter converter;
        int total, finished, okCount;
        volatile bool closing;

        // Auto-close after a fully successful batch (short pause so "Готово" is visible).
        const int AutoCloseDelayMs = 1200;
        readonly System.Windows.Forms.Timer autoClose = new System.Windows.Forms.Timer();

        public MainForm(string[] args)
        {
            startupArgs = args ?? new string[0];

            Text = "IVI MUX";
            BackColor = Theme.Bg;
            ForeColor = Theme.Text;
            Font = new Font("Segoe UI", 9.75f);
            StartPosition = FormStartPosition.CenterScreen;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            AllowDrop = true;

            drop = new DropZone();
            drop.AllowDrop = true;
            drop.Click += (s, e) => PickFiles();

            status = new Label();
            status.ForeColor = Theme.TextDim;
            status.AutoEllipsis = true;
            status.TextAlign = ContentAlignment.MiddleLeft;
            status.Text = "MP4 сохраняется рядом с исходным файлом.";

            bar = new ThinProgress();

            log = new ListBox();
            log.BorderStyle = BorderStyle.None;
            log.BackColor = Theme.Surface;
            log.ForeColor = Theme.Text;
            log.IntegralHeight = false;
            log.DrawMode = DrawMode.OwnerDrawFixed;
            log.ItemHeight = Px(24);
            log.DrawItem += DrawLogItem;
            log.DoubleClick += (s, e) => RevealSelected();

            Controls.Add(drop);
            Controls.Add(status);
            Controls.Add(bar);
            Controls.Add(log);

            foreach (Control c in new Control[] { this, drop })
            {
                c.DragEnter += OnDragEnter;
                c.DragOver += OnDragEnter;
                c.DragLeave += (s, e) => drop.Hot = false;
                c.DragDrop += OnDragDrop;
            }

            autoClose.Interval = AutoCloseDelayMs;
            autoClose.Tick += (s, e) => { autoClose.Stop(); Close(); };

            ClientSize = new Size(Px(520), Px(460));
            MinimumSize = new Size(Px(400), Px(380));
        }

        int Px(int v) { return (int)Math.Round(v * DeviceDpi / 96.0); }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try
            {
                int on = 1;
                if (DwmSetWindowAttribute(Handle, 20, ref on, 4) != 0) DwmSetWindowAttribute(Handle, 19, ref on, 4);
            }
            catch { }
        }

        protected override void OnLayout(LayoutEventArgs e)
        {
            base.OnLayout(e);
            if (drop == null) return;
            int pad = Px(16), w = ClientSize.Width - pad * 2, h = ClientSize.Height;
            int logH = Px(130), barH = Px(4), statusH = Px(24);
            log.Bounds = new Rectangle(pad, h - pad - logH, w, logH);
            bar.Bounds = new Rectangle(pad, log.Top - Px(12) - barH, w, barH);
            status.Bounds = new Rectangle(pad, bar.Top - Px(6) - statusH, w, statusH);
            drop.Bounds = new Rectangle(pad, pad, w, Math.Max(Px(80), status.Top - Px(10) - pad));
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            if (startupArgs.Length > 0) Enqueue(startupArgs);
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            Thread w;
            lock (gate) w = worker;
            if (w != null && !closing)
            {
                DialogResult answer = MessageBox.Show(this, "Идёт конвертация. Прервать и выйти?", "IVI MUX",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                if (answer != DialogResult.Yes) { e.Cancel = true; return; }
                closing = true;
                lock (gate) queue.Clear();
                AudioConverter c = converter;
                if (c != null) c.Cancel();
                w.Join(5000);
            }
            closing = true;
            base.OnFormClosing(e);
        }

        // ---------- input ----------

        void OnDragEnter(object sender, DragEventArgs e)
        {
            bool files = e.Data.GetDataPresent(DataFormats.FileDrop);
            e.Effect = files ? DragDropEffects.Copy : DragDropEffects.None;
            drop.Hot = files;
        }

        void OnDragDrop(object sender, DragEventArgs e)
        {
            drop.Hot = false;
            string[] paths = e.Data.GetData(DataFormats.FileDrop) as string[];
            if (paths != null) BeginInvoke(new Action(() => Enqueue(paths)));
        }

        void PickFiles()
        {
            using (OpenFileDialog dlg = new OpenFileDialog())
            {
                dlg.Title = "Выберите аудиофайлы";
                dlg.Multiselect = true;
                dlg.Filter = "Аудио (*.wav;*.bwf;*.rf64;*.w64;*.aif;*.aiff;*.flac)|*.wav;*.wave;*.bwf;*.rf64;*.w64;*.aif;*.aiff;*.aifc;*.flac|Все файлы (*.*)|*.*";
                if (dlg.ShowDialog(this) == DialogResult.OK) Enqueue(dlg.FileNames);
            }
        }

        static bool IsAudio(string path)
        {
            string ext = Path.GetExtension(path).ToLowerInvariant();
            return Array.IndexOf(AudioExt, ext) >= 0;
        }

        void Enqueue(IEnumerable<string> paths)
        {
            List<string> accepted = new List<string>();
            foreach (string p in paths)
            {
                if (Directory.Exists(p))
                {
                    try
                    {
                        foreach (string f in Directory.GetFiles(p))
                            if (IsAudio(f)) accepted.Add(f);
                    }
                    catch (Exception ex) { AddLog(false, Path.GetFileName(p) + ": " + ex.Message, null); }
                }
                else if (File.Exists(p))
                {
                    if (IsAudio(p)) accepted.Add(p);
                    else AddLog(false, Path.GetFileName(p) + ": не аудиофайл (нужен WAV)", null);
                }
            }
            if (accepted.Count == 0) return;
            autoClose.Stop();

            lock (gate)
            {
                foreach (string f in accepted) queue.Enqueue(f);
                total += accepted.Count;
                if (worker == null)
                {
                    worker = new Thread(Work);
                    worker.IsBackground = true;
                    worker.Start();
                }
            }
        }

        // ---------- worker ----------

        void Work()
        {
            try
            {
                if (converter == null)
                {
                    Ui(() => status.Text = "Подготовка FFmpeg…");
                    converter = new AudioConverter(FfmpegLocator.GetPath());
                }
            }
            catch (Exception ex)
            {
                lock (gate) { queue.Clear(); total = finished = okCount = 0; worker = null; }
                Ui(() => { AddLog(false, "FFmpeg: " + ex.Message, null); status.Text = "Не удалось запустить FFmpeg."; });
                return;
            }

            while (true)
            {
                string file;
                int index, count;
                lock (gate)
                {
                    if (queue.Count == 0 || closing)
                    {
                        int ok = okCount, all = total;
                        total = finished = okCount = 0;
                        worker = null;
                        if (!closing) Ui(() => Finish(ok, all));
                        return;
                    }
                    file = queue.Dequeue();
                    index = finished + 1;
                    count = total;
                }

                string name = Path.GetFileName(file);
                string prefix = count > 1 ? string.Format("{0} из {1}: ", index, count) : "";
                Ui(() => { status.ForeColor = Theme.Text; status.Text = prefix + name; bar.Value = 0; });

                int lastPct = -1;
                try
                {
                    ConvertResult r = converter.Convert(file, p =>
                    {
                        int pct = (int)(p * 100);
                        if (pct == lastPct) return;
                        lastPct = pct;
                        Ui(() => { bar.Value = p; status.Text = prefix + name + " — " + pct + "%"; });
                    });
                    lock (gate) okCount++;
                    string text = Path.GetFileName(r.OutputPath) + (r.Note != null ? " (" + r.Note + ")" : "");
                    Ui(() => AddLog(true, text, r.OutputPath));
                }
                catch (Exception ex)
                {
                    if (closing) return;
                    string msg = ex is ConvertException ? ex.Message : ex.GetType().Name + ": " + ex.Message;
                    Ui(() => AddLog(false, name + ": " + msg, null));
                }
                lock (gate) finished++;
            }
        }

        void Finish(int ok, int all)
        {
            bar.Value = all > 0 ? 1 : 0;
            if (ok == all)
            {
                status.ForeColor = Theme.Ok;
                status.Text = (all == 1 ? "Готово." : string.Format("Готово: {0} файлов.", all)) + " Окно закроется…";
                if (all > 0) autoClose.Start();
            }
            else
            {
                status.ForeColor = Theme.Bad;
                status.Text = string.Format("Готово {0} из {1}, есть ошибки (см. ниже).", ok, all);
            }
        }

        void Ui(Action a)
        {
            if (closing || IsDisposed || !IsHandleCreated) return;
            try { BeginInvoke(a); } catch (InvalidOperationException) { }
        }

        // ---------- log ----------

        void AddLog(bool ok, string text, string path)
        {
            LogItem item = new LogItem();
            item.Ok = ok; item.Text = text; item.Path = path;
            log.Items.Add(item);
            log.TopIndex = Math.Max(0, log.Items.Count - 1);
        }

        void RevealSelected()
        {
            LogItem item = log.SelectedItem as LogItem;
            if (item == null || item.Path == null || !File.Exists(item.Path)) return;
            try { Process.Start("explorer.exe", "/select,\"" + item.Path + "\""); } catch { }
        }

        void DrawLogItem(object sender, DrawItemEventArgs e)
        {
            Graphics g = e.Graphics;
            bool selected = (e.State & DrawItemState.Selected) != 0;
            using (SolidBrush bg = new SolidBrush(selected ? Theme.Track : Theme.Surface)) g.FillRectangle(bg, e.Bounds);
            if (e.Index < 0 || e.Index >= log.Items.Count) return;
            LogItem item = (LogItem)log.Items[e.Index];

            g.SmoothingMode = SmoothingMode.AntiAlias;
            int d = Px(8);
            Rectangle dot = new Rectangle(e.Bounds.Left + Px(10), e.Bounds.Top + (e.Bounds.Height - d) / 2, d, d);
            using (SolidBrush b = new SolidBrush(item.Ok ? Theme.Ok : Theme.Bad)) g.FillEllipse(b, dot);

            Rectangle textRect = new Rectangle(dot.Right + Px(10), e.Bounds.Top, e.Bounds.Width - dot.Right - Px(14), e.Bounds.Height);
            TextRenderer.DrawText(g, item.Text, log.Font, textRect, item.Ok ? Theme.Text : Color.FromArgb(255, 170, 170),
                TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
        }

        [DllImport("dwmapi.dll")]
        static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    }

    sealed class DropZone : Control
    {
        bool hot;

        public DropZone()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
            Cursor = Cursors.Hand;
            BackColor = Theme.Bg;
        }

        public bool Hot
        {
            get { return hot; }
            set { if (hot != value) { hot = value; Invalidate(); } }
        }

        int S(float v) { return (int)Math.Round(v * DeviceDpi / 96.0); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Theme.Bg);

            Rectangle r = new Rectangle(S(1), S(1), Width - S(3), Height - S(3));
            using (GraphicsPath path = Rounded(r, S(14)))
            {
                using (SolidBrush fill = new SolidBrush(hot ? Theme.SurfaceHot : Theme.Surface)) g.FillPath(fill, path);
                using (Pen pen = new Pen(hot ? Theme.Accent : Theme.Border, S(2)))
                {
                    pen.DashPattern = new float[] { 4f, 3f };
                    g.DrawPath(pen, path);
                }
            }

            // waveform glyph
            float[] heights = { 0.35f, 0.7f, 1f, 0.55f, 0.85f, 0.45f, 0.25f };
            int barW = S(6), gap = S(5), maxH = S(44);
            int glyphW = heights.Length * barW + (heights.Length - 1) * gap;
            int titleH = S(26), subH = S(20), capH = S(20);
            int blockH = maxH + S(18) + titleH + subH + S(14) + capH;
            int top = (Height - blockH) / 2;
            int x = (Width - glyphW) / 2, cy = top + maxH / 2;
            using (SolidBrush b = new SolidBrush(Theme.Accent))
            {
                foreach (float k in heights)
                {
                    int bh = Math.Max(barW, (int)(maxH * k));
                    using (GraphicsPath p = Rounded(new Rectangle(x, cy - bh / 2, barW, bh), barW / 2)) g.FillPath(b, p);
                    x += barW + gap;
                }
            }

            int y = top + maxH + S(18);
            using (Font title = new Font("Segoe UI Semibold", 15f))
                TextRenderer.DrawText(g, hot ? "Отпустите файл" : "Перетащите WAV сюда", title,
                    new Rectangle(0, y, Width, titleH), Theme.Text, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
            y += titleH;
            TextRenderer.DrawText(g, "или нажмите, чтобы выбрать", Font,
                new Rectangle(0, y, Width, subH), Theme.TextDim, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
            y += subH + S(14);
            using (Font cap = new Font("Segoe UI", 8.25f))
                TextRenderer.DrawText(g, "MP4  ·  AAC 512 кбит/с CBR  ·  без видео", cap,
                    new Rectangle(0, y, Width, capH), Theme.Accent, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        }

        static GraphicsPath Rounded(Rectangle r, int radius)
        {
            int d = Math.Max(1, Math.Min(radius * 2, Math.Min(r.Width, r.Height)));
            GraphicsPath p = new GraphicsPath();
            p.AddArc(r.Left, r.Top, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Top, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.Left, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }
    }

    sealed class ThinProgress : Control
    {
        double value;

        public ThinProgress()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
        }

        public double Value
        {
            get { return value; }
            set { this.value = Math.Max(0, Math.Min(1, value)); Invalidate(); }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.Clear(Theme.Track);
            int w = (int)(Width * value);
            if (w > 0) using (SolidBrush b = new SolidBrush(Theme.Accent)) e.Graphics.FillRectangle(b, 0, 0, w, Height);
        }
    }
}
