namespace LocalRouteLauncher;

public sealed record TargetApp(string Id, string Name, string Folder, string Executable, string ProbeUrl)
{
    public bool Native => Id is "gemini" or "muse";
    public bool AcceptsFile(string file) => string.Equals(file, Executable, StringComparison.OrdinalIgnoreCase) ||
        Id == "gemini" && string.Equals(file, "Google Gemini.exe", StringComparison.OrdinalIgnoreCase) ||
        Id == "muse" && string.Equals(file, "Meta Muse.exe", StringComparison.OrdinalIgnoreCase) ||
        Id == "antigravityIDE" && string.Equals(file, "Antigravity.exe", StringComparison.OrdinalIgnoreCase);
    public static readonly TargetApp[] All = [
        new("chatgpt", "ChatGPT", "ChatGPT", "ChatGPT.exe", "https://chatgpt.com/"),
        new("antigravity", "Antigravity App", "Antigravity", "Antigravity.exe", "https://antigravity.google/"),
        new("antigravityIDE", "Antigravity IDE", "Antigravity IDE", "Antigravity IDE.exe", "https://antigravity.google/"),
        new("gemini", "Gemini", "Gemini", "Gemini.exe", "https://gemini.google.com/"),
        new("muse", "Muse", "Muse", "Muse.exe", "https://www.meta.ai/")
    ];
    public static TargetApp Get(string id) => All.FirstOrDefault(a => a.Id == id) ?? throw new InvalidDataException("InvalidSettings");
}
public sealed record AppProfile(string Host = "127.0.0.1", string Port = "7890", string ApplicationPath = "", Guid? RemoteProxyId = null);
