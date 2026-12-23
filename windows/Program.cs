// The Windows shell around the same page the Mac app shows. It reads Claude Code's files and sends nothing anywhere.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using Microsoft.Win32;

static class Program {
    public const string Repo = "nitrocode-dev/the-eye-of-claude";
    public static readonly string Home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

    [STAThread]
    static void Main() {
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
        Application.EnableVisualStyles();
        Application.Run(new EyeWindow());
    }

    public static readonly JavaScriptSerializer Json = new() { MaxJsonLength = int.MaxValue };

    // Claude Code may be writing the file at this moment, so share it fully.
    public static FileStream Open(string path) => new(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
    public static string ReadText(string path) { using var r = new StreamReader(Open(path)); return r.ReadToEnd(); }
    public static Dictionary<string, object> ReadJson(string path) {
        try { return Json.DeserializeObject(ReadText(path)) as Dictionary<string, object>; } catch { return null; }   // gone or mid-write
    }
    public static string Get(this Dictionary<string, object> d, string key) => d != null && d.TryGetValue(key, out var v) ? v?.ToString() : null;
    public static IEnumerable<string> Files(string dir, string pattern, bool deep = false) {
        try { return Directory.GetFiles(dir, pattern, deep ? SearchOption.AllDirectories : SearchOption.TopDirectoryOnly); } catch { return new string[0]; }
    }
}

/// Follows every live session log. The Mac app's LogFollower does the same; keep the two in step.
class LogFollower {
    static readonly string Claude = Path.Combine(Program.Home, ".claude"), Root = Path.Combine(Claude, "projects");
    static readonly string UsageFile = Path.Combine(Program.Home, ".cache", "claude-statusbar", "last_stdin.json");
    readonly Dictionary<string, long> offsets = new();
    readonly Dictionary<string, string> helperInfo = new();
    readonly Action<string, object[]> call;
    DateTime lastScan;
    HashSet<string> open; bool sentOpen; string lastUsage;

    public LogFollower(Action<string, object[]> call) { this.call = call; }

    public void Run() {
        while (true) {
            try {
                if ((DateTime.UtcNow - lastScan).TotalSeconds > 2) { lastScan = DateTime.UtcNow; ReadOpenChats(); Scan(); ReadUsage(); }
                foreach (var path in offsets.Keys.ToList()) Read(path, false);
            } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { }   // a file went away, the next round sees that
            Thread.Sleep(250);
        }
    }

    void ReadOpenChats() {
        var dir = Path.Combine(Claude, "sessions");
        HashSet<string> ids = null;
        if (Directory.Exists(dir)) {
            ids = new();
            foreach (var f in Program.Files(dir, "*.json")) {
                var info = Program.ReadJson(f);
                if (info == null && File.Exists(f)) return;   // mid-write, try next time
                if (int.TryParse(info.Get("pid"), out var pid) && info.Get("sessionId") is string id && IsRunning(pid)) ids.Add(id);
            }
        }
        if (sentOpen && (ids == null ? open == null : open != null && ids.SetEquals(open))) return;
        sentOpen = true; open = ids;
        call("openChats", new object[] { ids?.ToArray() });
    }

    static bool IsRunning(int pid) {
        try { using var p = Process.GetProcessById(pid); return true; } catch (ArgumentException) { return false; }
    }

    void ReadUsage() {
        if (!File.Exists(UsageFile)) return;
        var text = Program.ReadText(UsageFile);
        if (text == lastUsage) return;
        lastUsage = text;
        call("usage", new object[] { text, new DateTimeOffset(File.GetLastWriteTimeUtc(UsageFile)).ToUnixTimeMilliseconds() });
    }

