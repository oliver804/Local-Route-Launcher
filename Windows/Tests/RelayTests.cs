using System.Net;
using System.Net.Sockets;
using System.Text;
using LocalRouteLauncher;

internal static class RelayTests
{
    public static async Task Run()
    {
        using var timer = new CancellationTokenSource(TimeSpan.FromSeconds(12));
        var token = timer.Token;
        using var left = new TcpListener(IPAddress.Loopback, 0);
        using var right = new TcpListener(IPAddress.Loopback, 0);
        left.Start(); right.Start();
        ProxyEndpoint Address(TcpListener listener, bool tls = false) =>
            new("127.0.0.1", ((IPEndPoint)listener.LocalEndpoint).Port.ToString(), tls);
        var first = new ConnectRelay(Address(left));
        using var second = new ConnectRelay(Address(right));
        async Task<TcpClient> Open(ConnectRelay relay, string password, string domain)
        {
            var client = new TcpClient();
            await client.ConnectAsync(IPAddress.Loopback, relay.Port, token);
            var auth = Convert.ToBase64String(Encoding.ASCII.GetBytes("lrl:" + password));
            await client.GetStream().WriteAsync(Encoding.ASCII.GetBytes(
                $"CONNECT {domain}:443 HTTP/1.1\r\nHost: {domain}:443\r\nProxy-Authorization: Basic {auth}\r\n\r\n"), token);
            return client;
        }
        async Task<TcpClient> Accept(TcpListener listener, string domain)
        {
            var peer = await listener.AcceptTcpClientAsync(token);
            var reader = new StreamReader(peer.GetStream(), Encoding.ASCII, false, 1024, leaveOpen: true);
            if (await reader.ReadLineAsync(token) != $"CONNECT {domain}:443 HTTP/1.1" ||
                await reader.ReadLineAsync(token) != $"Host: {domain}:443" || await reader.ReadLineAsync(token) != "")
                throw new Exception("Wrong route or leaked local credentials");
            await peer.GetStream().WriteAsync("HTTP/1.1 200 OK\r\n\r\n"u8.ToArray(), token);
            return peer;
        }
        async Task Expect(TcpClient client, string text)
        {
            var buffer = new byte[text.Length];
            await client.GetStream().ReadExactlyAsync(buffer, token);
            if (Encoding.ASCII.GetString(buffer) != text) throw new Exception("Unexpected tunnel response");
        }
        using var rejected = await Open(first, second.Password, "wrong.example");
        if (await rejected.GetStream().ReadAsync(new byte[1], token) != 0 || left.Pending())
            throw new Exception("Cross-app credentials accepted");
        using var one = await Open(first, first.Password, "one.example");
        using var two = await Open(second, second.Password, "two.example");
        using var a = await Accept(left, "one.example");
        using var b = await Accept(right, "two.example");
        await Expect(one, "HTTP/1.1 200 Connection Established\r\n\r\n");
        await Expect(two, "HTTP/1.1 200 Connection Established\r\n\r\n");
        if (first.Tunnels != 1 || second.Tunnels != 1) throw new Exception("Wrong tunnel count");
        first.Dispose();
        await two.GetStream().WriteAsync("hello"u8.ToArray(), token);
        await Expect(b, "hello");
        await b.GetStream().WriteAsync("reply"u8.ToArray(), token);
        await Expect(two, "reply");

        using var secure = new ConnectRelay(Address(left, true));
        using var tlsClient = await Open(secure, secure.Password, "secure.example");
        using var tlsServer = await left.AcceptTcpClientAsync(token);
        var hello = new byte[3];
        await tlsServer.GetStream().ReadExactlyAsync(hello, token);
        if (hello[0] != 22 || hello[1] != 3) throw new Exception("HTTPS upstream did not use TLS");
        tlsServer.Close();
        if (await tlsClient.GetStream().ReadAsync(new byte[1], token) != 0 || secure.Tunnels != 0 || left.Pending())
            throw new Exception("TLS failure fell back to plaintext");
        Console.WriteLine("PASS: independent CONNECT routes, authentication, stop isolation, TLS fail-closed");
    }
}
