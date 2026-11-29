using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace GeminiMCPControl
{
    internal static class Program
    {
        private static Mutex _singleInstanceMutex;

        [STAThread]
        private static void Main()
        {
            bool createdNew;
            _singleInstanceMutex = new Mutex(true, "Local\\GeminiMCPControl_SingleInstance_Mutex", out createdNew);
            if (!createdNew)
            {
                MessageBox.Show(
                    "The Gemini MCP control window is already open.",
                    "Gemini Local MCP",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Information
                );
                return;
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
            GC.KeepAlive(_singleInstanceMutex);
        }
    }

    internal sealed class MainForm : Form
    {
        private readonly string _baseDir;
        private readonly int _mcpPort;
        private readonly string _externalUrl;

        private readonly Panel _statusDot;
        private readonly Label _titleLabel;
        private readonly Label _statusBadge;
        private readonly Label _detailLabel;
        private readonly ProgressBar _progressBar;
        private readonly Button _btnStart;
        private readonly Button _btnStop;
        private readonly Button _btnLogs;

        private Color _dotColor = Color.FromArgb(148, 163, 184);
        private bool _isBusy;
        private bool _isRunning;
        private Process _activeScriptProcess;

        private static readonly Regex ProgressRegex = new Regex(@"^\[PROGRESS:(\d+)\]\s*(.+)$", RegexOptions.Compiled);

        public MainForm()
        {
            _baseDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            _mcpPort = ReadPortFromEnv(_baseDir);
            _externalUrl = ReadExternalUrlFromEnv(_baseDir);

            Text = "Gemini Local MCP";
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(390, 212);
            BackColor = Color.FromArgb(18, 22, 31);
            ForeColor = Color.FromArgb(241, 245, 249);
            Font = new Font("Segoe UI", 9.5f, FontStyle.Regular);

            try
            {
                Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            }
            catch
            {
                // Ignore if no icon is embedded
            }

            // Anti-aliased status dot
            _statusDot = new Panel
            {
                Location = new Point(22, 23),
                Size = new Size(14, 14),
                BackColor = Color.Transparent
            };
            _statusDot.Paint += (s, e) =>
            {
                e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                using (var brush = new SolidBrush(_dotColor))
                {
                    e.Graphics.FillEllipse(brush, 1, 1, 11, 11);
                }
            };

            _titleLabel = new Label
            {
                Text = "Gemini Local MCP",
                Location = new Point(44, 17),
                AutoSize = true,
                Font = new Font("Segoe UI", 13f, FontStyle.Bold),
                ForeColor = Color.White
            };

            _statusBadge = new Label
            {
                Text = "Checking...",
                Location = new Point(238, 20),
                Size = new Size(130, 22),
                TextAlign = ContentAlignment.MiddleRight,
                Font = new Font("Segoe UI", 9.5f, FontStyle.Bold),
                ForeColor = Color.FromArgb(148, 163, 184)
            };

            _detailLabel = new Label
            {
                Text = "Checking Docker, Tailscale, and MCP...",
                Location = new Point(22, 54),
                Size = new Size(346, 36),
                Font = new Font("Segoe UI", 8.8f, FontStyle.Regular),
                ForeColor = Color.FromArgb(186, 198, 214)
            };

            _progressBar = new ProgressBar
            {
                Location = new Point(22, 96),
                Size = new Size(346, 10),
                Minimum = 0,
                Maximum = 100,
                Value = 0,
                Style = ProgressBarStyle.Continuous
            };

            _btnStart = CreateStyledButton(
                "\u25B6  Start",
                new Point(22, 120),
                new Size(166, 42),
                Color.FromArgb(16, 185, 129),
                Color.White
            );
            _btnStart.Click += async (s, e) => await RunScriptAsync("start.ps1", true);

            _btnStop = CreateStyledButton(
                "\u25A0  Stop",
                new Point(202, 120),
                new Size(166, 42),
                Color.FromArgb(239, 68, 68),
                Color.White
            );
            _btnStop.Click += async (s, e) => await RunScriptAsync("stop.ps1", false);

            _btnLogs = new Button
            {
                Text = "View Audit Logs",
                Location = new Point(22, 172),
                Size = new Size(346, 28),
                FlatStyle = FlatStyle.Flat,
                BackColor = Color.FromArgb(30, 37, 52),
                ForeColor = Color.FromArgb(203, 213, 225),
                Font = new Font("Segoe UI", 8.8f, FontStyle.Regular),
                Cursor = Cursors.Hand,
                Enabled = false
            };
            _btnLogs.FlatAppearance.BorderColor = Color.FromArgb(51, 65, 85);
            _btnLogs.FlatAppearance.BorderSize = 1;
            _btnLogs.Click += (s, e) => OpenLogsWindow();

            Controls.Add(_statusDot);
            Controls.Add(_titleLabel);
            Controls.Add(_statusBadge);
            Controls.Add(_detailLabel);
            Controls.Add(_progressBar);
            Controls.Add(_btnStart);
            Controls.Add(_btnStop);
            Controls.Add(_btnLogs);

            Load += async (s, e) => await RefreshStatusAsync();
            FormClosing += MainForm_FormClosing;
        }

        private static Button CreateStyledButton(string text, Point location, Size size, Color backColor, Color foreColor)
        {
            var btn = new Button
            {
                Text = text,
                Location = location,
                Size = size,
                FlatStyle = FlatStyle.Flat,
                BackColor = backColor,
                ForeColor = foreColor,
                Font = new Font("Segoe UI", 10.5f, FontStyle.Bold),
                Cursor = Cursors.Hand,
                Enabled = false
            };
            btn.FlatAppearance.BorderSize = 0;
            return btn;
        }

        private void MainForm_FormClosing(object sender, FormClosingEventArgs e)
        {
            if (_isBusy)
            {
                var ans = MessageBox.Show(
                    "A Start/Stop operation is still running. Close the window anyway?",
                    "Gemini Local MCP",
                    MessageBoxButtons.YesNo,
                    MessageBoxIcon.Warning
                );
                if (ans == DialogResult.No)
                {
                    e.Cancel = true;
                }
            }
            // When idle, closing the window leaves the server running or stopped as-is.
        }

        private async Task RefreshStatusAsync()
        {
            bool running = await Task.Run(() => CheckMcpLocalHealth(_mcpPort));
            _isRunning = running;
            ApplyIdleUiState();
        }

        private void ApplyIdleUiState()
        {
            if (InvokeRequired)
            {
                Invoke(new Action(ApplyIdleUiState));
                return;
            }

            _isBusy = false;
            _btnStart.Enabled = !_isRunning;
            _btnStop.Enabled = true; // Keep Stop enabled so users can clean up Docker/Tailscale anytime
            _btnLogs.Enabled = _isRunning;
            _btnStart.BackColor = _isRunning ? Color.FromArgb(45, 55, 72) : Color.FromArgb(16, 185, 129);
            _btnStop.BackColor = Color.FromArgb(239, 68, 68);

            if (_isRunning)
            {
                SetStatusVisual(Color.FromArgb(16, 185, 129), "Online");
                _progressBar.Value = 100;
                _detailLabel.Text = string.IsNullOrEmpty(_externalUrl)
                    ? "MCP server active at 127.0.0.1:" + _mcpPort
                    : "Active: " + _externalUrl.TrimEnd('/') + "/mcp";
            }
            else
            {
                SetStatusVisual(Color.FromArgb(148, 163, 184), "Offline");
                _progressBar.Value = 0;
                _detailLabel.Text = "Everything stopped (MCP, Docker, Tailscale). Click Start to launch.";
            }
        }

        private void SetStatusVisual(Color dotColor, string badgeText)
        {
            if (InvokeRequired)
            {
                Invoke(new Action(() => SetStatusVisual(dotColor, badgeText)));
                return;
            }
            _dotColor = dotColor;
            _statusDot.Invalidate();
            _statusBadge.Text = badgeText;
            _statusBadge.ForeColor = dotColor;
        }

        private void UpdateProgressUi(int pct, string message)
        {
            if (InvokeRequired)
            {
                Invoke(new Action(() => UpdateProgressUi(pct, message)));
                return;
            }
            if (pct >= 0 && pct <= 100)
            {
                _progressBar.Value = pct;
            }
            if (!string.IsNullOrWhiteSpace(message))
            {
                _detailLabel.Text = message;
            }
        }

        private async Task RunScriptAsync(string scriptName, bool isStarting)
        {
            if (_isBusy) return;

            string scriptPath = Path.Combine(_baseDir, scriptName);
            if (!File.Exists(scriptPath))
            {
                MessageBox.Show(
                    "Script not found:\n" + scriptPath,
                    "Gemini Local MCP - Error",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
                return;
            }

            _isBusy = true;
            _btnStart.Enabled = false;
            _btnStop.Enabled = false;
            _btnLogs.Enabled = false;
            _btnStart.BackColor = Color.FromArgb(45, 55, 72);
            _btnStop.BackColor = Color.FromArgb(45, 55, 72);
            _progressBar.Value = 2;

            SetStatusVisual(Color.FromArgb(245, 158, 11), isStarting ? "Starting..." : "Stopping...");
            UpdateProgressUi(3, isStarting ? "Preparing Tailscale and Docker..." : "Stopping MCP, Tailscale, and Docker...");

            string lastErrorLine = null;
            int exitCode = -1;

            await Task.Run(() =>
            {
                var psi = new ProcessStartInfo
                {
                    FileName = "powershell.exe",
                    Arguments = "-NoProfile -ExecutionPolicy Bypass -File \"" + scriptPath + "\"",
                    WorkingDirectory = _baseDir,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8
                };

                using (var proc = new Process { StartInfo = psi })
                {
                    _activeScriptProcess = proc;
                    proc.OutputDataReceived += (s, ev) =>
                    {
                        if (string.IsNullOrWhiteSpace(ev.Data)) return;
                        string line = ev.Data.Trim();
                        var match = ProgressRegex.Match(line);
                        if (match.Success)
                        {
                            int pct;
                            if (int.TryParse(match.Groups[1].Value, out pct))
                            {
                                UpdateProgressUi(pct, match.Groups[2].Value);
                            }
                        }
                        else if (line.StartsWith("[ERROR]", StringComparison.OrdinalIgnoreCase) ||
                                 line.StartsWith("[ERRO]", StringComparison.OrdinalIgnoreCase))
                        {
                            lastErrorLine = line;
                            UpdateProgressUi(-1, line);
                        }
                    };
                    proc.ErrorDataReceived += (s, ev) =>
                    {
                        if (!string.IsNullOrWhiteSpace(ev.Data) && lastErrorLine == null)
                        {
                            lastErrorLine = ev.Data.Trim();
                        }
                    };

                    proc.Start();
                    proc.BeginOutputReadLine();
                    proc.BeginErrorReadLine();
                    proc.WaitForExit();
                    exitCode = proc.ExitCode;
                    _activeScriptProcess = null;
                }
            });

            if (exitCode == 0)
            {
                await RefreshStatusAsync();
            }
            else
            {
                _isBusy = false;
                _isRunning = await Task.Run(() => CheckMcpLocalHealth(_mcpPort));
                SetStatusVisual(Color.FromArgb(239, 68, 68), "Error");
                string errMsg = !string.IsNullOrWhiteSpace(lastErrorLine)
                    ? lastErrorLine
                    : "Failed to run " + scriptName + " (exit code " + exitCode + ").";
                _detailLabel.Text = errMsg;
                _btnStart.Enabled = true;
                _btnStop.Enabled = true;
                _btnLogs.Enabled = _isRunning;
                _btnStart.BackColor = Color.FromArgb(16, 185, 129);
                _btnStop.BackColor = Color.FromArgb(239, 68, 68);
            }
        }

        private void OpenLogsWindow()
        {
            try
            {
                string psScript =
                    "Set-Location -LiteralPath '" + _baseDir.Replace("'", "''") + "'\n" +
                    "$env:PATH = \"$env:ProgramFiles\\Docker\\Docker\\resources\\bin;$env:PATH\"\n" +
                    "Write-Host '=== GEMINI LOCAL MCP LIVE AUDIT LOGS (Ctrl+C to close) ===' -ForegroundColor Cyan\n" +
                    "docker compose logs -f\n";
                string encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(psScript));

                Process.Start(new ProcessStartInfo
                {
                    FileName = "powershell.exe",
                    Arguments = "-NoExit -NoProfile -EncodedCommand " + encoded,
                    WorkingDirectory = _baseDir,
                    UseShellExecute = true
                });
            }
            catch (Exception ex)
            {
                MessageBox.Show("Could not open logs window: " + ex.Message, "Gemini Local MCP", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private static bool CheckMcpLocalHealth(int port)
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:" + port + "/.well-known/oauth-authorization-server");
                req.Method = "GET";
                req.Timeout = 1800;
                req.ReadWriteTimeout = 1800;
                using (var resp = (HttpWebResponse)req.GetResponse())
                {
                    return resp.StatusCode == HttpStatusCode.OK;
                }
            }
            catch
            {
                return false;
            }
        }

        private static int ReadPortFromEnv(string baseDir)
        {
            string val = ReadEnvKey(baseDir, "MCP_PORT");
            int parsed;
            return (int.TryParse(val, out parsed) && parsed >= 1024 && parsed <= 65535) ? parsed : 8080;
        }

        private static string ReadExternalUrlFromEnv(string baseDir)
        {
            return ReadEnvKey(baseDir, "EXTERNAL_URL") ?? "";
        }

        private static string ReadEnvKey(string baseDir, string targetKey)
        {
            try
            {
                string envPath = Path.Combine(baseDir, ".env");
                if (!File.Exists(envPath)) return null;
                foreach (var raw in File.ReadAllLines(envPath))
                {
                    var line = raw.Trim();
                    if (line.Length == 0 || line.StartsWith("#")) continue;
                    int idx = line.IndexOf('=');
                    if (idx <= 0) continue;
                    string key = line.Substring(0, idx).Trim();
                    if (key.Equals(targetKey, StringComparison.OrdinalIgnoreCase))
                    {
                        return line.Substring(idx + 1).Trim().Trim('"').Trim('\'');
                    }
                }
            }
            catch
            {
                // Ignore read errors
            }
            return null;
        }
    }
}
