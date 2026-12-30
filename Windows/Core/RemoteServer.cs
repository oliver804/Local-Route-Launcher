using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text.RegularExpressions;

namespace LocalRouteLauncher;

public sealed record RemoteServer(Guid Id, string Name, string Host, int SshPort, string User, string Fingerprint,
    string ProxyHost, int ProxyPort, string Allow, int? SocksPort, bool IpCertificate, string Version)
{
    public const string DefaultProxyPort = "7890";
    public ProxyEndpoint Endpoint => new(ProxyHost, ProxyPort.ToString(CultureInfo.InvariantCulture), secure: true);

    public static (string Host, int Port, string User) Address(string host, string port, string user)
    {
        var endpoint = new ProxyEndpoint(host, port);
        user = user.Trim();
        if (!Regex.IsMatch(user, @"\A[A-Za-z_][A-Za-z0-9_.-]{0,63}\z")) throw new ArgumentException("invalid-connection");
        return (endpoint.Host, endpoint.Port, user);
    }

    public static string AllowedSource(string text)
    {
        var parts = text.Trim().Split('/');
        if (parts.Length > 2 || !PlainIP(parts[0], out var ip)) throw new ArgumentException("invalid-configuration");
        var max = ip.AddressFamily == AddressFamily.InterNetwork ? 32 : 128;
        if (parts.Length == 1) return $"{ip}/{max}";
        if (!int.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out var prefix) || prefix < 1 || prefix > max)
            throw new ArgumentException("invalid-configuration");
        return $"{ip}/{prefix}";
    }

    public static RemoteServer Create(Guid id, string name, string host, string sshPort, string user, string fingerprint,
        string proxyHost, string proxyPort, string allow, string? socksPort, bool ipCertificate, string version = "")
    {
        var ssh = Address(host, sshPort, user);
        var proxy = new ProxyEndpoint(proxyHost, proxyPort, secure: true);
        int? socks = socksPort == null ? null : new ProxyEndpoint("localhost", socksPort).Port;
        var server = new RemoteServer(id, name.Trim(), ssh.Host, ssh.Port, ssh.User, fingerprint, proxy.Host, proxy.Port,
            AllowedSource(allow), socks, ipCertificate, version);
        server.Validate();
        return server;
    }

    public static RemoteServer Import(string name, (string Host, int Port, string User) ssh, string fingerprint, string[] events)
    {
        var records = events.Where(e => e.StartsWith("import:", StringComparison.Ordinal)).ToArray();
        var versions = events.Where(e => e.StartsWith("version:", StringComparison.Ordinal)).ToArray();
        if (!events.Contains("managed") || events.Contains("pending") || records.Length != 1 || versions.Length != 1 ||
            !Regex.IsMatch(versions[0], @"\Aversion:[0-9]+\.[0-9]+\.[0-9]+\z")) throw new ArgumentException("invalid-configuration");
        var fields = records[0][7..].Split('|');
        if (fields.Length != 5 || fields[4] is not ("ip" or "domain")) throw new ArgumentException("invalid-configuration");
        return Create(Guid.NewGuid(), name, ssh.Host, ssh.Port.ToString(CultureInfo.InvariantCulture), ssh.User, fingerprint,
            fields[0], fields[1], fields[2], fields[3] == "0" ? null : fields[3], fields[4] == "ip", versions[0][8..]);
    }

    public void Validate()
    {
        var ssh = Address(Host, SshPort.ToString(CultureInfo.InvariantCulture), User);
        var proxy = Endpoint;
        _ = AllowedSource(Allow);
        if (Id == Guid.Empty || string.IsNullOrWhiteSpace(Name) || Name.Length > 80 || !Regex.IsMatch(Fingerprint, @"\ASHA256:[A-Za-z0-9+/]{43}\z") ||
            proxy.Port == 80 || proxy.Port == ssh.Port || SocksPort is 80 or < 1 or > 65535 ||
            SocksPort == ssh.Port || SocksPort == proxy.Port || (IpCertificate ? !PlainIP(proxy.Host, out _) : PlainIP(proxy.Host, out _) || !proxy.Host.Contains('.')))
            throw new ArgumentException("invalid-configuration");
    }

    public static bool PlainIP(string text, out IPAddress ip)
    {
        ip = IPAddress.None;
        if (text.Contains('%') || !IPAddress.TryParse(text, out var parsed) ||
            (parsed.AddressFamily == AddressFamily.InterNetwork && parsed.ToString() != text)) return false;
        ip = parsed;
        return true;
    }
}
