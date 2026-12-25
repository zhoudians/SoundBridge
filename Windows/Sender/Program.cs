using QRCoder;

namespace BTMix.Sender;

static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        if (args is ["--replace", var old, var target]) { BTMix.Update.Replace(int.Parse(old), target); return; }
        using var single = new Mutex(true, @"Local\BTMixSender", out var first);
        if (!first) { MessageBox.Show(L.T("SoundBridge is already running. Look for its icon in the notification area of the taskbar."), "SoundBridge"); return; }
        // Left over from an update; may still be in use for a moment, then the next start removes it.
        try { Directory.Delete(Settings.UpdateFolder, true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        ApplicationConfiguration.Initialize();
        using var window = new MainWindow();
        _ = window.Handle;  // BeginInvoke needs a handle even when starting hidden
        if (!args.Contains("--tray")) window.Show();
        Application.Run();
    }
}

sealed class MainWindow : Form
{
    readonly Settings settings = Settings.Load();
    Pairing pairing;
    readonly SenderClient client;
    readonly LoopbackCapture capture;
    readonly DeviceWatcher watcher;
    readonly NotifyIcon tray;
    readonly System.Windows.Forms.Timer timer = new() { Interval = 100 };
    readonly Label title = new() { AutoSize = true, Font = new Font(L.FontName, 12, FontStyle.Bold) };
    readonly Label detail = new() { AutoSize = true, MaximumSize = new Size(300, 0), ForeColor = SystemColors.GrayText };
    readonly ProgressBar level = new() { Width = 300, Height = 8, Style = ProgressBarStyle.Continuous };
    readonly CheckBox sending = new() { Text = L.T("Send Sound"), AutoSize = true, Checked = true };
    /// One checkbox per connected iPhone / iPad.
    readonly FlowLayoutPanel devices = new() { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, Margin = new Padding(0, 4, 0, 4) };
    /// Shown while only one device is connected.
    readonly Label several = new() { Text = L.T("One computer can send to several iPhones and iPads."), AutoSize = true, MaximumSize = new Size(300, 0), ForeColor = SystemColors.GrayText, Visible = false };
    /// Shown while several devices are connected.
    readonly CheckBox sync = new() { Text = L.T("Play in Sync on All Devices"), AutoSize = true, Visible = false };
    /// Shown in the window and the tray menu when a newer version is on GitHub.
    readonly LinkLabel updateLink = new() { AutoSize = true, MaximumSize = new Size(300, 0), Visible = false };
    readonly ToolStripMenuItem updateItem = new() { Visible = false };
    Update? update;
    bool updating, updateFailed;
    CancellationTokenSource? updateStop;
    static readonly string AppVersion = typeof(MainWindow).Assembly.GetName().Version!.ToString(3);
    /// Shows a device's app version when the pointer rests on it.
    readonly ToolTip tip = new();
    SenderState state = SenderState.Empty;
    float peak;
    long retryAt;
    bool exiting;

