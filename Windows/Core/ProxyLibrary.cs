using System.Text.Json.Serialization;

namespace LocalRouteLauncher;

public sealed record ManualProxy(Guid Id, string Name, string Host, int Port, bool Secure)
{
    [JsonIgnore] public ProxyEndpoint Endpoint => new(Host, Port.ToString(System.Globalization.CultureInfo.InvariantCulture), Secure);
}

public sealed partial record Settings
{
    // Preserve the existing per-app RemoteProxyId field. After migration a null
    // selection follows the default, Guid.Empty is explicitly unassigned.
    public List<ManualProxy>? ManualProxies { get; init; }
    public Guid? DefaultProxyId { get; init; }

    public AppProfile Profile(string id) => id == SelectedApplication
        ? new(Host, Port, ApplicationPath, RemoteProxyId) : Profiles?.GetValueOrDefault(id) ?? new();

    public Settings MigrateProxies()
    {
        if (ManualProxies != null) return this;
        var manual = new List<ManualProxy>();
        var result = this;
        foreach (var target in TargetApp.All)
        {
            if (target.Native && target.Id != SelectedApplication && Profiles?.ContainsKey(target.Id) != true) continue;
            var profile = Profile(target.Id);
            var endpoint = new ProxyEndpoint(profile.Host, profile.Port);
            var item = manual.Find(p => p.Endpoint == endpoint);
            if (item == null)
            {
                item = new(Guid.NewGuid(), endpoint.Authority, endpoint.Host, endpoint.Port, false);
                manual.Add(item);
            }
            var id = profile.RemoteProxyId is Guid remote
                ? RemoteServers?.Exists(s => s.Id == remote) == true ? remote : Guid.Empty
                : item.Id;
            result = result.Select(target.Id) with { RemoteProxyId = id };
        }
        return result.Select(SelectedApplication) with { ManualProxies = manual };
    }

    public Guid? EffectiveId(string application) => Profile(application).RemoteProxyId ?? DefaultProxyId;

    public ProxyEndpoint Resolve(Guid? selected)
    {
        var id = selected ?? DefaultProxyId;
        if (id == null || id == Guid.Empty) throw new ArgumentException("InvalidSettings");
        return ManualProxies?.Find(p => p.Id == id)?.Endpoint ?? RemoteServers?.Find(s => s.Id == id)?.Endpoint
            ?? throw new ArgumentException("InvalidSettings");
    }

    public Settings Assign(string application, Guid? selected)
    {
        if (selected.HasValue && selected != Guid.Empty) _ = Resolve(selected);
        return (Select(application) with { RemoteProxyId = selected }).Select(SelectedApplication);
    }

    public Settings Forget(Guid id)
    {
        var next = this;
        foreach (var app in TargetApp.All.Where(t => EffectiveId(t.Id) == id))
            next = next.Assign(app.Id, Guid.Empty);
        return next with { DefaultProxyId = DefaultProxyId == id ? null : DefaultProxyId,
            ManualProxies = ManualProxies?.Where(p => p.Id != id).ToList(),
            RemoteServers = RemoteServers?.Where(s => s.Id != id).ToList() };
    }

    public bool Conflicts(Guid id, string name, ProxyEndpoint endpoint) =>
        ManualProxies?.Any(x => x.Id != id && (x.Endpoint == endpoint || string.Equals(x.Name, name, StringComparison.OrdinalIgnoreCase))) == true ||
        RemoteServers?.Any(x => x.Id != id && (x.Endpoint == endpoint || string.Equals(x.Name, name, StringComparison.OrdinalIgnoreCase))) == true;

    public Settings PutManual(Guid id, string name, ProxyEndpoint endpoint)
    {
        name = name.Trim();
        if (name.Length == 0) name = endpoint.DisplayAddress;
        if (id == Guid.Empty || name.Length > 80 || name.Any(char.IsControl) || Conflicts(id, name, endpoint)
            || RemoteServers?.Exists(s => s.Id == id) == true) throw new ArgumentException("InvalidSettings");
        var items = ManualProxies?.ToList() ?? [];
        var item = new ManualProxy(id, name, endpoint.Host, endpoint.Port, endpoint.Secure);
        int index = items.FindIndex(x => x.Id == id);
        if (index < 0) items.Add(item); else items[index] = item;
        return this with { ManualProxies = items };
    }
}
