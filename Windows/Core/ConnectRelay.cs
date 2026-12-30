using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Text;

namespace LocalRouteLauncher;

// ProxyBridge speaks HTTP CONNECT. A per-app, authenticated loopback listener
// forwards CONNECT to the selected HTTP or TLS-validated HTTPS proxy only.
public sealed class ConnectRelay : IDisposable
{
    private readonly TcpListener listener = new(IPAddress.Loopback, 0);
    private readonly CancellationTokenSource stop = new();
    private readonly ProxyEndpoint upstream;
    private readonly string authorization;
    private long accepted;
    public long Tunnels => Interlocked.Read(ref accepted);
    public int Port { get; }
    public string Password { get; } = Convert.ToHexString(RandomNumberGenerator.GetBytes(24));

    public ConnectRelay(ProxyEndpoint upstream)
    {
        this.upstream = upstream;
        authorization = "Proxy-Authorization: Basic " + Convert.ToBase64String(Encoding.ASCII.GetBytes("lrl:" + Password));
        listener.Start(64);
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        _ = Accept(stop.Token);
    }

    private async Task Accept(CancellationToken token)
    {
        try
        {
            while (!token.IsCancellationRequested)
                _ = Handle(await listener.AcceptTcpClientAsync(token).ConfigureAwait(false), token);
        }
        catch (Exception ex) when (ex is SocketException or OperationCanceledException or ObjectDisposedException) { }
    }

    private static async Task<string[]> Header(Stream stream, CancellationToken token)
    {
        var data = new byte[8192];
        for (int i = 0; i < data.Length; i++)
        {
            if (await stream.ReadAsync(data.AsMemory(i, 1), token) == 0) break;
            if (i >= 3 && data.AsSpan(i - 3, 4).SequenceEqual("\r\n\r\n"u8))
                return Encoding.ASCII.GetString(data, 0, i - 3).Split("\r\n");
        }
        throw new IOException("Invalid proxy header");
    }

    private async Task Handle(TcpClient client, CancellationToken token)
    {
        using (client)
        using (var remote = new TcpClient())
        using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(token))
        try
        {
            timeout.CancelAfter(TimeSpan.FromSeconds(15));
            var ct = timeout.Token;
            var input = client.GetStream();
            var fields = await Header(input, ct);
            var request = fields[0].Split(' ');
            if (request.Length != 3 || request[0] != "CONNECT" || request[2] != "HTTP/1.1" ||
                !fields.Contains(authorization, StringComparer.Ordinal)) return;
            var split = request[1].LastIndexOf(':');
            if (split <= 0) return;
            var target = new ProxyEndpoint(request[1][..split], request[1][(split + 1)..]);
            await remote.ConnectAsync(upstream.Host, upstream.Port, ct);
            using var tls = upstream.Secure ? new SslStream(remote.GetStream()) : null;
            if (tls != null) await tls.AuthenticateAsClientAsync(new SslClientAuthenticationOptions { TargetHost = upstream.Host }, ct);
            Stream output = (Stream?)tls ?? remote.GetStream();
            var authority = target.Authority;
            await output.WriteAsync(Encoding.ASCII.GetBytes($"CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\n\r\n"), ct);
            var response = (await Header(output, ct))[0].Split(' ');
            if (response.Length < 2 || response[0] is not ("HTTP/1.0" or "HTTP/1.1") || response[1] != "200") return;
            await input.WriteAsync("HTTP/1.1 200 Connection Established\r\n\r\n"u8.ToArray(), ct);
            Interlocked.Increment(ref accepted);
            timeout.CancelAfter(Timeout.Infinite);
            var send = input.CopyToAsync(output, ct);
            var receive = output.CopyToAsync(input, ct);
            await Task.WhenAny(send, receive);
            timeout.Cancel();
            await Task.WhenAll(send, receive);
        }
        catch (Exception ex) when (ex is IOException or SocketException or AuthenticationException or OperationCanceledException
            or ObjectDisposedException or ArgumentException or InvalidOperationException) { }
    }

    public void Dispose()
    {
        stop.Cancel();
        listener.Stop();
        stop.Dispose();
    }
}
