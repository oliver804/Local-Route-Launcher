namespace LocalRouteLauncher;

internal sealed class NativeRoutes : IDisposable
{
    private readonly Dictionary<string, ConnectRelay> relays = [];
    private readonly SemaphoreSlim gate = new(1);
    private RoutingService? service;
    internal bool Active => relays.Count != 0;
    internal bool Alive => service?.Alive == true;
    internal long? Tunnels(string id) => Alive && relays.TryGetValue(id, out var relay) ? relay.Tunnels : null;

    internal async Task Enable(string id, string path, ProxyEndpoint endpoint)
    {
        await gate.WaitAsync();
        try
        {
            if (relays.ContainsKey(id)) throw new InvalidOperationException("AlreadyRunning");
            if (Active && !Alive) throw new InvalidOperationException("RouteUnavailable");
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            if (!(await ProxyProbe.Check(endpoint, timeout.Token, id)).Success)
                throw new InvalidOperationException("ConnectionFailed");
            var relay = new ConnectRelay(endpoint);
            try
            {
                var message = RouteMessage.Add(id, path, relay.Port, relay.Password);
                service ??= await RoutingService.Connect();
                await service.Send(message);
                relays.Add(id, relay);
            }
            catch (Exception ex)
            {
                relay.Dispose();
                if (!Active) { service?.Dispose(); service = null; }
                if (ex is InvalidOperationException or InvalidDataException) throw;
                throw new InvalidOperationException("RouteUnavailable", ex);
            }
        }
        finally { gate.Release(); }
    }

    internal async Task Disable(string id)
    {
        await gate.WaitAsync();
        try
        {
            if (!relays.TryGetValue(id, out var relay)) return;
            if (Alive && relays.Count > 1) await service!.Send(RouteMessage.Remove(id));
            relays.Remove(id);
            relay.Dispose();
            if (!Active && service != null)
            {
                var last = service;
                service = null;
                await last.Close();
            }
        }
        finally { gate.Release(); }
    }

    public void Dispose()
    {
        service?.Dispose();
        service = null;
        foreach (var relay in relays.Values) relay.Dispose();
        relays.Clear();
    }
}
