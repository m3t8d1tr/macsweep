import AppKit
import Foundation

/// Данные программ, которых больше нет на Mac, и автозапуск, ссылающийся на несуществующие файлы.
/// Подход намеренно осторожный: любое сходство с установленным производителем считается признаком того, что данные нужны.
public struct Leftovers: Sendable {
    let ctx: Context
    let installedIDs: [String]
    /// Знает ли macOS приложение с таким bundle id (где угодно на диске).
    let isRegistered: @Sendable (String) -> Bool
    static let minAgeDays = 30.0

    public init(_ ctx: Context) {
        self.init(ctx, installedIDs: Self.knownIDs(ctx)) {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
    }

    init(_ ctx: Context, installedIDs: [String], isRegistered: @escaping @Sendable (String) -> Bool) {
        self.ctx = ctx
        self.installedIDs = installedIDs
        self.isRegistered = isRegistered
    }

    static func knownIDs(_ ctx: Context) -> [String] {
        var ids = Uninstaller(ctx).installed().map(\.bundleID) + ctx.apps.map(\.bundleID)
        // Фоновые службы (антивирусы, VPN) часто не имеют .app в /Applications.
        for dir in ["/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools"] {
            if case .entries(let names) = Paths.list(dir) {
                ids += names.map { $0.hasSuffix(".plist") ? String($0.dropLast(6)) : $0 }
            }
        }
        // Панели настроек, плагины, методы ввода: установлены, но приложениями не являются.
        for lib in ["/Library", Paths.join(ctx.home, "Library")] {
            for dir in ["PreferencePanes", "QuickLook", "Services", "Input Methods", "Extensions", "Screen Savers", "Filesystems", "Frameworks"] {
                for bundle in Paths.glob("\(dir)/*", base: lib).matches {
                    for plist in ["Contents/Info.plist", "Resources/Info.plist"] {
                        if let id = NSDictionary(contentsOfFile: Paths.join(bundle, plist))?["CFBundleIdentifier"] as? String { ids.append(id) }
                    }
                }
            }
        }
        return ids
    }

    static let topLevel: Set<String> = [
        "com", "org", "net", "io", "app", "ru", "me", "dev", "co", "us", "de", "fr", "uk", "eu", "ai", "tv", "cc",
        "info", "pro", "company", "cn", "jp", "pl", "ua", "by", "it", "nl", "se", "ch", "at", "xyz", "tech", "software",
    ]

    /// `com.vendor.App…` -> `com.vendor`; nil, если имя не похоже на bundle id стороннего приложения.
    static func vendor(_ name: String) -> String? {
        let parts = name.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty }), !name.contains(" "),
              topLevel.contains(String(parts[0])), parts[1] != "apple", parts[1] != "cups" else { return nil }
        return parts[0] + "." + parts[1]
    }

    public func find() -> [Item] {
        let vendors = Set(installedIDs.map { $0.lowercased().split(separator: ".").prefix(2).joined(separator: ".") })
        let lib = Paths.join(ctx.home, "Library")
        var places: [(dir: String, suffix: String)] = [
            ("Application Support", ""), ("Preferences", ".plist"), ("Saved Application State", ".savedState"),
            ("HTTPStorages", ""), ("WebKit", ""),
        ]
        if ctx.hasFullDiskAccess { places.append(("Containers", "")) }

        var candidates: [(path: String, label: String?)] = []
        var registered: [String: Bool] = [:]
        for (dir, suffix) in places {
            let folder = Paths.join(lib, dir)
            guard case .entries(let names) = Paths.list(folder) else { continue }
            for name in names where suffix.isEmpty || name.hasSuffix(suffix) {
                var id = String(name.dropLast(suffix.count))
                if id.hasSuffix(".binarycookies") { id = String(id.dropLast(14)) }
                guard let vendor = Self.vendor(id), !vendors.contains(vendor) else { continue }
                let known = registered[id] ?? isRegistered(id)
                registered[id] = known
                if !known { candidates.append((Paths.join(folder, name), nil)) }
            }
        }
        let cutoff = ctx.now.addingTimeInterval(-Self.minAgeDays * 86400)
        let guardian = SafetyGuard(ctx)
        let old = parallelMap(candidates.map(\.path)) { path -> Item? in
            let usage = DiskUsage.measure(path)
            guard usage.bytes > 0, usage.newest < cutoff, !ctx.isUsedByProcess(path),
                  (try? guardian.check(path, root: lib)) != nil else { return nil }
            return Item(path: path, root: lib, bytes: usage.bytes, disposal: .trash)
        }
        return old.compactMap { $0 } + brokenAgents(lib)
    }

    private func brokenAgents(_ lib: String) -> [Item] {
        let dir = Paths.join(lib, "LaunchAgents")
        guard case .entries(let names) = Paths.list(dir) else { return [] }
        return names.filter { $0.hasSuffix(".plist") }.compactMap { name in
            let path = Paths.join(dir, name)
            guard let plist = NSDictionary(contentsOfFile: path),
                  let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first,
                  program.hasPrefix("/"), !program.hasPrefix("/Volumes/"), !Self.mayExist(program) else { return nil }
            return Item(path: path, root: dir, bytes: DiskUsage.measure(path).bytes, disposal: .trash,
                        label: "автозапуск \(name): нет файла \(program)")
        }
    }

    /// «Нет доступа» не означает «нет файла».
    private static func mayExist(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 || (errno != ENOENT && errno != ENOTDIR)
    }
}