    public MainWindow()
    {
        Text = L.T("SoundBridge Sender");
        using (var s = typeof(MainWindow).Assembly.GetManifestResourceStream("icon.ico")!) Icon = new Icon(s);
        Font = new Font(L.FontName, 9);
        AutoScaleMode = AutoScaleMode.Dpi;
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        StartPosition = FormStartPosition.CenterScreen;

        pairing = Settings.Identity(settings.DisplayName);
        var mute = Check(L.T("Mute This Computer While Sending"), settings.MuteLocal, v => { settings.MuteLocal = v; settings.Save(); capture!.Stop(); UpdateCapture(); });
        var stay = Check(L.T("Stay Muted After Disconnecting"), settings.StayMuted, v => { settings.StayMuted = v; settings.Save(); UpdateCapture(); });
        var login = Check(L.T("Open at Sign-in"), Settings.LaunchAtLogin, v => Settings.LaunchAtLogin = v);
        var updates = Check(L.T("Check for Updates Automatically"), settings.CheckUpdates, v => { settings.CheckUpdates = v; settings.Save(); WatchForUpdates(); });
        updateLink.LinkClicked += (_, _) => OpenUpdate();
        updateItem.Click += (_, _) => OpenUpdate();
        var host = new TextBox { Width = 300, PlaceholderText = L.T("Can't find a device? Enter its IP address; separate several with commas"), Text = settings.Host };
        host.TextChanged += (_, _) => { client!.Host = settings.Host = host.Text; };
        host.Leave += (_, _) => settings.Save();
        var nameLabel = new Label { Text = L.T("Name Shown on Devices"), AutoSize = true, Margin = new Padding(3, 8, 3, 0) };
        var name = new TextBox { Width = 300, PlaceholderText = Environment.MachineName, Text = settings.Name };
        name.TextChanged += (_, _) =>
        {
            settings.Name = name.Text;
            SetPairing(pairing with { Name = settings.DisplayName });
        };
        name.Leave += (_, _) => settings.Save();
        var copy = new Button { Text = L.T("Copy Pairing Link"), AutoSize = true };
        copy.Click += (_, _) => Clipboard.SetText(pairing.Url);
        var reset = new Button { Text = L.T("Reset Pairing Code…"), AutoSize = true };
        reset.Click += (_, _) =>
        {
            if (MessageBox.Show(this, L.T("All paired iPhones and iPads will be disconnected and must scan the new QR code to receive again. Use this if the code has leaked."),
                    L.T("Reset Pairing Code?"), MessageBoxButtons.OKCancel, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.OK) return;
            SetPairing(pairing.Rekeyed());
            Settings.SaveIdentity(pairing);
        };
        var buttons = new FlowLayoutPanel { AutoSize = true, Margin = Padding.Empty };
        buttons.Controls.AddRange([copy, reset]);
        var hint = new Label { Text = L.T("Scan with SoundBridge on your iPhone or iPad. Only let people you trust scan it: they can hear this computer."), AutoSize = true, MaximumSize = new Size(300, 0) };
        var version = new Label { Text = AppVersion, AutoSize = true, ForeColor = SystemColors.GrayText, Margin = new Padding(3, 8, 3, 0) };
        var panel = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, Padding = new Padding(16) };
        panel.Controls.AddRange([title, detail, level, updateLink, devices, several, sync, sending, mute, stay, login, updates, nameLabel, name, code, hint, buttons, host, version]);
        Controls.Add(panel);

        var menu = new ContextMenuStrip();
        menu.Items.Add(updateItem);
        menu.Items.Add(L.T("Open"), null, (_, _) => Reveal());
        menu.Items.Add(L.T("Quit"), null, (_, _) => Quit());
        tray = new NotifyIcon { Icon = new Icon(Icon!, SystemInformation.SmallIconSize), Text = "SoundBridge", ContextMenuStrip = menu, Visible = true };
        tray.DoubleClick += (_, _) => Reveal();

        client = new SenderClient(pairing, AppVersion) { Host = settings.Host };
        client.SetExcluded(settings.Excluded);
        client.SetSync(settings.Sync);
        sync.Checked = settings.Sync;
        sync.CheckedChanged += (_, _) => { settings.Sync = sync.Checked; settings.Save(); client.SetSync(sync.Checked); };
        capture = new LoopbackCapture((pcm, n, p) => { client.SendPcm(pcm.AsSpan(0, n)); if (p > peak) peak = p; });
        capture.Failed += () => Ui(Recapture);
        watcher = new DeviceWatcher(() => Ui(Recapture));
        client.StateChanged += s => Ui(() => { state = s; UpdateCapture(); Render(); });
        sending.CheckedChanged += (_, _) => { UpdateCapture(); Render(); };
        timer.Tick += (_, _) =>
        {
            level.Value = (int)(Math.Sqrt(Math.Min(1, peak)) * 100);
            peak = 0;
            if (retryAt != 0 && Environment.TickCount64 > retryAt) UpdateCapture();
        };
        timer.Start();
        ShowCode();
        Render();
        client.Start();
        WatchForUpdates();
    }

    /// Checks right away, then daily; after a failure (no internet yet) again in an hour.
    async void WatchForUpdates()
    {
        updateStop?.Cancel();
        ShowUpdate(null);
        if (!settings.CheckUpdates) return;
        var stop = (updateStop = new()).Token;
        var current = typeof(MainWindow).Assembly.GetName().Version!;
        try
        {
            while (true)
            {
                var wait = TimeSpan.FromDays(1);
                try
                {
                    var found = await Task.Run(() => BTMix.Update.Check(current, stop), stop);
                    stop.ThrowIfCancellationRequested();
                    Ui(() => { if (!stop.IsCancellationRequested) ShowUpdate(found); });
                }
                catch (Exception) when (!stop.IsCancellationRequested) { wait = TimeSpan.FromHours(1); }
                await Task.Delay(wait, stop);
            }
        }
        catch (Exception) when (stop.IsCancellationRequested) { }
    }

    void ShowUpdate(Update? u)
    {
        if (updating) return;
        if (u != update) updateFailed = false;
        update = u;
        RenderUpdate();
    }

    void RenderUpdate()
    {
        updateLink.Visible = updateItem.Visible = update != null;
        updateLink.Enabled = updateItem.Enabled = !updating;
        if (update is { } u)
            updateLink.Text = updateItem.Text = updating ? L.T("Updating…")
                : updateFailed ? L.T("Couldn't update automatically. Download it…") : L.T("Version {0} is available. Update now", u.Version);
    }

