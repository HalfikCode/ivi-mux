using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;

namespace IviMux
{
    sealed class ConvertException : Exception
    {
        public ConvertException(string message) : base(message) { }
    }

    sealed class ConvertResult
    {
        public string OutputPath;
        public string Note;
    }

    /// <summary>Extracts the embedded ffmpeg.exe to %LOCALAPPDATA%\IVI MUX once and reuses it.</summary>
    static class FfmpegLocator
    {
        static readonly object Gate = new object();
        static string cached;

        public static string GetPath()
        {
            lock (Gate)
            {
                if (cached == null || !File.Exists(cached)) cached = Extract();
                return cached;
            }
        }

        static string Extract()
        {
            using (Stream res = Assembly.GetExecutingAssembly().GetManifestResourceStream("ffmpeg.exe.gz"))
            {
                if (res == null) throw new ConvertException("Встроенный FFmpeg не найден.");

                // GZip footer: last 4 bytes = uncompressed size.
                byte[] tail = new byte[4];
                res.Seek(-4, SeekOrigin.End);
                if (res.Read(tail, 0, 4) != 4) throw new ConvertException("Встроенный FFmpeg повреждён.");
                long rawLen = BitConverter.ToUInt32(tail, 0);
                long gzLen = res.Length;
                res.Seek(0, SeekOrigin.Begin);

                string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "IVI MUX");
                Directory.CreateDirectory(dir);
                string target = Path.Combine(dir, string.Format("ffmpeg-{0}-{1}.exe", rawLen, gzLen));
                if (File.Exists(target) && new FileInfo(target).Length == rawLen) return target;

                string tmp = target + "." + Guid.NewGuid().ToString("N") + ".tmp";
                try
                {
                    using (GZipStream gz = new GZipStream(res, CompressionMode.Decompress))
                    using (FileStream fs = File.Create(tmp))
                    {
                        gz.CopyTo(fs);
                    }
                    try
                    {
                        if (File.Exists(target)) File.Delete(target);
                        File.Move(tmp, target);
                    }
                    catch (IOException)
                    {
                        // Another instance finished extracting first.
                        if (!(File.Exists(target) && new FileInfo(target).Length == rawLen)) throw;
                    }
                }
                finally
                {
                    try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
                }
                return target;
            }
        }
    }

    sealed class AudioConverter
    {
        public const int MaxChannels = 8;
        const string Bitrate = "512k";

        static readonly HashSet<int> AacRates = new HashSet<int>
        {
            96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350
        };

        static readonly Dictionary<string, int> LayoutChannels = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase)
        {
            {"mono",1},{"stereo",2},{"downmix",2},{"binaural",2},
            {"2.1",3},{"3.0",3},{"3.0(back)",3},
            {"4.0",4},{"quad",4},{"quad(side)",4},{"3.1",4},
            {"5.0",5},{"5.0(side)",5},{"4.1",5},
            {"5.1",6},{"5.1(side)",6},{"6.0",6},{"6.0(front)",6},{"hexagonal",6},{"3.1.2",6},
            {"6.1",7},{"6.1(back)",7},{"6.1(front)",7},{"7.0",7},{"7.0(front)",7},
            {"7.1",8},{"7.1(wide)",8},{"7.1(wide-side)",8},{"5.1.2",8},{"octagonal",8},{"cube",8},
            {"5.1.4",10},{"7.1.2",10},{"7.1.4",12},{"7.2.3",12},{"9.1.4",14},{"9.1.6",16},
            {"hexadecagonal",16},{"22.2",24}
        };

        // Same speakers, different naming: relabel so players see a standard layout.
        static readonly Dictionary<string, string> Equivalent = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            {"5.1(side)","5.1"},{"5.0(side)","5.0"}
        };

        static readonly string[] DefaultByCount = { null, "mono", "stereo", "3.0", "4.0", "5.0", "5.1", "6.1", "7.1" };

        readonly string ffmpeg;
        volatile Process current;
        volatile bool cancelled;

        public AudioConverter(string ffmpegPath)
        {
            ffmpeg = ffmpegPath;
        }

        public void Cancel()
        {
            cancelled = true;
            Process p = current;
            if (p != null) { try { p.Kill(); } catch { } }
        }

        sealed class ProbeInfo
        {
            public double Duration;
            public int SampleRate;
            public string Layout;
            public int Channels;
        }

        sealed class RunResult
        {
            public int ExitCode;
            public string Stderr;
        }

        public ConvertResult Convert(string input, Action<double> progress)
        {
            ProbeInfo info = Probe(input);
            if (info.Channels > MaxChannels)
                throw new ConvertException(string.Format("{0} каналов, а AAC поддерживает максимум {1}.", info.Channels, MaxChannels));

            string output = UniqueOutputPath(input);
            string part = output + ".part";
            string note = null;

            string relabel;
            if (!Equivalent.TryGetValue(info.Layout, out relabel)) relabel = null;

            RunResult r = Encode(input, part, info, relabel, progress);
            if (r.ExitCode != 0 && !cancelled && r.Stderr.IndexOf("Unsupported channel layout", StringComparison.OrdinalIgnoreCase) >= 0
                && info.Channels >= 1 && info.Channels <= MaxChannels)
            {
                relabel = DefaultByCount[info.Channels];
                note = string.Format("нестандартная раскладка «{0}» размечена как {1}, без сведения", info.Layout, relabel);
                r = Encode(input, part, info, relabel, progress);
            }

            if (cancelled) { TryDelete(part); throw new ConvertException("Отменено."); }
            if (r.ExitCode != 0 || !File.Exists(part) || new FileInfo(part).Length == 0)
            {
                TryDelete(part);
                throw new ConvertException(LastError(r.Stderr));
            }

            for (int attempt = 0; ; attempt++)
            {
                try { File.Move(part, output); break; }
                catch (IOException)
                {
                    if (attempt > 20 || !File.Exists(part)) throw;
                    output = UniqueOutputPath(input);
                }
            }

            ConvertResult result = new ConvertResult();
            result.OutputPath = output;
            result.Note = note;
            return result;
        }

        ProbeInfo Probe(string input)
        {
            RunResult r = Run(new[] { "-hide_banner", "-nostdin", "-i", input }, null);
            string err = r.Stderr;

            Match audio = Regex.Match(err, @"Stream #\d+:\d+.*?: Audio: .*?, (\d+) Hz, ([^,\r\n]+)");
            if (!audio.Success)
            {
                if (Regex.IsMatch(err, @"Stream #\d+:\d+")) throw new ConvertException("В файле нет аудиопотока.");
                throw new ConvertException("Не удалось прочитать файл: " + LastError(err));
            }

            ProbeInfo info = new ProbeInfo();
            info.SampleRate = int.Parse(audio.Groups[1].Value, CultureInfo.InvariantCulture);
            info.Layout = audio.Groups[2].Value.Trim();

            Match n = Regex.Match(info.Layout, @"^(\d+) channels");
            int ch;
            if (n.Success) info.Channels = int.Parse(n.Groups[1].Value, CultureInfo.InvariantCulture);
            else if (LayoutChannels.TryGetValue(info.Layout, out ch)) info.Channels = ch;

            Match d = Regex.Match(err, @"Duration: (\d+):(\d+):(\d+(?:\.\d+)?)");
            if (d.Success)
            {
                info.Duration = int.Parse(d.Groups[1].Value) * 3600
                              + int.Parse(d.Groups[2].Value) * 60
                              + double.Parse(d.Groups[3].Value, CultureInfo.InvariantCulture);
            }
            return info;
        }

        RunResult Encode(string input, string part, ProbeInfo info, string relabelTo, Action<double> progress)
        {
            List<string> a = new List<string>();
            a.AddRange(new[] { "-hide_banner", "-nostdin", "-y", "-i", input, "-map", "0:a:0" });
            if (relabelTo != null && info.Channels > 0)
            {
                string[] idx = new string[info.Channels];
                for (int i = 0; i < idx.Length; i++) idx[i] = i.ToString(CultureInfo.InvariantCulture);
                a.Add("-af");
                a.Add("channelmap=map=" + string.Join("|", idx) + ":channel_layout=" + relabelTo);
            }
            a.AddRange(new[] { "-c:a", "aac", "-b:a", Bitrate });
            int outRate = info.SampleRate;
            if (!AacRates.Contains(outRate)) { outRate = 48000; a.AddRange(new[] { "-ar", "48000" }); }
            // Full 20 kHz band: without it the native encoder undershoots 512k noticeably on stereo.
            if (outRate >= 44100) a.AddRange(new[] { "-cutoff", "20000" });
            a.AddRange(new[] { "-movflags", "+faststart", "-f", "mp4", "-progress", "pipe:1", "-nostats", part });

            double duration = info.Duration;
            return Run(a.ToArray(), line =>
            {
                if (progress == null || duration <= 0 || !line.StartsWith("out_time_us=")) return;
                long us;
                if (long.TryParse(line.Substring(12), NumberStyles.Integer, CultureInfo.InvariantCulture, out us))
                    progress(Math.Max(0, Math.Min(1, us / 1e6 / duration)));
            });
        }

        RunResult Run(string[] args, Action<string> onStdout)
        {
            ProcessStartInfo psi = new ProcessStartInfo(ffmpeg, JoinArgs(args));
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardError = true;
            psi.RedirectStandardOutput = true;
            psi.StandardErrorEncoding = Encoding.UTF8;
            psi.StandardOutputEncoding = Encoding.UTF8;

            StringBuilder err = new StringBuilder();
            using (Process p = new Process())
            {
                p.StartInfo = psi;
                p.ErrorDataReceived += (s, e) => { if (e.Data != null) lock (err) err.AppendLine(e.Data); };
                p.OutputDataReceived += (s, e) => { if (e.Data != null && onStdout != null) onStdout(e.Data); };
                if (cancelled) throw new ConvertException("Отменено.");
                p.Start();
                current = p;
                p.BeginErrorReadLine();
                p.BeginOutputReadLine();
                p.WaitForExit();
                current = null;

                RunResult r = new RunResult();
                r.ExitCode = p.ExitCode;
                lock (err) r.Stderr = err.ToString();
                return r;
            }
        }

        static string UniqueOutputPath(string input)
        {
            string dir = Path.GetDirectoryName(Path.GetFullPath(input));
            string name = Path.GetFileNameWithoutExtension(input);
            string candidate = Path.Combine(dir, name + ".mp4");
            for (int i = 1; File.Exists(candidate) || File.Exists(candidate + ".part"); i++)
                candidate = Path.Combine(dir, string.Format("{0} ({1}).mp4", name, i));
            return candidate;
        }

        static string LastError(string stderr)
        {
            string[] lines = stderr.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            for (int i = lines.Length - 1; i >= 0; i--)
            {
                string l = lines[i];
                if (Regex.IsMatch(l, "error|unsupported|invalid|could not|cannot|denied|no such", RegexOptions.IgnoreCase))
                    return Regex.Replace(l, @"^\[[^\]]+\]\s*", "").Trim();
            }
            return lines.Length > 0 ? lines[lines.Length - 1].Trim() : "неизвестная ошибка FFmpeg";
        }

        static void TryDelete(string path)
        {
            try { if (File.Exists(path)) File.Delete(path); } catch { }
        }

        static string JoinArgs(string[] args)
        {
            StringBuilder sb = new StringBuilder();
            foreach (string arg in args)
            {
                if (sb.Length > 0) sb.Append(' ');
                if (arg.Length > 0 && arg.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) { sb.Append(arg); continue; }
                sb.Append('"');
                int slashes = 0;
                foreach (char c in arg)
                {
                    if (c == '\\') { slashes++; continue; }
                    if (c == '"') { sb.Append('\\', slashes * 2 + 1); }
                    else { sb.Append('\\', slashes); }
                    slashes = 0;
                    sb.Append(c);
                }
                sb.Append('\\', slashes * 2);
                sb.Append('"');
            }
            return sb.ToString();
        }
    }
}
