import Foundation

public struct Item: Sendable, Codable, Equatable {
    public let path: String
    public let root: String
    public let bytes: Int64
    public let disposal: Disposal
    /// Человеческое имя, если путь ничего не говорит (симулятор, резервная копия).
    public var label: String?
    /// Почему элемент пропущен; nil — можно чистить.
    public var skipped: String?

    public init(path: String, root: String, bytes: Int64, disposal: Disposal, label: String? = nil, skipped: String? = nil) {
        self.path = path
        self.root = root
        self.bytes = bytes
        self.disposal = disposal
        self.label = label
        self.skipped = skipped
    }
}

public struct Report: Sendable {
    public let category: JunkCategory
    /// Готовы к очистке, крупные первыми.
    public var items: [Item]
    public var skipped: [Item]
    /// Папки, которые macOS не дала прочитать.
    public var denied: [String]
    public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    @discardableResult func with<R>(_ f: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return f(&value)
    }
}

public func parallelMap<T: Sendable, R: Sendable>(_ input: [T], _ f: @Sendable (T) -> R) -> [R] {
    let out = Locked([R?](repeating: nil, count: input.count))
    DispatchQueue.concurrentPerform(iterations: input.count) { i in
        let r = f(input[i])
        out.with { $0[i] = r }
    }
    return out.with { $0.map { $0! } }
}

public struct JunkScanner: Sendable {
    let ctx: Context
    let guardian: SafetyGuard

    public init(_ ctx: Context) {
        self.ctx = ctx
        guardian = SafetyGuard(ctx)
    }

    private struct Job: Sendable {
        let category: Int
        let path: String
        let root: String
        let rule: Rule
        let disposal: Disposal
        let busy: String?
    }

    public func scan(_ categories: [JunkCategory], progress: @Sendable @escaping (Int, Int) -> Void = { _, _ in }) -> [Report] {
        var reports = categories.map { Report(category: $0, items: [], skipped: [], denied: []) }
        var jobs: [Job] = []
        let fullDisk = ctx.hasFullDiskAccess

        for (i, cat) in categories.enumerated() {
            for rule in cat.rules {
                guard let pattern = rule.absolutePattern(ctx) else { continue }
                let root = Rule.root(of: pattern)
                if rule.needsFullDisk && !fullDisk {
                    if Paths.exists(root) { reports[i].denied.append(root) }
                    continue
                }
                let found = Paths.glob(pattern, base: "/")
                reports[i].denied += found.denied.filter { !reports[i].denied.contains($0) }
                for path in found.matches where !isKept(path, rule, pattern) {
                    jobs.append(Job(category: i, path: path, root: root, rule: rule, disposal: cat.disposal,
                                    busy: cat.needsRoot && !ctx.isRoot ? Self.needsRootReason : busyReason(path, rule, pattern)))
                }
            }
        }

        let total = jobs.count
        let done = Locked(0)
        let results = parallelMap(jobs) { job -> [Item] in
            let r = inspect(job, path: job.path, depth: 0)
            progress(done.with { $0 += 1; return $0 }, total)
            return r
        }
        for (job, items) in zip(jobs, results) {
            for item in items where item.bytes > 0 {
                if item.skipped == nil { reports[job.category].items.append(item) } else { reports[job.category].skipped.append(item) }
            }
        }
        for (i, cat) in categories.enumerated() {
            let extra = switch cat.source {
            case .rules: [Item]()
            case .simulators: Simulators.stale(ctx)
            case .leftovers: Leftovers(ctx).find()
            }
            reports[i].items += extra.filter { !ctx.isExcluded($0.path) }
        }
        for i in reports.indices {
            reports[i].items.sort { $0.bytes > $1.bytes }
            reports[i].skipped.sort { $0.bytes > $1.bytes }
        }
        return reports
    }

    public static let needsRootReason = "нужен sudo"

