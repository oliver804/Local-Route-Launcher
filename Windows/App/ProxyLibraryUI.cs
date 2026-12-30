using System.Windows;
using System.Windows.Controls;

namespace LocalRouteLauncher;

public sealed partial class MainWindow
{
    private IReadOnlyList<ManualProxy> Manual => settings.ManualProxies ?? [];
    private string? ProxyName(Guid? id) => Manual.FirstOrDefault(x => x.Id == id)?.Name ?? Servers.FirstOrDefault(x => x.Id == id)?.Name;
    private bool probing;

    private void SaveLibrary(Func<Settings> change)
    {
        if (busy) return;
        try { SaveRemoteSettings(change()); ClearResults(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException)
        {
            if (!smoke) MessageBox.Show(this, Rc("无法保存代理设置，请检查代理和本地目录权限。", "Check your proxy and settings folder permissions."));
        }
        Build(); SetupTray(); RefreshAuxiliaryWindows();
    }

    private Button DefaultButton(Guid id)
    {
        bool current = settings.DefaultProxyId == id;
        return RemoteButton(current ? Rc("取消默认", "Clear default") : Rc("设为默认", "Set default"),
            () => SaveLibrary(() => settings with { DefaultProxyId = current ? null : id }), DialogButtonKind.Link);
    }

    private void ManualCard(ManualProxy item)
    {
        var box = Card();
        var identity = new StackPanel();
        identity.Children.Add(RemoteText(item.Name, 17, bold: true));
        identity.Children.Add(RemoteText(item.Endpoint.Url, 12, muted, mono: true));
        var (label, tone) = RemoteStatus(item.Id);
        box.Children.Add(RemoteBetween(RemoteActions(RemoteServerIcon(), identity), RemoteChip(label, tone)));
        var users = TargetApp.All.Where(app => settings.EffectiveId(app.Id) == item.Id).Select(app => app.Name).ToArray();
        AddSpaced(box, new Border { Height = 1, Background = remoteLine }, 12);
        AddSpaced(box, RemoteText(users.Length == 0 ? Rc("尚未分配", "None assigned") :
            Rc("已分配　", "Assigned to  ") + string.Join(" · ", users), 12, muted));
        var controls = new WrapPanel();
        foreach (var button in new[] {
            DefaultButton(item.Id),
            RemoteButton(Rc("检测", "Check"), () => ProbeLibrary(item.Id), DialogButtonKind.Link, "↻"),
            RemoteButton(Rc("编辑代理", "Edit proxy"), () => EditManual(item)),
            RemoteButton(Rc("分配应用", "Assign apps"), () => AssignProxyDialog(item.Id, item.Name)),
            RemoteButton(Rc("删除", "Delete"), () =>
            {
                if (MessageBox.Show(this, Rc("删除后，使用此代理的应用将变为未分配。继续吗？",
                    "Apps using this proxy will become unassigned. Delete it?"), item.Name, MessageBoxButton.YesNo,
                    MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes)
                    SaveLibrary(() => settings.Forget(item.Id));
            }, DialogButtonKind.Danger)
        }) { button.Margin = new Thickness(0, 3, 7, 0); controls.Children.Add(button); }
        AddSpaced(box, controls);
    }

    private void EditManual(ManualProxy? item)
    {
        var dialog = PrototypeDialog();
        var body = new StackPanel();
        var id = item?.Id ?? Guid.NewGuid();
        var name = RemoteInput(item?.Name ?? "");
        var host = RemoteInput(item?.Host ?? "127.0.0.1", mono: true);
        var port = RemoteInput(item?.Port.ToString() ?? "7890", mono: true);
        var type = RemoteSelect(["HTTP", "HTTPS"], item?.Secure == true ? 1 : 0);
        body.Children.Add(RemoteColumns(RemoteField(Rc("名称（可选）", "Name (optional)"), name), RemoteField(Rc("协议", "Protocol"), type)));
        AddSpaced(body, RemoteColumns(RemoteField(T("Host"), host), RemoteField(T("Port"), port)));
        var makeDefault = RemoteCheckBox(Rc("设为默认代理", "Set as default"), settings.DefaultProxyId == id || Manual.Count + Servers.Count == 0);
        AddSpaced(body, makeDefault);
        var message = new ContentControl();
        AddSpaced(body, message);
        var save = RemoteButton(T("Save"), () =>
        {
            try
            {
                var endpoint = new ProxyEndpoint(host.Text, port.Text, type.SelectedIndex == 1);
                var next = settings.PutManual(id, name.Text, endpoint);
                SaveRemoteSettings(next with { DefaultProxyId = makeDefault.IsChecked == true ? id :
                    settings.DefaultProxyId == id ? null : settings.DefaultProxyId });
                remoteChecks.Remove(id);
                ClearResults();
                dialog.Close();
            }
            catch (ArgumentException) { message.Content = RemoteNotice(Rc("请检查地址和端口，名称与入口不能重复。", "Check host and port. Names and endpoints must be unique."), NoticeTone.Error); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            { message.Content = RemoteNotice(Rc("无法保存本地设置。", "Unable to save settings."), NoticeTone.Error); }
        }, DialogButtonKind.Primary);
        FrameDialog(dialog, item == null ? Rc("添加代理", "Add proxy") : Rc("编辑代理", "Edit proxy"),
            Rc("运行中的应用将在下次启动时使用新设置。", "Running apps use changes on their next launch."), body,
            RemoteButton(Rc("取消", "Cancel"), dialog.Close), save);
        ShowPrototypeDialog(dialog);
        Build(); SetupTray(); RefreshAuxiliaryWindows();
    }

    private async void ProbeLibrary(Guid? only)
    {
        if (probing || busy) return;
        probing = true;
        var snapshot = Manual.Select(x => (x.Id, x.Endpoint)).Concat(Servers.Select(x => (x.Id, x.Endpoint)))
            .Where(x => only == null || x.Id == only).ToArray();
        try
        {
            if (smoke) return;
            Build();
            foreach (var (id, endpoint) in snapshot)
            {
                var result = await ProxyProbe.Check(endpoint);
                if (quitting) return;
                if (ProxyName(id) != null && settings.Resolve(id) == endpoint)
                    remoteChecks[id] = (DateTimeOffset.Now, new(result.Success, endpoint.Secure && result.Success, result.Success), false);
            }
        }
        finally { probing = false; if (!quitting) Build(); }
    }
}
