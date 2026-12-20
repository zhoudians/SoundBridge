using QRCoder;

namespace BTMix.Sender;

static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        using var single = new Mutex(true, @"Local\BTMixSender", out var first);
        if (!first) { MessageBox.Show("BTMix 已在运行，请查看任务栏右侧的托盘图标。", "BTMix"); return; }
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
    readonly Label title = new() { AutoSize = true, Font = new Font("Microsoft YaHei UI", 12, FontStyle.Bold) };
    readonly Label detail = new() { AutoSize = true, MaximumSize = new Size(300, 0), ForeColor = SystemColors.GrayText };
    readonly ProgressBar level = new() { Width = 300, Height = 8, Style = ProgressBarStyle.Continuous };
    readonly CheckBox sending = new() { Text = "发送声音", AutoSize = true, Checked = true };
    /// One checkbox per connected iPhone / iPad.
    readonly FlowLayoutPanel devices = new() { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, Margin = new Padding(0, 4, 0, 4) };
    SenderState state = SenderState.Empty;
    float peak;
    long retryAt;
    bool exiting;

    public MainWindow()
    {
        Text = "BTMix 发送端";
        using (var s = typeof(MainWindow).Assembly.GetManifestResourceStream("icon.ico")!) Icon = new Icon(s);
        Font = new Font("Microsoft YaHei UI", 9);
        AutoScaleMode = AutoScaleMode.Dpi;
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        StartPosition = FormStartPosition.CenterScreen;

        pairing = Settings.Identity(settings.DisplayName);
        var mute = Check("发送时让这台电脑静音", settings.MuteLocal, v => { settings.MuteLocal = v; settings.Save(); capture!.Stop(); UpdateCapture(); });
        var stay = Check("断开后保持静音", settings.StayMuted, v => { settings.StayMuted = v; settings.Save(); UpdateCapture(); });
        var login = Check("登录时启动", Settings.LaunchAtLogin, v => Settings.LaunchAtLogin = v);
        var host = new TextBox { Width = 300, PlaceholderText = "找不到设备？输入 IP 地址，多台用逗号分隔", Text = settings.Host };
        host.TextChanged += (_, _) => { client!.Host = settings.Host = host.Text; };
        host.Leave += (_, _) => settings.Save();
        var nameLabel = new Label { Text = "在 iPhone 上显示为", AutoSize = true, Margin = new Padding(3, 8, 3, 0) };
        var name = new TextBox { Width = 300, PlaceholderText = Environment.MachineName, Text = settings.Name };
        name.TextChanged += (_, _) =>
        {
            settings.Name = name.Text;
            SetPairing(pairing with { Name = settings.DisplayName });
        };
        name.Leave += (_, _) => settings.Save();
        var copy = new Button { Text = "复制配对链接", AutoSize = true };
        copy.Click += (_, _) => Clipboard.SetText(pairing.Url);
        var reset = new Button { Text = "重置配对码…", AutoSize = true };
        reset.Click += (_, _) =>
        {
            if (MessageBox.Show(this, "已配对的 iPhone / iPad 都会断开，要重新扫描新的二维码才能继续接收。配对码泄露时使用。",
                    "重置配对码？", MessageBoxButtons.OKCancel, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.OK) return;
            SetPairing(pairing.Rekeyed());
            Settings.SaveIdentity(pairing);
        };
        var buttons = new FlowLayoutPanel { AutoSize = true, Margin = Padding.Empty };
        buttons.Controls.AddRange([copy, reset]);
        var hint = new Label { Text = "在 iPhone 的 BTMix 中扫描。此码等同密码，请勿外传。", AutoSize = true, MaximumSize = new Size(300, 0) };
        var panel = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, Padding = new Padding(16) };
        panel.Controls.AddRange([title, detail, level, devices, sending, mute, stay, login, nameLabel, name, code, hint, buttons, host]);
        Controls.Add(panel);

        var menu = new ContextMenuStrip();
        menu.Items.Add("打开", null, (_, _) => Reveal());
        menu.Items.Add("退出", null, (_, _) => Quit());
        tray = new NotifyIcon { Icon = new Icon(Icon!, SystemInformation.SmallIconSize), Text = "BTMix", ContextMenuStrip = menu, Visible = true };
        tray.DoubleClick += (_, _) => Reveal();

        client = new SenderClient(pairing) { Host = settings.Host };
        client.SetExcluded(settings.Excluded);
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
            detail.Text = $"无法采集声音：{e.Message}";
            retryAt = Environment.TickCount64 + 3000;
        }
    }

    void Render()
    {
        var rs = state.Receivers;
        var on = rs.Where(r => r.Sending).ToList();
        title.Text = rs.Count == 0 ? (state.Unpaired > 0 ? "等待配对" : "正在查找 iPhone / iPad")
            : !sending.Checked ? "已暂停发送"
            : on.Count == 0 ? "没有在发送"
            : on.Count == 1 ? $"正在发送到 {on[0].Name}" : $"正在发送到 {on.Count} 台设备";
        detail.Text = rs.Count == 0
            ? (state.Unpaired > 0 ? "找到了设备，请用它扫描下面的二维码" : "请在 iPhone 或 iPad 上打开 BTMix，并连接同一局域网")
            : (rs.All(r => r.Selected) ? "勾选要发送的设备" : "未勾选的设备收不到声音")
              + (state.Unpaired > 0 ? $" · 另有 {state.Unpaired} 台未配对" : "");
        RenderDevices();
        var t = "BTMix - " + title.Text;
        tray.Text = t.Length > 63 ? t[..63] : t;
    }

    void RenderDevices()
    {
        devices.SuspendLayout();
        devices.Controls.Clear();
        foreach (var r in state.Receivers)
        {
            var status = !r.Selected ? "不发送" : !r.Enabled ? "对方已关闭此来源" : $"缓冲 {r.BufferMs:0} ms · 丢包 {r.Lost}";
            var c = new CheckBox { Text = $"{r.Name}    {status}", AutoSize = true, Checked = r.Selected };
            var id = r.Id;
            c.CheckedChanged += (_, _) =>
            {
                if (c.Checked) settings.Excluded.Remove(id); else if (!settings.Excluded.Contains(id)) settings.Excluded.Add(id);
                settings.Save();
                client.SetExcluded(settings.Excluded);
            };
            devices.Controls.Add(c);
        }
        devices.Visible = state.Receivers.Count > 0;
        devices.ResumeLayout();
    }

    void Reveal() { Show(); WindowState = FormWindowState.Normal; Activate(); }

    void Quit()
    {
        exiting = true;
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
