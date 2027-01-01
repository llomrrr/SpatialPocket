using System.Windows;
using Forms = System.Windows.Forms;

namespace DeepIn;

/// Owns the tray icon: the app lives there, and the window is just a view that comes and goes.
public partial class App : Application
{
    readonly Streamer streamer = new();
    Forms.NotifyIcon? tray;
    MainWindow? window;
    Mutex? single;
    bool hinted;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        // Opening DeepIn again while it sits in the tray brings its window back instead of starting a second copy.
        var show = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\DeepIn.PC.Show");
        single = new Mutex(true, @"Local\DeepIn.PC", out var first);
        if (!first) { show.Set(); Shutdown(); return; }
        ThreadPool.RegisterWaitForSingleObject(show, (_, _) => Dispatcher.BeginInvoke(ShowWindow), null, Timeout.Infinite, false);

        window = new MainWindow(streamer);
        window.HiddenToTray += () =>
        {
            if (hinted) return;
            hinted = true;
            tray?.ShowBalloonTip(4000, "DeepIn is still running", "Your screen keeps streaming. Right-click this icon for options.", Forms.ToolTipIcon.None);
        };
        BuildTray();
        window.Show();
        _ = streamer.StartAsync();
    }

    void BuildTray()
    {
        Forms.Application.SetColorMode(Forms.SystemColorMode.Dark);
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("Show / QR Code", null, (_, _) => ShowWindow());
        var toggle = menu.Items.Add("Pause Stream", null, (_, _) => ToggleStream());
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("Exit", null, (_, _) => Quit());
        foreach (Forms.ToolStripItem item in menu.Items) item.ForeColor = System.Drawing.Color.White; // the dark theme's grey reads as disabled

        using var ico = GetResourceStream(new Uri("DeepIn.ico", UriKind.Relative)).Stream;
        tray = new Forms.NotifyIcon
        {
            Icon = new System.Drawing.Icon(ico, Forms.SystemInformation.SmallIconSize),
            Text = "DeepIn",
            ContextMenuStrip = menu,
            Visible = true,
        };
        tray.MouseClick += (_, a) => { if (a.Button == Forms.MouseButtons.Left) ShowWindow(); };

        streamer.Changed += () => Dispatcher.BeginInvoke(() =>
        {
            if (tray == null) return;
            toggle.Text = streamer.IsOn ? "Pause Stream" : "Start Stream";
            var text = $"DeepIn: {streamer.Detail}";
            tray.Text = text.Length > 120 ? text[..120] : text; // Windows rejects tooltips over 127 characters
        });
    }

    void ToggleStream()
    {
        if (streamer.IsOn) streamer.Pause(); else _ = streamer.StartAsync();
    }

    void ShowWindow()
    {
        if (window == null) return;
        window.Show();
        window.WindowState = WindowState.Normal;
        window.Activate();
    }

    void Quit()
    {
        streamer.Pause();
        tray?.Dispose(); // otherwise a dead icon lingers until the mouse passes over it
        tray = null;
        Shutdown();
    }

    protected override void OnSessionEnding(SessionEndingCancelEventArgs e)
    {
        base.OnSessionEnding(e);
        Quit();
    }
}
