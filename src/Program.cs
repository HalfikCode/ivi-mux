using System;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("IVI MUX")]
[assembly: AssemblyProduct("IVI MUX")]
[assembly: AssemblyDescription("WAV -> MP4 (AAC 512 kbps, audio only)")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

namespace IviMux
{
    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm(args));
        }
    }
}