    void Scan() {
        var found = Program.Files(Root, "*.jsonl", true).Select(p => (path: p, time: File.GetLastWriteTimeUtc(p))).OrderBy(f => f.time).ToList();
        var live = found.Where(f => (DateTime.UtcNow - f.time).TotalSeconds < 600 || open?.Contains(Path.GetFileNameWithoutExtension(f.path)) == true).ToList();
        var follow = (live.Count > 0 ? live : found.Skip(found.Count - 1)).Select(f => f.path).ToList();
        foreach (var path in follow.Where(p => !offsets.ContainsKey(p))) {
            // Far enough back to get past screenshots, which are single lines of 1 MB or more.
            offsets[path] = Math.Max(0, new FileInfo(path).Length - 8_000_000);
            Read(path, true);
        }
        foreach (var gone in offsets.Keys.Except(follow).ToList()) { offsets.Remove(gone); helperInfo.Remove(gone); }
        foreach (var path in follow.Where(p => p.Contains(@"\subagents\"))) ReadHelperInfo(path);
    }

    void ReadHelperInfo(string log) {
        var file = Path.ChangeExtension(log, ".meta.json");
        if (!File.Exists(file)) return;
        var text = Program.ReadText(file);
        if (helperInfo.TryGetValue(log, out var old) && old == text) return;
        var info = Program.ReadJson(file);
        if (info == null) return;
        helperInfo[log] = text;
        var events = new List<string>();
        if (info.Get("description") is string name) events.Add(Program.Json.Serialize(new { type = "ai-title", aiTitle = name }));
        if (info.Get("finished") == "True") events.Add("{\"type\":\"finished\"}");
        Feed(log, true, events);
    }

    void Read(string path, bool backfill) {
        using var file = Program.Open(path);
        long from = offsets[path], size = file.Length;
        if (size < from) { offsets[path] = size; return; }
        if (size == from) return;
        file.Seek(from, SeekOrigin.Begin);
        var data = new byte[size - from]; int n = 0, got;
        while (n < data.Length && (got = file.Read(data, n, data.Length - n)) > 0) n += got;
        int end = Array.LastIndexOf(data, (byte)10, n - 1);
        if (end < 0) return;   // wait for a whole line
        offsets[path] = from + end + 1;
        Feed(path, backfill, Encoding.UTF8.GetString(data, 0, end).Split('\n'));
    }

    // In pieces, so one huge chat does not become one huge message to the page.
    void Feed(string path, bool backfill, IEnumerable<string> lines) {
        var part = new List<string>(); int size = 0;
        void Send() { if (part.Count > 0) call("feed", new object[] { path.Replace('\\', '/'), backfill, part.ToArray() }); part.Clear(); size = 0; }
        foreach (var l in lines) { part.Add(l); if ((size += l.Length) > 1_000_000) Send(); }
        Send();
    }
}

/// Brings the window a chat runs in to the front: its terminal, or the Claude desktop app.
static class ChatWindow {
    [DllImport("kernel32.dll")] static extern bool AttachConsole(int pid);
    [DllImport("kernel32.dll")] static extern bool FreeConsole();
    [DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr w, int flags);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr w);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr w, int how);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr w);
    [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr process, int kind, IntPtr[] info, int size, out int got);

    public static void Show(string id) {
        var chat = Program.Files(Path.Combine(Program.Home, ".claude", "sessions"), "*.json").Select(Program.ReadJson).FirstOrDefault(c => c.Get("sessionId") == id);
        if (!int.TryParse(chat.Get("pid"), out var pid)) { System.Media.SystemSounds.Beep.Play(); return; }
        if (chat.Get("entrypoint") == "claude-desktop" && DesktopLink(id) is string link) {
            try { Process.Start(link); return; } catch (System.ComponentModel.Win32Exception) { }   // no app takes the link: look for its window
        }
        var w = TerminalOf(pid);
        for (int i = 0; w == IntPtr.Zero && i < 12 && pid > 4; i++) w = MainWindow(pid = Parent(pid));
        if (w == IntPtr.Zero) { System.Media.SystemSounds.Beep.Play(); return; }
        if (IsIconic(w)) ShowWindow(w, 9);
        SetForegroundWindow(w);
    }

