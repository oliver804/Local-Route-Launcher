import Foundation

/// A process-local launch option alone does not enable Gemini's proxy resolver.
/// Publish the complete file exclusively and retain an open handle so a replacement
/// can never reuse the file number before cleanup. Never edit existing preferences.
struct GeminiResolverLease {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.google.GeminiMacOS", isDirectory: true)
    static let contents = Data("{\"EnableProxyResolver\":true}\n".utf8)
    let url: URL
    private let handle: FileHandle

    static func acquire(in folder: URL = directory) throws -> Self? {
        let fm = FileManager.default
        let url = folder.appendingPathComponent("sys_preferences.json")
        let conflict = LauncherError("请先正常打开一次 Gemini。已有的 sys_preferences.json 须启用 EnableProxyResolver，启动器不会覆盖它。")
        guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path,
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw conflict }

        let temp = folder.appendingPathComponent(".lrl-\(UUID().uuidString)")
        let fd = open(temp.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw conflict }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { _ = unlink(temp.path) }
        try handle.write(contentsOf: contents)
        if link(temp.path, url.path) == 0 { return Self(url: url, handle: handle) }

        guard errno == EEXIST, let attrs = try? fm.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = json["EnableProxyResolver"] as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID(), value.boolValue else { throw conflict }
        return nil
    }

    func release() throws {
        var current = stat(), created = stat()
        let result = lstat(url.path, &current)
        if result != 0 && errno == ENOENT { return }
        guard result == 0, fstat(handle.fileDescriptor, &created) == 0,
              current.st_dev == created.st_dev, current.st_ino == created.st_ino,
              (try? Data(contentsOf: url)) == Self.contents, unlink(url.path) == 0 else {
            throw LauncherError("未移除 Gemini 临时设置，请检查 sys_preferences.json。")
        }
    }
}

extension TargetApplication {
    func checkNativeSignature() throws {
        let team: String
        switch kind {
        case .gemini: team = "EQHXZ8M8AV"
        case .muse: team = "V9WTTPBFK9"
        default: return
        }
        // The identifier comes from ApplicationKind.accepts, never arbitrary input.
        let requirement = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \(team)"
        let result = try Commands.run("/usr/bin/codesign", ["--verify", "--strict", "-R=" + requirement, url.path], timeout: 25)
        guard result.status == 0 else {
            throw LauncherError("无法验证 %@ 的官方签名，已取消启动。", arguments: [kind.name])
        }
    }
}
