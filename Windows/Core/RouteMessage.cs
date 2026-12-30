using System.Buffers.Binary;
using System.Text;

namespace LocalRouteLauncher;

// Wire format shared with Windows/Service/request.h. The service receives
// only a loopback port and an ephemeral credential, never the VPS settings.
public static class RouteMessage
{
    private static byte Target(string id) => id switch
    {
        "gemini" => 1, "muse" => 2, _ => throw new InvalidDataException("InvalidApplication")
    };

    public static byte[] Remove(string id) => [1, Target(id)];

    public static byte[] Add(string id, string path, int port, string password)
    {
        var target = Target(id);
        if (port is < 1024 or > 65535 || password.Length != 48 ||
            !password.All(c => char.IsAsciiDigit(c) || c is >= 'A' and <= 'F'))
            throw new InvalidDataException("RouteUnavailable");
        if (path.Length < 4 || !char.IsAsciiLetter(path[0]) || path[1] != ':' || path[2] != '\\' ||
            path.Any(c => c < 32) || path.AsSpan(2).ContainsAny("*?,;/\"|<>:") ||
            !TargetApp.Get(id).AcceptsFile(path[(path.LastIndexOf('\\') + 1)..]) ||
            Encoding.UTF8.GetByteCount(path) >= 1024)
            throw new InvalidDataException("InvalidApplication");

        byte[] data = new byte[52 + Encoding.UTF8.GetByteCount(path)];
        data[0] = 1;
        data[1] = target;
        BinaryPrimitives.WriteUInt16LittleEndian(data.AsSpan(2), (ushort)port);
        Encoding.ASCII.GetBytes(password, data.AsSpan(4));
        Encoding.UTF8.GetBytes(path, data.AsSpan(52));
        return data;
    }
}