    // A console program's hidden console window is owned by the terminal window that shows it, Windows Terminal included.
    static IntPtr TerminalOf(int pid) {
        FreeConsole();
        if (!AttachConsole(pid)) return IntPtr.Zero;
        var w = GetAncestor(GetConsoleWindow(), 3);
        FreeConsole();
        return IsWindowVisible(w) ? w : IntPtr.Zero;
    }

    static IntPtr MainWindow(int pid) {
        try { using var p = Process.GetProcessById(pid); return p.ProcessName == "explorer" ? IntPtr.Zero : p.MainWindowHandle; }
        catch (Exception e) when (e is ArgumentException || e is InvalidOperationException) { return IntPtr.Zero; }
    }

    static int Parent(int pid) {
        try {
            using var p = Process.GetProcessById(pid); var info = new IntPtr[6];
            return NtQueryInformationProcess(p.Handle, 0, info, IntPtr.Size * 6, out _) == 0 ? info[5].ToInt32() : 0;
        } catch (Exception e) when (e is ArgumentException || e is InvalidOperationException || e is System.ComponentModel.Win32Exception) { return 0; }
    }

    // The desktop app has its own id for each chat, saved in a file that also names ours.
    static string DesktopLink(string id) {
        var roots = new List<string> { Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Claude") };
        try {   // the packaged version of the app keeps its files here
            var packages = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Packages");
            roots.AddRange(Directory.GetDirectories(packages, "Claude_*").Select(p => Path.Combine(p, "LocalCache", "Roaming", "Claude")));
        } catch (IOException) { }
        var own = roots.SelectMany(r => Program.Files(Path.Combine(r, "claude-code-sessions"), "local_*.json", true))
            .Select(Program.ReadJson).FirstOrDefault(c => c.Get("cliSessionId") == id).Get("sessionId");
        return own == null ? null : "claude://code/continue?session=" + Uri.EscapeDataString(own);
    }
}

class EyeWindow : Form {
    const string Settings = @"HKEY_CURRENT_USER\Software\TheEyeOfClaude", RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run", RunName = "TheEyeOfClaude";
    readonly WebView2 web = new() { Dock = DockStyle.Fill };
    readonly ContextMenuStrip menu = new();
    readonly ToolStripMenuItem lightItem = new("Light Mode") { ShortcutKeyDisplayString = "Ctrl+L" }, loginItem = new("Start with Windows"), fullItem = new("Full Screen") { ShortcutKeyDisplayString = "F11" };
    bool light = (Registry.GetValue(Settings, "light", 0) as int? ?? 0) == 1, following;
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr w, int what, ref int value, int size);

    public EyeWindow() {
        Text = "The Eye Of Claude";
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(1180, 780); MinimumSize = new Size(640, 460);
        StartPosition = FormStartPosition.CenterScreen;
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        Controls.Add(web);
        lightItem.Click += (_, _) => ToggleLight();
        fullItem.Click += (_, _) => ToggleFull();
        loginItem.Click += (_, _) => {
            using var run = Registry.CurrentUser.CreateSubKey(RunKey);
            if (run.GetValue(RunName) == null) run.SetValue(RunName, "\"" + Application.ExecutablePath + "\""); else run.DeleteValue(RunName, false);
        };
        menu.Items.AddRange(new ToolStripItem[] { lightItem, fullItem, loginItem });
        menu.Opening += (_, _) => {
            lightItem.Checked = light; fullItem.Checked = FormBorderStyle == FormBorderStyle.None;
            using var run = Registry.CurrentUser.OpenSubKey(RunKey); loginItem.Checked = run?.GetValue(RunName) != null;
        };
        ApplyTheme();
        Load += async (_, _) => { await Start(); await CheckForUpdate(); };
    }

