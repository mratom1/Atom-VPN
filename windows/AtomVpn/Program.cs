using System.Diagnostics;
using System.Security.Principal;

namespace AtomVpn;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        // Installing a WireGuard tunnel service requires administrator rights.
        // Relaunch elevated instead of failing halfway through.
        if (!IsAdministrator())
        {
            try
            {
                var exe = Environment.ProcessPath!;
                Process.Start(new ProcessStartInfo(exe)
                {
                    UseShellExecute = true,
                    Verb = "runas",
                });
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "Atom VPN needs administrator permission to install the VPN tunnel service.\n\n" + ex.Message,
                    "Atom VPN", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            return;
        }

        ApplicationConfiguration.Initialize();
        Application.Run(new MainForm());
    }

    internal static bool IsAdministrator()
    {
        using var identity = WindowsIdentity.GetCurrent();
        var principal = new WindowsPrincipal(identity);
        return principal.IsInRole(WindowsBuiltInRole.Administrator);
    }
}