    /// Downloads the new version, swaps it in and restarts. If that fails, the link leads to the download page instead.
    async void OpenUpdate()
    {
        if (update is not { } u || updating) return;
        if (!updateFailed)
        {
            updating = true;
            RenderUpdate();
            try
            {
                await Task.Run(() => u.Install(Environment.ProcessPath!, Settings.UpdateFolder));
                if (!exiting) Quit();
                return;
            }
            catch (Exception) { updateFailed = true; }
            updating = false;
            if (!exiting) RenderUpdate();
            return;
        }
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(u.Page) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception) { }  // no browser set up
    }

    readonly PictureBox code = new() { Size = new Size(300, 300), SizeMode = PictureBoxSizeMode.Zoom };

    void SetPairing(Pairing p)
    {
        pairing = p;
        client.SetPairing(p);
        ShowCode();
    }

    void ShowCode()
    {
        using var qr = QRCodeGenerator.GenerateQrCode(pairing.Url, QRCodeGenerator.ECCLevel.M);
        var old = code.Image;
        code.Image = Image.FromStream(new MemoryStream(new PngByteQRCode(qr).GetGraphic(8)));
        old?.Dispose();
    }

    static CheckBox Check(string text, bool value, Action<bool> set)
    {
        var c = new CheckBox { Text = text, AutoSize = true, Checked = value };
        c.CheckedChanged += (_, _) => set(c.Checked);
        return c;
    }

    void Ui(Action a) { if (!exiting && IsHandleCreated) BeginInvoke(a); }
    void Recapture() { capture.Stop(); UpdateCapture(); }

    /// Capture stays on while connected even if the phone switched this source off,
    /// so that the switch does not turn the PC's speakers back on.
    void UpdateCapture()
    {
        retryAt = 0;
        var want = sending.Checked && (state.Receivers.Any(r => r.Selected) || settings.StayMuted && capture.Running);
        if (want == capture.Running) return;
        if (!want) { capture.Stop(); return; }
        try { capture.Start(settings.MuteLocal); }
        catch (Exception e)
        {
            detail.Text = L.T("Can't capture sound: {0}", e.Message);
            retryAt = Environment.TickCount64 + 3000;
        }
    }

    void Render()
    {
        var rs = state.Receivers;
        var on = rs.Where(r => r.Sending).ToList();
        title.Text = rs.Count == 0 ? (state.Unpaired > 0 ? L.T("Waiting to Pair") : L.T("Looking for iPhone / iPad"))
            : !sending.Checked ? L.T("Sending Paused")
            : on.Count == 0 ? L.T("Not Sending")
            : on.Count == 1 ? L.T("Sending to {0}", on[0].Name) : L.T("Sending to {0} devices", on.Count);
        detail.Text = rs.Count == 0
            ? (state.Unpaired > 0 ? L.T("Device found. Scan the QR code below with it.") : L.T("Open SoundBridge on your iPhone or iPad and join the same network."))
            : (rs.All(r => r.Selected) ? L.T("Check the devices to send to") : L.T("Unchecked devices get no sound"))
              + (state.Unpaired > 0 ? " · " + L.T("{0} more not paired", state.Unpaired) : "");
        RenderDevices();
        var t = "SoundBridge - " + title.Text;
        tray.Text = t.Length > 63 ? t[..63] : t;
    }

    void RenderDevices()
    {
        devices.SuspendLayout();
        tip.RemoveAll();
        devices.Controls.Clear();
        foreach (var r in state.Receivers)
        {
            var status = !r.Selected ? L.T("Not sending") : !r.Enabled ? L.T("Turned off on the device") : L.T("Buffer {0:0} ms · Lost {1}", r.BufferMs, r.Lost);
            var c = new CheckBox { Text = $"{r.Name}    {status}", AutoSize = true, Checked = r.Selected };
            var id = r.Id;
            c.CheckedChanged += (_, _) =>
            {
                if (c.Checked) settings.Excluded.Remove(id); else if (!settings.Excluded.Contains(id)) settings.Excluded.Add(id);
                settings.Save();
                client.SetExcluded(settings.Excluded);
            };
            if (r.Version is { } v) tip.SetToolTip(c, L.T("App version {0}", v));
            devices.Controls.Add(c);
        }
        devices.Visible = state.Receivers.Count > 0;
        several.Visible = state.Receivers.Count == 1;
        sync.Visible = state.Receivers.Count > 1;
        devices.ResumeLayout();
    }

    void Reveal() { Show(); WindowState = FormWindowState.Normal; Activate(); }

    void Quit()
    {
        exiting = true;
        updateStop?.Cancel();
        timer.Stop();
        tray.Visible = false;
        capture.Dispose();
        watcher.Dispose();
        client.Dispose();
        Application.Exit();
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (e.CloseReason == CloseReason.UserClosing && !exiting) { e.Cancel = true; Hide(); }
        else if (!exiting) Quit();  // logging off: undo the mute
        base.OnFormClosing(e);
    }
}
