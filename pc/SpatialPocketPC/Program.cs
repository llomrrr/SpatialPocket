// SpatialPocketPC: streams this PC's screen to the SpatialPocket iPhone app as raw H.264 (Annex-B) over LAN TCP.
// Broadcast only: no remote control. One phone at a time, gated by a random per-launch token carried in the QR code.
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using QRCoder;

const int Port = 7070;
// shortcut: captures at native resolution (no scaling), so a 4K/HiDPI monitor on the libx264 fallback will lag; add a scale filter if that bites.
const string Input = "-hide_banner -loglevel error -fflags nobuffer -f lavfi -i ddagrab=output_idx=0:framerate=60";
// dump_extra repeats SPS/PPS on every keyframe so the phone can join (or rejoin) mid-stream.
const string Output = "-bsf:v dump_extra -flush_packets 1 -f h264 -";

// Fastest first; the first one this PC's GPU/driver actually runs wins. B-frames off = no reorder delay.
string[] encoders =
{
    "-c:v h264_nvenc -preset p1 -tune ull -zerolatency 1 -rc cbr -b:v 15M -bf 0 -g 120",
    "-c:v h264_amf -usage ultralowlatency -quality speed -rc cbr -b:v 15M -bf 0 -g 120",
    "-vf hwmap=derive_device=qsv,format=qsv -c:v h264_qsv -preset veryfast -low_delay_brc 1 -b:v 15M -bf 0 -g 120",
    "-vf hwdownload,format=bgra -c:v libx264 -preset ultrafast -tune zerolatency -pix_fmt yuv420p -b:v 15M -bf 0 -g 120",
};

Console.Title = "SpatialPocket PC Share";
var ffmpeg = FindFfmpeg();
if (ffmpeg == null)
{
    Console.WriteLine("ffmpeg.exe not found. Put ffmpeg.exe (6.1 or newer) next to SpatialPocketPC.exe or on PATH, then run again.");
    Console.ReadLine();
    return 1;
}

Console.WriteLine("Checking which H.264 encoder works on this PC...");
var enc = encoders.FirstOrDefault(e => Probe(ffmpeg, e));
if (enc == null)
{
    Console.WriteLine("No encoder worked. Your ffmpeg needs ddagrab (ffmpeg 6.1+, Windows 10/11).");
    Console.ReadLine();
    return 1;
}
Console.WriteLine($"Encoder: {enc.Split("-c:v ")[1].Split(' ')[0]}");

string ip;
try { ip = LanIp(); }
catch (SocketException)
{
    Console.WriteLine("Not connected to a network. Join the same Wi-Fi as the iPhone and run again.");
    Console.ReadLine();
    return 1;
}

var token = Convert.ToHexString(RandomNumberGenerator.GetBytes(6)).ToLowerInvariant();
var url = $"sppc://{ip}:{Port}?k={token}";
var png = Path.Combine(Path.GetTempPath(), "SpatialPocketPC-qr.png");
using (var gen = new QRCodeGenerator())
using (var data = gen.CreateQrCode(url, QRCodeGenerator.ECCLevel.M))
    File.WriteAllBytes(png, new PngByteQRCode(data).GetGraphic(14));
Process.Start(new ProcessStartInfo(png) { UseShellExecute = true });

Console.WriteLine();
Console.WriteLine($"Ready on {ip}:{Port}");
Console.WriteLine($"Pairing link (also in the QR): {url}");
Console.WriteLine("On the iPhone: Settings > PC Share, then point the camera at the QR window.");
Console.WriteLine("(If Windows Firewall asks, allow Private networks.)");

var listener = new TcpListener(IPAddress.Any, Port);
listener.Start();
while (true)
{
    using var client = await listener.AcceptTcpClientAsync();
    client.NoDelay = true;
    var remote = client.Client.RemoteEndPoint;
    var net = client.GetStream();
    if (!await TokenOk(net, token))
    {
        Console.WriteLine($"Rejected {remote}: wrong token");
        continue;
    }
    Console.WriteLine($"Streaming to {remote}");
    await Relay(ffmpeg, enc, net);
    Console.WriteLine("Phone disconnected, waiting for it to reconnect...");
}

static string? FindFfmpeg()
{
    var local = Path.Combine(AppContext.BaseDirectory, "ffmpeg.exe");
    if (File.Exists(local)) return local;
    return (Environment.GetEnvironmentVariable("PATH") ?? "")
        .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
        .Select(d => Path.Combine(d.Trim('"'), "ffmpeg.exe"))
        .FirstOrDefault(File.Exists);
}

static bool Probe(string ffmpeg, string enc)
{
    using var p = Process.Start(new ProcessStartInfo(ffmpeg, $"{Input} {enc} -frames:v 5 -f null -")
    {
        UseShellExecute = false, CreateNoWindow = true, RedirectStandardError = true,
    })!;
    _ = p.StandardError.ReadToEndAsync(); // drain so ffmpeg never blocks on a full stderr pipe
    if (!p.WaitForExit(10_000)) { p.Kill(); return false; }
    return p.ExitCode == 0;
}

// Picks the IPv4 of the interface that routes outward (the Wi-Fi/LAN one). UDP connect sends no packet.
static string LanIp()
{
    using var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    s.Connect("8.8.8.8", 65530);
    return ((IPEndPoint)s.LocalEndPoint!).Address.ToString();
}

// Phone must send "<token>\n" within 5 s; anything else is dropped before a single screen byte leaves.
static async Task<bool> TokenOk(NetworkStream net, string token)
{
    using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(5));
    var buf = new byte[64];
    int n = 0;
    try
    {
        while (n < buf.Length)
        {
            if (await net.ReadAsync(buf.AsMemory(n, 1), cts.Token) == 0) return false;
            if (buf[n] == (byte)'\n') break;
            n++;
        }
    }
    catch (Exception e) when (e is OperationCanceledException or IOException) { return false; }
    return CryptographicOperations.FixedTimeEquals(buf.AsSpan(0, n), Encoding.ASCII.GetBytes(token));
}

static async Task Relay(string ffmpeg, string enc, NetworkStream net)
{
    using var p = Process.Start(new ProcessStartInfo(ffmpeg, $"{Input} {enc} {Output}")
    {
        UseShellExecute = false, CreateNoWindow = true,
        RedirectStandardOutput = true, RedirectStandardError = true,
    })!;
    p.ErrorDataReceived += (_, e) => { if (!string.IsNullOrEmpty(e.Data)) Console.WriteLine("ffmpeg: " + e.Data); };
    p.BeginErrorReadLine();
    try { await p.StandardOutput.BaseStream.CopyToAsync(net, 64 * 1024); }
    catch (IOException) { } // phone went away
    finally { if (!p.HasExited) p.Kill(); }
}