    async Task Start() {
        try {
            var data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TheEyeOfClaude");
            await web.EnsureCoreWebView2Async(await CoreWebView2Environment.CreateAsync(null, data));
        } catch (WebView2RuntimeNotFoundException) {
            if (MessageBox.Show("The Eye needs Microsoft's free WebView2, which this PC does not have. Open the download page?", Text, MessageBoxButtons.YesNo) == DialogResult.Yes)
                Process.Start("https://developer.microsoft.com/microsoft-edge/webview2/#download-section");
            Close(); return;
        }
        var core = web.CoreWebView2;
        core.Settings.AreDefaultContextMenusEnabled = core.Settings.IsZoomControlEnabled = core.Settings.IsStatusBarEnabled = core.Settings.AreBrowserAcceleratorKeysEnabled = false;
        await core.AddScriptToExecuteOnDocumentCreatedAsync(@"
            const tell = m => chrome.webview.postMessage(m);
            addEventListener('click', e => { const id = chatAt(e.clientX, e.clientY); if (id) tell('chat ' + id); });
            addEventListener('contextmenu', () => tell('menu'));
            addEventListener('keydown', e => { if (e.ctrlKey && e.key.toLowerCase() === 'l') tell('light'); if (e.key === 'F11') tell('full'); });");
        core.WebMessageReceived += (_, e) => {
            var m = e.TryGetWebMessageAsString();
            if (m == "menu") menu.Show(Cursor.Position);
            else if (m == "light") ToggleLight();
            else if (m == "full") ToggleFull();
            else if (m.StartsWith("chat ")) ChatWindow.Show(m.Substring(5));
        };
        core.ProcessFailed += (_, e) => { if (e.ProcessFailedKind == CoreWebView2ProcessFailedKind.RenderProcessExited) core.Reload(); };
        core.NavigationCompleted += (_, _) => {
            ApplyTheme();
            if (following) return;
            following = true;
            new Thread(new LogFollower(Call).Run) { IsBackground = true, Priority = ThreadPriority.BelowNormal }.Start();
        };
        core.Navigate(new Uri(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "page", "index.html")).AbsoluteUri);
    }

    void Call(string function, object[] args) {
        var script = function + "(" + string.Join(",", args.Select(Program.Json.Serialize)) + ")";
        try { BeginInvoke(new Action(() => web.CoreWebView2?.ExecuteScriptAsync(script))); } catch (InvalidOperationException) { }   // closing
    }

    void ToggleLight() { light = !light; Registry.SetValue(Settings, "light", light ? 1 : 0); ApplyTheme(); }

    void ApplyTheme() {
        BackColor = web.DefaultBackgroundColor = light ? Color.FromArgb(239, 230, 216) : Color.Black;
        int dark = light ? 0 : 1; DwmSetWindowAttribute(Handle, 20, ref dark, 4);
        web.CoreWebView2?.ExecuteScriptAsync("document.documentElement.dataset.theme = '" + (light ? "light" : "dark") + "'");
    }

    void ToggleFull() {
        bool full = FormBorderStyle != FormBorderStyle.None;
        WindowState = FormWindowState.Normal;   // a maximized window would leave the taskbar showing
        FormBorderStyle = full ? FormBorderStyle.None : FormBorderStyle.Sizable;
        WindowState = full ? FormWindowState.Maximized : FormWindowState.Normal;
    }

    /// Asks GitHub once per launch for the newest release. Offline or no answer: stays quiet until next time.
    async Task CheckForUpdate() {
        try {
            using var client = new WebClient();
            client.Headers["User-Agent"] = "the-eye-of-claude";
            var release = Program.Json.DeserializeObject(await client.DownloadStringTaskAsync("https://api.github.com/repos/" + Program.Repo + "/releases/latest")) as Dictionary<string, object>;
            var newest = release.Get("tag_name")?.TrimStart('v'); var mine = GetType().Assembly.GetName().Version;
            if (!Version.TryParse(newest, out var v) || new Version(v.Major, v.Minor) <= new Version(mine.Major, mine.Minor)) return;
            var button = new Button { Text = "Update to " + newest, Dock = DockStyle.Top, AutoSize = true, FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(184, 23, 13), ForeColor = Color.White };
            button.FlatAppearance.BorderSize = 0;
            button.Click += (_, _) => Process.Start("https://github.com/" + Program.Repo + "/releases/latest");
            Controls.Add(button);
        } catch (Exception e) when (e is WebException || e is ArgumentException) { }
    }
}
