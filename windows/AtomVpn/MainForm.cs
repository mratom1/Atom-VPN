using System.Diagnostics;
using System.ServiceProcess;

namespace AtomVpn;

/// <summary>
/// Atom VPN for Windows.
///
/// Uses the official WireGuard for Windows tunnel service mechanism:
///   wireguard.exe /installtunnelservice "C:\path\atom-vpn.conf"
///   wireguard.exe /uninstalltunnelservice atom-vpn
/// The tunnel then runs as the Windows service "WireGuardTunnel$atom-vpn",
/// which routes all traffic (AllowedIPs = 0.0.0.0/0, ::/0 in the config),
/// sets DNS from the config, and survives reboots until disconnected here.
/// Dependency: WireGuard for Windows must be installed (see README).
/// </summary>
public sealed class MainForm : Form
{
    private const string TunnelName = "atom-vpn";
    private const string ServiceName = "WireGuardTunnel$" + TunnelName;

    private readonly Label _statusLabel = new() { AutoSize = true, Font = new Font("Segoe UI", 14, FontStyle.Bold) };
    private readonly Label _detailLabel = new() { AutoSize = true, MaximumSize = new Size(520, 0) };
    private readonly Button _connectButton = new() { Text = "Connect", Width = 160, Height = 40 };
    private readonly Button _importButton = new() { Text = "Import .conf file…", Width = 160, Height = 40 };
    private readonly System.Windows.Forms.Timer _timer = new() { Interval = 2000 };

    private static string ConfigDir =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "AtomVPN");
    private static string ConfigPath => Path.Combine(ConfigDir, TunnelName + ".conf");

    public MainForm()
    {
        Text = "Atom VPN";
        Width = 560;
        Height = 340;
        StartPosition = FormStartPosition.CenterScreen;

        var title = new Label
        {
            Text = "Atom VPN",
            Font = new Font("Segoe UI", 22, FontStyle.Bold),
            AutoSize = true,
            Location = new Point(24, 18),
        };
        _statusLabel.Location = new Point(24, 70);
        _detailLabel.Location = new Point(24, 105);
        _connectButton.Location = new Point(24, 220);
        _importButton.Location = new Point(200, 220);

        Controls.AddRange(new Control[] { title, _statusLabel, _detailLabel, _connectButton, _importButton });

        _connectButton.Click += (_, _) => ToggleTunnel();
        _importButton.Click += (_, _) => ImportConfig();
        _timer.Tick += (_, _) => RefreshStatus();
        _timer.Start();
        RefreshStatus();
    }

    // --- WireGuard for Windows location --------------------------------------

    private static string? FindWireGuardExe()
    {
        string[] candidates =
        {
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "WireGuard", "wireguard.exe"),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "WireGuard", "wireguard.exe"),
        };
        return candidates.FirstOrDefault(File.Exists);
    }

    // --- Actions ---------------------------------------------------------------

    private void ImportConfig()
    {
        using var dialog = new OpenFileDialog
        {
            Title = "Select WireGuard configuration",
            Filter = "WireGuard config (*.conf)|*.conf|All files (*.*)|*.*",
        };
        if (dialog.ShowDialog(this) != DialogResult.OK) return;

        var text = File.ReadAllText(dialog.FileName);
        if (!text.Contains("[Interface]") || !text.Contains("[Peer]") || !text.Contains("PrivateKey"))
        {
            MessageBox.Show("That file does not look like a WireGuard .conf file.",
                "Atom VPN", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }

        Directory.CreateDirectory(ConfigDir);
        File.WriteAllText(ConfigPath, text);
        RefreshStatus();
        MessageBox.Show("Configuration imported. Press Connect.",
            "Atom VPN", MessageBoxButtons.OK, MessageBoxIcon.Information);
    }

    private void ToggleTunnel()
    {
        if (IsTunnelRunning())
        {
            RunWireGuard($"/uninstalltunnelservice {TunnelName}");
        }
        else
        {
            var exe = FindWireGuardExe();
            if (exe is null)
            {
                var open = MessageBox.Show(
                    "WireGuard for Windows is not installed. Atom VPN uses its tunnel service.\n\n" +
                    "Open the official download page now?",
                    "Atom VPN", MessageBoxButtons.YesNo, MessageBoxIcon.Warning);
                if (open == DialogResult.Yes)
                {
                    Process.Start(new ProcessStartInfo("https://www.wireguard.com/install/")
                    {
                        UseShellExecute = true,
                    });
                }
                return;
            }
            if (!File.Exists(ConfigPath))
            {
                MessageBox.Show("Import a .conf file first (from your VPS: sudo bash add-client.sh laptop).",
                    "Atom VPN", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            RunWireGuard($"/installtunnelservice \"{ConfigPath}\"");
        }
        // Service install/uninstall is asynchronous; poll status for a few seconds.
        for (int i = 0; i < 10; i++)
        {
            Thread.Sleep(500);
            RefreshStatus();
            Application.DoEvents();
        }
    }

    private void RunWireGuard(string arguments)
    {
        var exe = FindWireGuardExe();
        if (exe is null) return;
        try
        {
            using var process = Process.Start(new ProcessStartInfo(exe, arguments)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
            });
            process?.WaitForExit(15000);
        }
        catch (Exception ex)
        {
            MessageBox.Show("Failed to run wireguard.exe:\n" + ex.Message,
                "Atom VPN", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }

    // --- Status ------------------------------------------------------------------

    private static bool IsTunnelRunning()
    {
        try
        {
            using var service = new ServiceController(ServiceName);
            return service.Status == ServiceControllerStatus.Running;
        }
        catch
        {
            return false; // Service not installed = disconnected.
        }
    }

    private void RefreshStatus()
    {
        bool running = IsTunnelRunning();
        _statusLabel.Text = running ? "Connected" : "Disconnected";
        _statusLabel.ForeColor = running ? Color.DarkGreen : Color.DarkRed;
        _connectButton.Text = running ? "Disconnect" : "Connect";

        var parts = new List<string>();
        parts.Add(File.Exists(ConfigPath)
            ? "Configuration: imported (" + ReadEndpoint() + ")"
            : "Configuration: not imported yet. On your VPS run: sudo bash add-client.sh laptop");
        parts.Add(FindWireGuardExe() is null
            ? "WireGuard for Windows: NOT installed — download from https://www.wireguard.com/install/"
            : "WireGuard for Windows: installed");
        if (running)
            parts.Add("All traffic is routed through the tunnel. Check your public IP at https://api.ipify.org — it should show your VPS IP.");
        _detailLabel.Text = string.Join("\n", parts);
    }

    private static string ReadEndpoint()
    {
        try
        {
            foreach (var line in File.ReadLines(ConfigPath))
            {
                var trimmed = line.Trim();
                if (trimmed.StartsWith("Endpoint", StringComparison.OrdinalIgnoreCase))
                    return trimmed.Split('=', 2)[1].Trim();
            }
        }
        catch { /* best effort */ }
        return "endpoint unknown";
    }
}
