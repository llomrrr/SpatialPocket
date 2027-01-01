// Streams this PC's screen to the DeepIn iPhone app as raw H.264 (Annex-B) over LAN TCP.
// Broadcast only: no remote control. One phone at a time, gated by a random per-launch token carried in the QR code.
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;

namespace DeepIn;

enum StreamState { Preparing, Paused, Waiting, Streaming, Error }

sealed class Streamer
{
    public const int Port = 7070;

    // shortcut: captures at native resolution (no scaling), so a 4K/HiDPI monitor on the libx264 fallback will lag; add a scale filter if that bites.
    const string Input = "-hide_banner -loglevel error -fflags nobuffer -f lavfi -i ddagrab=output_idx=0:framerate=60";
    // dump_extra repeats SPS/PPS on every keyframe so the phone can join (or rejoin) mid-stream.
    const string Output = "-bsf:v dump_extra -flush_packets 1 -f h264 -";

    // Fastest first; the first one this PC's GPU/driver actually runs wins. B-frames off = no reorder delay.
    static readonly string[] Encoders =
    {
        "-c:v h264_nvenc -preset p1 -tune ull -zerolatency 1 -rc cbr -b:v 15M -bf 0 -g 120",
        "-c:v h264_amf -usage ultralowlatency -quality speed -rc cbr -b:v 15M -bf 0 -g 120",
        "-vf hwmap=derive_device=qsv,format=qsv -c:v h264_qsv -preset veryfast -low_delay_brc 1 -b:v 15M -bf 0 -g 120",
        "-vf hwdownload,format=bgra -c:v libx264 -preset ultrafast -tune zerolatency -pix_fmt yuv420p -b:v 15M -bf 0 -g 120",
    };

    readonly string token = Convert.ToHexString(RandomNumberGenerator.GetBytes(6)).ToLowerInvariant();
    string? ffmpeg, encoder;
    TcpListener? listener;
    CancellationTokenSource? relay; // the phone being served right now
    Process? child;
    bool wanted; // false while paused

    public StreamState State { get; private set; } = StreamState.Paused;
    public string Detail { get; private set; } = "";
    /// Raised on any thread.
    public event Action? Changed;

    public bool IsOn => wanted;
    public string PairingLink(string ip) => $"sppc://{ip}:{Port}?k={token}";

    void Set(StreamState state, string detail)
    {
        State = state;
        Detail = detail;
        Changed?.Invoke();
    }

    public async Task StartAsync()
    {
        if (wanted) return;
        wanted = true;
        if (encoder == null)
        {
            Set(StreamState.Preparing, "Checking your graphics card…");
            ffmpeg = FindFfmpeg();
            if (ffmpeg == null) { Fail("ffmpeg.exe is missing. Put it next to DeepIn.exe, then press Start."); return; }
            encoder = await Task.Run(() => Encoders.FirstOrDefault(e => Probe(ffmpeg, e)));
            if (encoder == null) { Fail("No video encoder worked. DeepIn needs ffmpeg 6.1 or newer."); return; }
            if (!wanted) return; // paused meanwhile
        }

        var l = new TcpListener(IPAddress.Any, Port);
        try { l.Start(); }
        catch (SocketException) { Fail($"Port {Port} is used by another app. Close it, then press Start."); return; }
        listener = l;
        Set(StreamState.Waiting, "Waiting for your iPhone");
        _ = AcceptLoop(l);
    }

    void Fail(string why)
    {
        wanted = false;
        Set(StreamState.Error, why);
    }

    /// The phone keeps retrying by itself, so Start picks up where Pause left off.
    public void Pause()
    {
        wanted = false;
        listener?.Stop();
        listener = null;
        relay?.Cancel();
        try { child?.Kill(); } catch (InvalidOperationException) { } // already gone
        Set(StreamState.Paused, "Paused");
    }

    async Task AcceptLoop(TcpListener l)
    {
        while (true)
        {
            TcpClient client;
            try { client = await l.AcceptTcpClientAsync(); }
            catch (Exception e) when (e is SocketException or ObjectDisposedException) { return; } // paused
            _ = Serve(client);
        }
    }

    async Task Serve(TcpClient client)
    {
        using (client)
        {
            client.NoDelay = true;
            var net = client.GetStream();
            if (!await TokenOk(net, token) || !wanted) return;

            // Newest phone wins: after a Wi-Fi drop the old connection can look alive for a long time.
            var mine = new CancellationTokenSource();
            Interlocked.Exchange(ref relay, mine)?.Cancel();
            var name = (client.Client.RemoteEndPoint as IPEndPoint)?.Address.MapToIPv4().ToString();
            Set(StreamState.Streaming, $"Streaming to {name}");
            await Relay(net, mine.Token);
            if (Interlocked.CompareExchange(ref relay, null, mine) == mine && wanted)
                Set(StreamState.Waiting, "Waiting for your iPhone");
        }
    }

    async Task Relay(NetworkStream net, CancellationToken stop)
    {
        using var p = Process.Start(new ProcessStartInfo(ffmpeg!, $"{Input} {encoder} {Output}")
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
        })!;
        child = p;
        _ = p.StandardError.ReadToEndAsync(CancellationToken.None); // drain so ffmpeg never blocks on a full stderr pipe
        try { await p.StandardOutput.BaseStream.CopyToAsync(net, 64 * 1024, stop); }
        catch (Exception e) when (e is IOException or OperationCanceledException or ObjectDisposedException) { } // phone left, or paused
        finally
        {
            if (child == p) child = null;
            if (!p.HasExited) p.Kill();
        }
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
        _ = p.StandardError.ReadToEndAsync();
        if (!p.WaitForExit(10_000)) { p.Kill(); return false; }
        return p.ExitCode == 0;
    }

    /// IPv4 of the interface that routes outward (the Wi-Fi/LAN one), or null when offline. UDP connect sends no packet.
    public static string? LanIp()
    {
        try
        {
            using var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            s.Connect("8.8.8.8", 65530);
            return ((IPEndPoint)s.LocalEndPoint!).Address.ToString();
        }
        catch (SocketException) { return null; }
    }
}
