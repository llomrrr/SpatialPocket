using System.ComponentModel;
using System.IO;
using System.Net.NetworkInformation;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using QRCoder;

namespace DeepIn;

public partial class MainWindow : Window
{
    readonly Streamer streamer;
    string? shownIp;

    public event Action? HiddenToTray;

    internal MainWindow(Streamer streamer)
    {
        this.streamer = streamer;
        InitializeComponent();
        // An .ico used directly shows its first, smallest picture.
        Logo.Source = BitmapDecoder.Create(new Uri("pack://application:,,,/DeepIn.ico"), BitmapCreateOptions.None, BitmapCacheOption.OnLoad)
            .Frames.MaxBy(f => f.PixelWidth);
        streamer.Changed += () => Dispatcher.BeginInvoke(Refresh);
        // The app can sit in the tray for days; a new network means a new address, so a new code.
        NetworkChange.NetworkAddressChanged += (_, _) => Dispatcher.BeginInvoke(Refresh);
        Refresh();
    }

    void Refresh()
    {
        var ip = Streamer.LanIp();
        if (ip != shownIp || Qr.Source == null && ip != null)
        {
            shownIp = ip;
            Qr.Source = ip == null ? null : MakeQr(streamer.PairingLink(ip));
        }
        Address.Text = ip == null ? "Not connected. Join the same Wi-Fi as your iPhone." : $"{ip}:{Streamer.Port}";

        Status.Text = streamer.Detail;
        Dot.Fill = new SolidColorBrush(streamer.State switch
        {
            StreamState.Streaming => Color.FromRgb(0x5C, 0xE0, 0x8A),
            StreamState.Waiting => Color.FromRgb(0x6F, 0xDC, 0xFF),
            StreamState.Error => Color.FromRgb(0xFF, 0x7A, 0x6B),
            _ => Color.FromArgb(0x80, 0xFF, 0xFF, 0xFF),
        });
        QrCard.Opacity = streamer.IsOn ? 1 : 0.25; // scanning is pointless while paused
        Toggle.Content = streamer.IsOn ? "Pause" : "Start";
    }

    static BitmapImage MakeQr(string text)
    {
        using var gen = new QRCodeGenerator();
        using var data = gen.CreateQrCode(text, QRCodeGenerator.ECCLevel.M);
        var img = new BitmapImage();
        img.BeginInit();
        img.CacheOption = BitmapCacheOption.OnLoad;
        img.StreamSource = new MemoryStream(new PngByteQRCode(data).GetGraphic(12));
        img.EndInit();
        return img;
    }

    void Toggle_Click(object sender, RoutedEventArgs e)
    {
        if (streamer.IsOn) streamer.Pause(); else _ = streamer.StartAsync();
    }

    void HideToTray()
    {
        Hide();
        HiddenToTray?.Invoke();
    }

    protected override void OnStateChanged(EventArgs e)
    {
        base.OnStateChanged(e);
        if (WindowState == WindowState.Minimized) HideToTray();
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        base.OnClosing(e);
        if (Application.Current.Dispatcher.HasShutdownStarted) return;
        e.Cancel = true;
        HideToTray();
    }
}
