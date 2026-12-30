using System.ComponentModel;
using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

namespace LocalRouteLauncher;

internal sealed class RoutingError(string key, int code) : InvalidOperationException(key)
{
    internal int Code { get; } = code;
}

// The launcher is an ordinary SCM client. Only installing/removing the
// dedicated demand-start service needs an administrator.
internal sealed class RoutingService : IDisposable
{
    private const string Name = "LocalRouteLauncherRouting";
    private const int QueryStatus = 4, Start = 16, NotInstalled = 1060;
    private const int Stopped = 1, Starting = 2, Running = 4;

    private sealed class ServiceHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        public ServiceHandle() : base(true) { }
        protected override bool ReleaseHandle() => CloseServiceHandle(handle);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Status
    {
        public int Type, State, Controls, Error, Specific, Checkpoint, Hint, Pid, Flags;
    }

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern ServiceHandle OpenSCManagerW(IntPtr machine, IntPtr database, int access);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern ServiceHandle OpenServiceW(ServiceHandle manager, string name, int access);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool QueryServiceStatusEx(ServiceHandle service, int level, out Status status, int size, out int needed);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool StartServiceW(ServiceHandle service, int count, ref IntPtr args);
    [DllImport("advapi32.dll")]
    private static extern bool CloseServiceHandle(IntPtr handle);
    [DllImport("kernel32.dll")]
    private static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe, out int pid);

    private readonly ServiceHandle service;
    private readonly NamedPipeServerStream pipe;
    private int pid;

    private static ServiceHandle? Open(ServiceHandle manager)
    {
        var handle = OpenServiceW(manager, Name, QueryStatus | Start);
        if (!handle.IsInvalid) return handle;
        int error = Marshal.GetLastWin32Error();
        handle.Dispose();
        if (error == NotInstalled) return null;
        throw new RoutingError(error == 5 ? "RouteAccessDenied" : "RouteUnavailable", error);
    }

    internal static bool Installed
    {
        get
        {
            using var manager = OpenSCManagerW(IntPtr.Zero, IntPtr.Zero, 1);
            if (manager.IsInvalid) return false;
            using var handle = OpenServiceW(manager, Name, QueryStatus | Start);
            return !handle.IsInvalid;
        }
    }

    private static async Task<int> Setup(string args)
    {
        var info = new ProcessStartInfo(Path.Combine(AppContext.BaseDirectory, "RoutingServiceSetup.exe"))
        {
            UseShellExecute = true, Verb = "runas", Arguments = args,
            WorkingDirectory = Environment.SystemDirectory
        };
        try
        {
            using var setup = Process.Start(info) ?? throw new InvalidOperationException("RouteSetupFailed");
            await setup.WaitForExitAsync();
            return setup.ExitCode;
        }
        catch (Win32Exception ex)
        {
            throw new RoutingError(ex.NativeErrorCode == 1223 ? "RouteCancelled" : "RouteSetupFailed", ex.NativeErrorCode);
        }
    }

    internal static async Task<bool> Remove()
    {
        if (!Installed) return false;
        return await Setup("--remove") switch
        {
            0 or NotInstalled => false, 3010 => true,
            int error => throw new RoutingError("RouteRemoveFailed", error)
        };
    }

    private RoutingService(ServiceHandle handle, SecurityIdentifier user, string nonce)
    {
        service = handle;
        var acl = new PipeSecurity();
        acl.SetAccessRuleProtection(true, false);
        acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null),
            PipeAccessRights.FullControl, AccessControlType.Deny));
        foreach (var sid in new[] { user, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null) })
            acl.AddAccessRule(new PipeAccessRule(sid, PipeAccessRights.FullControl, AccessControlType.Allow));
        pipe = NamedPipeServerStreamAcl.Create("LRL-" + nonce, PipeDirection.InOut, 1, PipeTransmissionMode.Message,
            PipeOptions.Asynchronous, 8192, 8192, acl);
    }

    private Status Query()
    {
        if (!QueryServiceStatusEx(service, 0, out var status, Marshal.SizeOf<Status>(), out _))
            throw new InvalidOperationException("RouteUnavailable");
        return status;
    }

    internal bool Alive
    {
        get
        {
            if (!pipe.IsConnected || pid == 0) return false;
            try { var status = Query(); return status.State == Running && status.Pid == pid; }
            catch (InvalidOperationException) { return false; }
        }
    }

    internal static async Task<RoutingService> Connect()
    {
        using var identity = WindowsIdentity.GetCurrent();
        var user = identity.User ?? throw new InvalidOperationException("RouteAccessDenied");
        using var manager = OpenSCManagerW(IntPtr.Zero, IntPtr.Zero, 1);
        if (manager.IsInvalid) throw new InvalidOperationException("RouteUnavailable");
        var handle = Open(manager);
        if (handle == null)
        {
            int error = await Setup("--install " + user.Value);
            if (error != 0) throw new RoutingError("RouteSetupFailed", error);
            handle = Open(manager) ?? throw new InvalidOperationException("RouteSetupFailed");
        }
        var nonce = Guid.NewGuid().ToString("N");
        RoutingService? channel = null;
        try
        {
            channel = new RoutingService(handle, user, nonce);
            await channel.StartAndVerify(nonce);
            return channel;
        }
        catch
        {
            channel?.Dispose();
            handle.Dispose();
            throw;
        }
    }

    private async Task StartAndVerify(string nonce)
    {
        if (!await WaitForStop()) throw new InvalidOperationException("RouteBusy");
        await Task.Run(() =>
        {
            var arg = Marshal.StringToHGlobalUni(nonce);
            try
            {
                if (!StartServiceW(service, 1, ref arg)) throw new RoutingError("RouteUnavailable", Marshal.GetLastWin32Error());
            }
            finally { Marshal.FreeHGlobal(arg); }
        });
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        Status status;
        while ((status = Query()).State == Starting) await Task.Delay(80, timeout.Token);
        if (status.State != Running || status.Pid <= 0) throw new RoutingError("RouteUnavailable", status.Error);
        await pipe.WaitForConnectionAsync(timeout.Token);
        if (!GetNamedPipeClientProcessId(pipe.SafePipeHandle, out pid) || pid != status.Pid || !Alive)
            throw new InvalidOperationException("RouteUnavailable");
    }

    internal async Task Send(byte[] message)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        var response = new byte[sizeof(int)];
        await pipe.WriteAsync(message, timeout.Token);
        await pipe.ReadExactlyAsync(response, timeout.Token);
        int error = System.Buffers.Binary.BinaryPrimitives.ReadInt32LittleEndian(response);
        if (error != 0) throw new RoutingError(error switch
        {
            577 or 1275 => "RouteDriverBlocked",
            10048 => "RoutePortBusy",
            _ => "RouteUnavailable"
        }, error);
        if (!Alive) throw new InvalidOperationException("RouteUnavailable");
    }

    private async Task<bool> WaitForStop()
    {
        var timer = Stopwatch.StartNew();
        while (Query().State != Stopped)
        {
            if (timer.Elapsed > TimeSpan.FromSeconds(8)) return false;
            await Task.Delay(100);
        }
        return true;
    }

    internal async Task Close()
    {
        pipe.Dispose();
        try { if (!await WaitForStop()) throw new InvalidOperationException("RouteBusy"); }
        finally { service.Dispose(); }
    }

    public void Dispose()
    {
        pipe.Dispose();
        service.Dispose();
    }
}