    private func inspect(_ job: Job, path: String, depth: Int) -> [Item] {
        let root = job.root
        let usage = DiskUsage.measure(path)
        func item(_ reason: String?) -> Item {
            Item(path: path, root: root, bytes: usage.bytes, disposal: job.disposal, label: label(path), skipped: reason)
        }
        if ctx.isExcluded(path) { return [item("в списке исключений")] }
        if let busy = job.busy { return [item(busy)] }
        /// Внутри занятой или свежей папки всё равно может лежать старое.
        func children() -> [Item]? {
            guard job.rule.descend, depth < 3, Paths.isDirectory(path), case .entries(let names) = Paths.list(path) else { return nil }
            return names.flatMap { inspect(job, path: Paths.join(path, $0), depth: depth + 1) }
        }
        if ctx.isUsedByProcess(path) { return children() ?? [item("используется процессом")] }
        do { try guardian.check(path, root: root) } catch { return [item("\(error)")] }

        if job.rule.minAgeDays > 0 {
            var newest = usage.newest
            // Скачанный файл может хранить старую дату изменения, поэтому учитываем и дату появления на диске.
            if let st = Paths.lstatInfo(path), st.st_mode & S_IFMT != S_IFDIR {
                newest = max(newest, DiskUsage.date(st.st_birthtimespec))
            }
            if newest > ctx.now.addingTimeInterval(-Double(job.rule.minAgeDays) * 86400) {
                return children() ?? [item("изменялось недавно")]
            }
        }
        return [item(nil)]
    }

    /// Исключения правила действуют на имя элемента и на каждую папку на месте `*` (например, на контейнер com.apple.*).
    private func isKept(_ path: String, _ rule: Rule, _ pattern: String) -> Bool {
        let names = zip(pattern.split(separator: "/"), path.split(separator: "/"))
            .filter { $0.0.contains("*") }.map { String($0.1) } + [Paths.name(path)]
        return names.contains { n in rule.keep.contains { fnmatch($0, n, FNM_CASEFOLD) == 0 } }
    }

    private func busyReason(_ path: String, _ rule: Rule, _ pattern: String) -> String? {
        if let id = rule.busyApps.first(where: ctx.isRunning(bundleID:)) {
            let name = ctx.apps.first { Paths.isSame($0.bundleID, id) }?.name ?? id
            return "запущено: \(name)"
        }
        if let p = rule.busyProcess, ctx.processes.contains(where: { $0.contains(p) }) { return "запущено: \(p)" }
        guard rule.ownerCheck else { return nil }
        // Владелец — папка на месте первого `*`.
        let parts = pattern.split(separator: "/")
        guard let star = parts.firstIndex(where: { $0.contains("*") }) else { return nil }
        let real = path.split(separator: "/").map(String.init)
        guard star < real.count else { return nil }
        let folder = real[star]
        let alias = ["Code": "com.microsoft.VSCode", "Code - Insiders": "com.microsoft.VSCodeInsiders"][folder]
        if let alias, ctx.isRunning(bundleID: alias) { return "запущено: VS Code" }
        if let owner = ctx.runningOwner(ofFolder: folder) { return "запущено: \(owner)" }
        // Chromium держит симлинк SingletonLock -> "<host>-<pid>".
        let lock = "/" + real[0...star].joined(separator: "/") + "/SingletonLock"
        if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: lock),
           let pid = dest.split(separator: "-").last.flatMap({ Int32($0) }), pid > 0, kill(pid, 0) == 0 || errno == EPERM {
            return "запущено: \(folder)"
        }
        return nil
    }

    private func label(_ path: String) -> String? {
        guard path.contains("/MobileSync/Backup/"),
              let info = NSDictionary(contentsOfFile: Paths.join(path, "Info.plist")) else { return nil }
        let name = info["Device Name"] as? String ?? "iPhone"
        guard let date = info["Last Backup Date"] as? Date else { return name }
        return "\(name), копия от \(date.formatted(date: .numeric, time: .omitted))"
    }
}
