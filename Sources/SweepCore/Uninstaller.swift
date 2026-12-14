import Foundation

public struct InstalledApp: Sendable {
    public let path: String
    public let bundleID: String
    public let name: String
    public init(path: String, bundleID: String, name: String) {
        self.path = path
        self.bundleID = bundleID
        self.name = name
    }
}

public struct Uninstaller: Sendable {
    let ctx: Context
    public init(_ ctx: Context) { self.ctx = ctx }

    public func installed(roots: [String]? = nil) -> [InstalledApp] {
        let dirs = roots ?? ["/Applications", Paths.join(ctx.home, "Applications")]
        return dirs.flatMap { dir -> [InstalledApp] in
            (Paths.glob("*.app", base: dir).matches + Paths.glob("*/*.app", base: dir).matches).compactMap { path in
                // Симлинки (например, на системный Safari) и приложения Apple не трогаем.
                guard Paths.isDirectory(path),
                      let info = NSDictionary(contentsOfFile: Paths.join(path, "Contents/Info.plist")),
                      let id = info["CFBundleIdentifier"] as? String, !id.isEmpty, !id.contains("/"),
                      !id.lowercased().hasPrefix("com.apple.") else { return nil }
                return InstalledApp(path: path, bundleID: id, name: (Paths.name(path) as NSString).deletingPathExtension)
            }
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Сначала точное совпадение имени или bundle id, затем подстрока.
    public static func match(_ query: String, in apps: [InstalledApp]) -> [InstalledApp] {
        let q = query.lowercased().hasSuffix(".app") ? String(query.dropLast(4)) : query
        let exact = apps.filter { Paths.isSame($0.name, q) || Paths.isSame($0.bundleID, q) }
        return exact.isEmpty ? apps.filter { $0.name.localizedCaseInsensitiveContains(q) } : exact
    }

    /// Само приложение и его данные в ~/Library. Всё уходит в Корзину.
    public func plan(_ app: InstalledApp, installed: [InstalledApp]) -> [Item] {
        let lib = Paths.join(ctx.home, "Library")
        let id = app.bundleID
        let others = installed.filter { $0.path != app.path }
        // Вторая копия того же приложения продолжит пользоваться данными.
        let shared = others.contains { Paths.isSame($0.bundleID, id) }

        var paths: [String] = []
        if !shared {
            let exact = [
                "Caches/\(id)", "Logs/\(id)", "Application Support/\(id)", "Preferences/\(id).plist",
                "Saved Application State/\(id).savedState", "HTTPStorages/\(id)", "HTTPStorages/\(id).binarycookies",
                "Cookies/\(id).binarycookies", "WebKit/\(id)", "Containers/\(id)", "Application Scripts/\(id)",
                "LaunchAgents/\(id).plist", "Group Containers/group.\(id)",
            ]
            paths = exact.map { Paths.join(lib, $0) }
            if !others.contains(where: { Paths.isSame($0.name, app.name) }) {
                paths += ["Application Support/\(app.name)", "Logs/\(app.name)", "Caches/\(app.name)"].map { Paths.join(lib, $0) }
            }
            // Помощники вида com.foo.app.ShipIt — если они не принадлежат другому приложению (com.foo.app.beta).
            for dir in ["Caches", "Preferences", "Preferences/ByHost", "HTTPStorages", "Containers", "Application Scripts", "LaunchAgents"] {
                guard case .entries(let names) = Paths.list(Paths.join(lib, dir)) else { continue }
                for n in names where n.lowercased().hasPrefix(id.lowercased() + ".") {
                    let foreign = others.contains { o in
                        let oid = o.bundleID.lowercased()
                        return oid.count > id.count && (n.lowercased() == oid || n.lowercased().hasPrefix(oid + "."))
                    }
                    if !foreign { paths.append(Paths.join(lib, dir + "/" + n)) }
                }
            }
        }
        var seen = Set<String>()
        let leftovers = paths.filter { Paths.exists($0) && !ctx.isExcluded($0) && seen.insert($0.lowercased()).inserted }
        return [Item(path: app.path, root: Paths.parent(app.path), bytes: DiskUsage.measure(app.path).bytes, disposal: .trash)]
            + leftovers.map { Item(path: $0, root: lib, bytes: DiskUsage.measure($0).bytes, disposal: .trash) }
    }
}
