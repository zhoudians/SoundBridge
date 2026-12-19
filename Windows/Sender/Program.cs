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
    readonly Pairing pairing = Settings.Identity();
    readonly SenderClient client;
    readonly LoopbackCapture capture;
    readonly DeviceWatcher watcher;
    readonly NotifyIcon tray;
    readonly System.Windows.Forms.Timer timer = new() { Interval = 100 };
    readonly Label title = new() { AutoSize = true, Font = new Font("Microsoft YaHei UI", 12, FontStyle.Bold) };
    readonly Label detail = new() { AutoSize = true, MaximumSize = new Size(300, 0), ForeColor = SystemColors.GrayText };
    readonly ProgressBar level = new() { Width = 300, Height = 8, Style = ProgressBarStyle.Continuous };
    readonly CheckBox sending = new() { Text = "发送声音", AutoSize = true, Checked = true };
    SenderState state = new(Link.Searching);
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

        var mute = Check("发送时让这台电脑静音", settings.MuteLocal, v => { settings.MuteLocal = v; settings.Save(); capture!.Stop(); UpdateCapture(); });
        var stay = Check("断开后保持静音", settings.StayMuted, v => { settings.StayMuted = v; settings.Save(); UpdateCapture(); });
        var login = Check("登录时启动", Settings.LaunchAtLogin, v => Settings.LaunchAtLogin = v);
        var host = new TextBox { Width = 300, PlaceholderText = "找不到 iPhone？在此输入它的 IP 地址", Text = settings.Host };
        host.TextChanged += (_, _) => { client!.Host = settings.Host = host.Text; };
        host.Leave += (_, _) => settings.Save();
        var copy = new Button { Text = "复制配对链接", AutoSize = true };
        copy.Click += (_, _) => Clipboard.SetText(pairing.Url);
        using var qr = QRCodeGenerator.GenerateQrCode(pairing.Url, QRCodeGenerator.ECCLevel.M);
        var code = new PictureBox
        {
            Size = new Size(300, 300), SizeMode = PictureBoxSizeMode.Zoom,
            Image = Image.FromStream(new MemoryStream(new PngByteQRCode(qr).GetGraphic(8))),
        };
        var hint = new Label { Text = "在 iPhone 的 BTMix 中扫描。此码等同密码，请勿外传。", AutoSize = true, MaximumSize = new Size(300, 0) };
        var panel = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, Padding = new Padding(16) };
        panel.Controls.AddRange([title, detail, level, sending, mute, stay, login, code, hint, copy, host]);
        Controls.Add(panel);

        var menu = new ContextMenuStrip();
        menu.Items.Add("打开", null, (_, _) => Reveal());
        menu.Items.Add("退出", null, (_, _) => Quit());
        tray = new NotifyIcon { Icon = new Icon(Icon!, SystemInformation.SmallIconSize), Text = "BTMix", ContextMenuStrip = menu, Visible = true };
        tray.DoubleClick += (_, _) => Reveal();

        client = new SenderClient(pairing) { Host = settings.Host };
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
        Render();
        client.Start();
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
        var want = sending.Checked && (state.Link == Link.Connected || settings.StayMuted && capture.Running);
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
        (title.Text, detail.Text) = state.Link switch
        {
            Link.Searching => ("正在查找 iPhone", "请在 iPhone 上打开 BTMix，并连接同一局域网"),
            Link.NotPaired => ("等待配对", "找到了 iPhone，请扫描下面的二维码"),
            _ => (!sending.Checked ? "已暂停发送" : state.Enabled ? $"正在发送到 {state.Receiver}" : $"{state.Receiver} 已关闭此来源",
                $"缓冲 {state.BufferMs:0} ms · 丢包 {state.Lost}"),
        };
        var t = "BTMix - " + title.Text;
        tray.Text = t.Length > 63 ? t[..63] : t;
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
