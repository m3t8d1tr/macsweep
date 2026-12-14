import Foundation

public struct CleanResult: Sendable {
    public var freed: Int64 = 0
    public var trashed: Int64 = 0
    public var removed = 0
    public var failures: [(path: String, reason: String)] = []
}

/// Операции, которые меняют диск. Вынесены, чтобы тесты не трогали настоящую Корзину и симуляторы.
public struct Effects: Sendable {
    public var trash: @Sendable (String) throws -> Void
    public var deleteSimulator: @Sendable (String) throws -> Void

    public static let live = Effects(
        trash: { try FileManager.default.trashItem(at: URL(fileURLWithPath: $0), resultingItemURL: nil) },
        deleteSimulator: {
            if Shell.run("/usr/bin/xcrun", ["simctl", "delete", $0]).status != 0 { throw SafetyError("simctl не смог удалить устройство") }
        }
    )

    public init(trash: @escaping @Sendable (String) throws -> Void, deleteSimulator: @escaping @Sendable (String) throws -> Void) {
        self.trash = trash
        self.deleteSimulator = deleteSimulator
    }
}

public struct Cleaner: Sendable {
    let logPath: String
    let guardian: SafetyGuard
    let effects: Effects
    let log: Bool

    public init(_ ctx: Context, effects: Effects = .live, log: Bool = true) {
        guardian = SafetyGuard(ctx)
        logPath = Self.logFile(ctx)
        self.effects = effects
        self.log = log
    }

    public static func logFile(_ ctx: Context) -> String {
        // Под sudo не создаём в домашней папке файлы, принадлежащие root.
        Paths.join(ctx.isRoot ? "/" : ctx.home, "Library/Logs/macsweep/history.log")
    }

    public func clean(_ items: [Item], mode: SafetyGuard.Mode = .automatic, toTrash: Bool = false,
                      progress: (Int, Int) -> Void = { _, _ in }) -> CleanResult {
        var result = CleanResult()
        var lines: [String] = []
        let stamp = ISO8601DateFormatter().string(from: Date())
        for (i, item) in items.enumerated() {
            progress(i + 1, items.count)
            guard item.skipped == nil else { continue }
            let disposal: Disposal = toTrash && item.disposal == .delete ? .trash : item.disposal
            do {
                // Путь проверяется заново: между сканированием и удалением папку могли подменить симлинком.
                let target = try guardian.check(item.path, root: item.root, mode: mode)
                guard Paths.exists(target) else { continue }
                switch disposal {
                case .trash:
                    try effects.trash(target)
                    result.trashed += item.bytes
                case .simctl:
                    try effects.deleteSimulator(Paths.name(target))
                    result.freed += item.bytes
                case .delete:
                    let failure = Self.remove(target)
                    if let failure {
                        let left = DiskUsage.measure(target).bytes
                        result.freed += max(0, item.bytes - left)
                        lines.append("\(stamp)\tpartial\t\(item.bytes - left)\t\(target)")
                        result.failures.append((item.path, failure))
                        continue
                    }
                    result.freed += item.bytes
                }
                result.removed += 1
                lines.append("\(stamp)\t\(disposal.rawValue)\t\(item.bytes)\t\(target)")
            } catch {
                result.failures.append((item.path, Self.explain(error)))
            }
        }
        if log { append(lines) }
        return result
    }

    /// Удаляет всё, что получится: один занятый файл не должен оставлять на диске весь кэш.
    /// Возвращает первую ошибку или nil.
    static func remove(_ path: String) -> String? {
        let fm = FileManager.default
        do {
            try fm.removeItem(atPath: path)
            return nil
        } catch {
            guard Paths.exists(path) else { return nil }
            var first: String?
            if Paths.isDirectory(path), case .entries(let names) = Paths.list(path) {
                // Например, кэш модулей Go хранит папки без права записи.
                if let st = Paths.lstatInfo(path), st.st_mode & S_IWUSR == 0 { chmod(path, st.st_mode & 0o7777 | S_IRWXU) }
                for n in names {
                    if let e = remove(Paths.join(path, n)), first == nil { first = e }
                }
            }
            if rmdir(path) == 0 || !Paths.exists(path) { return first }
            return first ?? explain(error)
        }
    }

    static func explain(_ error: Error) -> String {
        if let s = error as? SafetyError { return s.description }
        let e = error as NSError
        let posix = (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
        if e.code == NSFileWriteNoPermissionError || posix == Int(EPERM) || posix == Int(EACCES) { return "нет прав" }
        return e.localizedDescription
    }

    private func append(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        let file = logPath
        try? FileManager.default.createDirectory(atPath: Paths.parent(file), withIntermediateDirectories: true)
        let fd = open(file, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try? h.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
    }
}
