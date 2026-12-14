import AppKit
import Foundation

/// Снимок состояния системы на момент запуска.
public struct Context: Sendable {
    public struct App: Sendable {
        public let bundleID: String
        public let name: String
        public init(bundleID: String, name: String) {
            self.bundleID = bundleID
            self.name = name
        }
    }

    public var home: String
    public var apps: [App]
    public var processes: [String]
    public var exclusions: [String]
    public var now: Date
    public var isRoot = false
    /// Открытые кем-либо файлы и все папки над ними.
    public private(set) var openPaths: Set<String> = []
    /// Личные папки пользователя в /var/folders.
    public var userCacheDir: String?
    public var userTempDir: String?

    public init(home: String, apps: [App] = [], processes: [String] = [], exclusions: [String] = [], now: Date = Date()) {
        self.home = Paths.resolve(home) ?? home
        self.apps = apps
        self.processes = processes
        self.exclusions = exclusions
        self.now = now
    }

    public static func current() -> Context {
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> App? in
            guard let id = app.bundleIdentifier else { return nil }
            return App(bundleID: id, name: app.localizedName ?? "")
        }
        let me = "\(getpid())"
        let ps = Shell.run("/bin/ps", ["-axww", "-o", "pid=,command="]).output
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.split(separator: " ").first.map(String.init) != me }
        var ctx = Context(home: home, apps: apps, processes: ps, exclusions: loadExclusions(home: home))
        ctx.isRoot = geteuid() == 0
        // lsof возвращает 1, если часть процессов недоступна; вывод при этом полезен.
        ctx.setOpenFiles(Shell.run("/usr/sbin/lsof", ["-n", "-P", "-w", "-F", "n"]).output
            .split(separator: "\n").filter { $0.hasPrefix("n/") }.map { String($0.dropFirst()) })
        // Подменённый HOME (тесты, чужое окружение) не должен приводить к чистке настоящих временных папок.
        let account = getpwuid(getuid()).flatMap { Paths.resolve(String(cString: $0.pointee.pw_dir)) }
        if !ctx.isRoot, let account, Paths.isSame(account, ctx.home) {
            ctx.userCacheDir = darwinDir(_CS_DARWIN_USER_CACHE_DIR)
            ctx.userTempDir = darwinDir(_CS_DARWIN_USER_TEMP_DIR)
        }
        return ctx
    }

    public mutating func setOpenFiles(_ files: [String]) {
        openPaths = []
        for file in Set(files) {
            var path = file
            while path.count > 1, openPaths.insert(path.lowercased()).inserted { path = Paths.parent(path) }
        }
    }

    private static func darwinDir(_ key: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(key, &buf, buf.count)
        guard n > 0, n <= buf.count, let path = Paths.resolve(String(decoding: buf.prefix(n - 1).map(UInt8.init(bitPattern:)), as: UTF8.self)), path.hasPrefix("/private/var/folders/") else { return nil }
        return path
    }

    /// Папки вне домашней, внутри которых разрешено удалять.
    var extraRoots: [String] {
        (isRoot ? ["/Library/Caches", "/Library/Logs", "/private/var/log"] : []) + [userCacheDir, userTempDir].compactMap { $0 }
    }

    public static func exclusionsFile(home: String) -> String { Paths.join(home, ".config/macsweep/exclude") }

    static func loadExclusions(home: String) -> [String] {
        guard let text = try? String(contentsOfFile: exclusionsFile(home: home), encoding: .utf8) else { return [] }
        return parseExclusions(text, home: home)
    }

    public static func parseExclusions(_ text: String, home: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { $0.hasPrefix("~/") ? Paths.join(home, String($0.dropFirst(2))) : $0 }
            .map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    }

    /// Путь исключён сам, лежит внутри исключённого или содержит исключённое.
    public func isExcluded(_ path: String) -> Bool {
        exclusions.contains { ex in
            if ex.contains("*") {
                // Без FNM_PATHNAME: `*` захватывает и вложенные пути.
                let fixed = Paths.parent(String(ex.prefix(while: { $0 != "*" })) + "x")
                return fnmatch(ex, path, FNM_CASEFOLD) == 0 || Paths.isSame(fixed, path) || Paths.isInside(fixed, path)
            }
            return Paths.isSame(path, ex) || Paths.isInside(path, ex) || Paths.isInside(ex, path)
        }
    }

    public func isRunning(bundleID: String) -> Bool {
        apps.contains { Paths.isSame($0.bundleID, bundleID) }
    }

    /// Папка названа по bundle id запущенного приложения (или его помощника: `com.foo.app.ShipIt`) либо по его имени.
    public func runningOwner(ofFolder name: String) -> String? {
        let n = name.lowercased()
        return apps.first {
            let id = $0.bundleID.lowercased()
            return n == id || n.hasPrefix(id + ".") || (!$0.name.isEmpty && n == $0.name.lowercased())
        }.map { $0.name.isEmpty ? $0.bundleID : $0.name }
    }

    /// Путь фигурирует в командной строке живого процесса, например MCP-сервер, запущенный из `~/.npm/_npx/<hash>`.
    /// Либо внутри есть открытый файл.
    public func isUsedByProcess(_ path: String) -> Bool {
        openPaths.contains(path.lowercased()) || processes.contains { $0.contains(path + "/") || $0.hasSuffix(path) }
    }

    public var hasFullDiskAccess: Bool {
        let fd = open(Paths.join(home, "Library/Application Support/com.apple.TCC/TCC.db"), O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }
}
