import Foundation
import SweepCore

enum Exit {
    static let ok: Int32 = 0, partial: Int32 = 1, usage: Int32 = 2
}

struct Commands {
    let ctx: Context

    private func show(_ path: String) -> String { Format.path(path, home: ctx.home) }
    private func name(_ item: Item) -> String { item.label.map(Format.clean) ?? show(item.path) }

    private func categories(_ ids: [String]) throws -> [JunkCategory] {
        let (picked, unknown) = Catalog.select(ids)
        if let u = unknown.first { throw UsageError(message: "нет категории «\(u)», список: macsweep categories") }
        let list = ids.isEmpty ? Catalog.all : picked
        guard ctx.isRoot else { return list }
        // sudo нужен только для общих папок; домашняя папка под root не чистится.
        let system = list.filter(\.needsRoot)
        if system.isEmpty { throw UsageError(message: "через sudo чистятся только system-caches и system-logs; остальное запускайте без sudo") }
        return system
    }

    private func runScan(_ cats: [JunkCategory]) -> [Report] {
        let p = Progress("Сканирую")
        defer { p.finish() }
        return JunkScanner(ctx).scan(cats) { p.update($0, $1) }
    }

    private func diskLine() -> String {
        guard let v = DiskUsage.volume(ctx.home) else { return "" }
        return "Свободно \(Format.size(v.free)) из \(Format.size(v.total))"
    }

    // MARK: scan

    private struct JSONReport: Encodable {
        let id, group, title: String
        let risk: Risk
        let bytes: Int64
        let items, skipped: [Item]
        let denied: [String]
    }

    func scan(_ raw: [String]) throws -> Int32 {
        let args = try Args(raw, flags: ["--json", "--verbose"])
        let reports = runScan(try categories(args.positional))
        if args.has("--json") {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let out = reports.map {
                JSONReport(id: $0.category.id, group: $0.category.group.rawValue, title: $0.category.title, risk: $0.category.risk,
                           bytes: $0.bytes, items: $0.items, skipped: $0.skipped, denied: $0.denied)
            }
            print(String(decoding: try enc.encode(out), as: UTF8.self))
            return Exit.ok
        }
        print(Term.bold("macsweep") + "  " + diskLine())
        for group in Group.allCases {
            let list = reports.filter { $0.category.group == group && ($0.bytes > 0 || (args.has("--verbose") && !$0.skipped.isEmpty)) }
            if list.isEmpty { continue }
            print("\n" + Term.bold(group.title))
            for r in list {
                let size = Format.left(Format.size(r.bytes), 9)
                let colored = r.category.risk == .safe ? Term.green(size) : Term.yellow(size)
                print("  \(colored)  \(Format.pad(r.category.title, 32))  \(Term.cyan(Format.pad(r.category.id, 14)))  \(Term.dim(r.category.hint))")
                guard args.has("--verbose") else { continue }
                for i in r.items { print("             \(Format.left(Format.size(i.bytes), 9))  \(name(i))") }
                for i in r.skipped { print(Term.dim("             \(Format.left(Format.size(i.bytes), 9))  \(name(i)) — пропущено: \(i.skipped ?? "")")) }
            }
        }
        let safe = reports.filter { $0.category.risk == .safe }.reduce(0) { $0 + $1.bytes }
        let careful = reports.filter { $0.category.risk == .careful }.reduce(0) { $0 + $1.bytes }
        print("\n\(Term.green("Можно чистить сразу:")) \(Format.size(safe))")
        print("\(Term.yellow("Стоит посмотреть самому:")) \(Format.size(careful))")
        printNotes(reports)
        print("\nОчистка: \(Term.bold(ctx.isRoot ? "sudo macsweep clean" : "macsweep clean"))")
        return Exit.ok
    }

    private func printNotes(_ reports: [Report]) {
        var reasons: [String: Int64] = [:]
        for i in reports.flatMap(\.skipped) { reasons[i.skipped ?? "", default: 0] += i.bytes }
        if !reasons.isEmpty {
            print("\nПропущено:")
            for (reason, bytes) in reasons.sorted(by: { $0.value > $1.value }).prefix(8) {
                let tip = reason == JunkScanner.needsRootReason ? "нужен sudo: sudo macsweep clean system" : reason
                print("  \(Format.left(Format.size(bytes), 9))  \(tip)")
            }
        }
        let denied = reports.filter { !$0.denied.isEmpty }.map(\.category.title)
        if !denied.isEmpty {
            print("\nНет доступа: \(denied.joined(separator: ", ")).")
            print(Term.dim("Дайте терминалу «Полный доступ к диску»: Системные настройки → Конфиденциальность и безопасность."))
        }
    }

    // MARK: clean

    func clean(_ raw: [String]) throws -> Int32 {
        let args = try Args(raw, flags: ["--yes", "--dry-run", "--trash"])
        let explicit = !args.positional.isEmpty
        let menu = Term.interactive && !args.has("--yes") && !args.has("--dry-run")
        if !menu && !args.has("--yes") && !args.has("--dry-run") {
            throw UsageError(message: "нет терминала для подтверждения: добавьте --yes или --dry-run")
        }
        let reports = runScan(try categories(args.positional))
        let filled = reports.filter { !$0.items.isEmpty }
        if filled.isEmpty {
            print("Чистить нечего.")
            printNotes(reports)
            return Exit.ok
        }
        // Без явного выбора отмечено только то, что восстановится само.
        var on = filled.map { r in [Bool](repeating: explicit || r.category.risk == .safe, count: r.items.count) }
        if menu {
            guard chooseCategories(filled, &on) else {
                print("Отменено, ничего не удалено.")
                return Exit.ok
            }
        }
        let chosen = zip(filled, on).map { r, flags in (r, zip(r.items, flags).filter(\.1).map(\.0)) }.filter { !$0.1.isEmpty }
        let items = chosen.flatMap(\.1)
        if items.isEmpty {
            print("Ничего не выбрано.")
            return Exit.ok
        }
        let toTrash = args.has("--trash")
        let isTrash = { (r: Report) in r.category.id == "trash" }
        for (r, list) in chosen {
            let fate = switch r.category.disposal {
            case .trash: "в Корзину"
            case .simctl: "удалить через simctl"
            case .delete: toTrash && !isTrash(r) ? "в Корзину" : "удалить"
            }
            print("  \(Format.left(Format.size(list.reduce(0) { $0 + $1.bytes }), 9))  \(Format.pad(r.category.title, 32))  \(Term.dim(fate))")
            if args.has("--dry-run") { for i in list { print(Term.dim("             \(Format.left(Format.size(i.bytes), 9))  \(name(i))")) } }
        }
        let total = items.reduce(0) { $0 + $1.bytes }
        if args.has("--dry-run") {
            print("\nПробный запуск: \(Format.size(total)), ничего не удалено.")
            return Exit.ok
        }
        if !args.has("--yes") && !Term.confirm("\nОчистить \(Format.size(total)) (\(Format.plural(items.count, "объект", "объекта", "объектов")))?") {
            print("Отменено, ничего не удалено.")
            return Exit.ok
        }
        // Корзина чистится первой и всегда насовсем.
        let bin = chosen.filter { isTrash($0.0) }.flatMap(\.1)
        let rest = chosen.filter { !isTrash($0.0) }.flatMap(\.1)
        var result = execute(bin)
        let second = execute(rest, toTrash: toTrash)
        result.freed += second.freed
        result.trashed += second.trashed
        result.removed += second.removed
        result.failures += second.failures
        return summary(result)
    }

    private func chooseCategories(_ reports: [Report], _ on: inout [[Bool]]) -> Bool {
        // Строка меню -> индекс отчёта (nil для заголовка раздела).
        var map: [Int?] = []
        for g in Group.allCases {
            let idx = reports.indices.filter { reports[$0].category.group == g }
            if !idx.isEmpty { map += [nil] + idx.map { $0 } }
        }
        var state = on
        let chosenBytes = { (r: Int) in zip(reports[r].items, state[r]).reduce(Int64(0)) { $0 + ($1.1 ? $1.0.bytes : 0) } }
        let ok = Menu.run(
            title: "Что очистить?  " + diskLine(),
            help: "↑↓ выбор   пробел отметить   → состав   a всё   Enter дальше   q выход",
            rows: {
                map.indices.map { row in
                    guard let r = map[row] else { return MenuRow(header: reports[map[row + 1]!].category.group.title) }
                    let c = reports[r].category
                    let mark: MenuRow.Mark = !state[r].contains(true) ? .off : state[r].contains(false) ? .partial : .on
                    return MenuRow(mark: mark, title: c.title, size: Format.size(reports[r].bytes), hint: c.hint, warn: c.risk == .careful)
                }
            },
            status: { "Выбрано: \(Format.size(reports.indices.reduce(0) { $0 + chosenBytes($1) }))" },
            act: { action in
                switch action {
                case .toggle(let row):
                    guard let r = map[row] else { return }
                    let v = state[r].contains(false)
                    state[r] = state[r].map { _ in v }
                case .toggleAll:
                    let v = state.contains { $0.contains(false) }
                    state = state.map { $0.map { _ in v } }
                case .open(let row):
                    guard let r = map[row] else { return }
                    let rows = reports[r].items.map { MenuRow(title: name($0), size: Format.size($0.bytes)) }
                    if let new = Menu.pick(title: reports[r].category.title, rows: rows, bytes: reports[r].items.map(\.bytes), selected: state[r]) {
                        state[r] = new
                    }
                }
            })
        on = state
        return ok
    }

    private func execute(_ items: [Item], mode: SafetyGuard.Mode = .automatic, toTrash: Bool = false) -> CleanResult {
        let p = Progress("Чищу")
        defer { p.finish() }
        return Cleaner(ctx).clean(items, mode: mode, toTrash: toTrash) { p.update($0, $1) }
    }

    private func summary(_ r: CleanResult) -> Int32 {
        if r.freed > 0 { print(Term.green("Освобождено \(Format.size(r.freed))") + ". " + diskLine()) }
        if r.trashed > 0 { print("В Корзину перемещено \(Format.size(r.trashed)): место освободится после её очистки.") }
        if !r.failures.isEmpty {
            print(Term.yellow("Не удалось удалить полностью: \(r.failures.count)"))
            for f in r.failures.prefix(15) { print("  \(show(f.path)) — \(f.reason)") }
            if r.failures.count > 15 { print("  … и ещё \(r.failures.count - 15)") }
        }
        if r.removed > 0 { print(Term.dim("Журнал: \(show(Cleaner.logFile(ctx)))")) }
        return r.failures.isEmpty ? Exit.ok : Exit.partial
    }

    // MARK: large, dupes

    private func root(_ args: Args) throws -> String {
        guard args.positional.count <= 1 else { throw UsageError(message: "укажите одну папку") }
        guard let given = args.positional.first else { return ctx.home }
        guard let path = Paths.resolve(given), Paths.isDirectory(path) else { throw UsageError(message: "нет папки «\(given)»") }
        return path
    }

    private func trashPicked(_ picked: [(path: String, bytes: Int64)], under root: String) -> Int32 {
        // Состояние берём заново: пока меню было открыто, программу могли запустить.
        let (busy, paths) = Self.split(picked, Context.current())
        for b in busy { print(Term.yellow("Пропущен, открыт программой: ") + show(b.path)) }
        if paths.isEmpty {
            print("Ничего не выбрано.")
            return Exit.ok
        }
        let total = paths.reduce(0) { $0 + $1.bytes }
        guard Term.confirm("Переместить в Корзину \(Format.plural(paths.count, "файл", "файла", "файлов")), \(Format.size(total))?") else {
            print("Отменено, ничего не удалено.")
            return Exit.ok
        }
        return summary(execute(paths.map { Item(path: $0.path, root: root, bytes: $0.bytes, disposal: .trash) }, mode: .userPicked))
    }

    private static func split(_ picked: [(path: String, bytes: Int64)], _ now: Context) -> (busy: [(path: String, bytes: Int64)], free: [(path: String, bytes: Int64)]) {
        (picked.filter { now.isUsedByProcess($0.path) }, picked.filter { !now.isUsedByProcess($0.path) })
    }

    private func requireTerminal(_ args: Args) throws {
        if args.has("--select") && (!Term.interactive || ctx.isRoot) { throw UsageError(message: "--select работает только в терминале и без sudo") }
    }

    func large(_ raw: [String]) throws -> Int32 {
        let args = try Args(raw, flags: ["--select", "--library", "--json"], options: ["--min", "--older", "--limit"])
        try requireTerminal(args)
        let dir = try root(args)
        let min = try args.size("--min", default: 500_000_000), older = try args.int("--older", default: 0)
        let p = Progress("Ищу большие файлы")
        let all = LargeFiles.find(in: dir, ctx: ctx, minBytes: min, unusedDays: older, includeLibrary: args.has("--library"))
        p.finish()
        let files = Array(all.prefix(try args.int("--limit", default: 50)))
        if args.has("--json") { return try printJSON(files) }
        if files.isEmpty {
            print("Файлов больше \(Format.size(min)) не найдено.")
            return Exit.ok
        }
        let date = { (d: Date) in d.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year()) }
        if args.has("--select") {
            let rows = files.map { MenuRow(title: show($0.path), size: Format.size($0.bytes), hint: date($0.lastUsed) + (ctx.isUsedByProcess($0.path) ? ", открыт сейчас" : "")) }
            guard let on = Menu.pick(title: "Большие файлы", rows: rows, bytes: files.map(\.bytes), selected: files.map { _ in false }) else { return Exit.ok }
            return trashPicked(zip(files, on).filter(\.1).map { ($0.0.path, $0.0.bytes) }, under: dir)
        }
        for f in files { print("\(Format.left(Format.size(f.bytes), 9))  \(Term.dim(date(f.lastUsed)))  \(show(f.path))") }
        print("\nНайдено \(all.count), всего \(Format.size(all.reduce(0) { $0 + $1.bytes })). Дата — последнее использование.")
        if dir == ctx.home && !args.has("--library") { print(Term.dim("~/Library не просматривалась, добавьте --library.")) }
        print(Term.dim("Выбрать и убрать в Корзину: --select"))
        return Exit.ok
    }

    func dupes(_ raw: [String]) throws -> Int32 {
        let args = try Args(raw, flags: ["--select", "--json"], options: ["--min", "--limit"])
        try requireTerminal(args)
        let dir = try root(args)
        let min = try args.size("--min", default: 1_000_000), limit = try args.int("--limit", default: 50)
        let p = Progress("Ищу дубликаты")
        let all = Duplicates.find(in: dir, ctx: ctx, minBytes: min)
        p.finish()
        let sets = Array(all.prefix(limit))
        if args.has("--json") { return try printJSON(sets) }
        if sets.isEmpty {
            print("Дубликатов больше \(Format.size(min)) не найдено.")
            return Exit.ok
        }
        if args.has("--select") {
            let copies = sets.flatMap { s in s.copies.map { (path: $0, bytes: s.bytes, keep: s.keep) } }
            let rows = copies.map { MenuRow(title: show($0.path), size: Format.size($0.bytes), hint: "останется \(show($0.keep))") }
            guard let on = Menu.pick(title: "Лишние копии", rows: rows, bytes: copies.map(\.bytes), selected: copies.map { _ in false }) else { return Exit.ok }
            // Копию убираем, только если оригинал всё ещё на месте и совпадает.
            let picked = zip(copies, on).filter(\.1).map(\.0).filter { c in
                guard let h = Duplicates.hash(c.keep) else { return false }
                return h == Duplicates.hash(c.path)
            }
            return trashPicked(picked.map { ($0.path, $0.bytes) }, under: dir)
        }
        for s in sets {
            print("\(Term.yellow(Format.left(Format.size(s.wasted), 9)))  \(show(s.keep))")
            for c in s.copies { print("             = \(show(c))") }
        }
        print("\nНаборов: \(all.count), лишнего \(Format.size(all.reduce(0) { $0 + $1.wasted })). Копии, сделанные в Finder, могут уже делить место на диске (клоны APFS).")
        print(Term.dim("Выбрать и убрать в Корзину: --select"))
        return Exit.ok
    }

    private func printJSON(_ v: some Encodable) throws -> Int32 {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        print(String(decoding: try enc.encode(v), as: UTF8.self))
        return Exit.ok
    }

    // MARK: apps, uninstall

    func apps(_ raw: [String]) throws -> Int32 {
        _ = try Args(raw, flags: [])
        let p = Progress("Считаю размеры приложений")
        let list = Uninstaller(ctx).installed()
        let sizes = parallelMap(list) { DiskUsage.measure($0.path).bytes }
        p.finish()
        for (app, size) in zip(list, sizes).sorted(by: { $0.1 > $1.1 }) {
            print("\(Format.left(Format.size(size), 9))  \(Format.pad(Format.clean(app.name), 34))  \(Term.dim(Format.clean(app.bundleID)))")
        }
        return Exit.ok
    }

    func uninstall(_ raw: [String]) throws -> Int32 {
        let args = try Args(raw, flags: ["--yes", "--dry-run"])
        guard !args.positional.isEmpty else { throw UsageError(message: "укажите приложение: macsweep uninstall \"Имя\"") }
        if ctx.isRoot { throw UsageError(message: "запускайте uninstall без sudo") }
        let query = args.positional.joined(separator: " ")
        let tool = Uninstaller(ctx)
        let all = tool.installed()
        let found = Uninstaller.match(query, in: all)
        guard let app = found.first else {
            Term.error("приложение «\(query)» не найдено (приложения Apple не удаляются)")
            return Exit.partial
        }
        if found.count > 1 {
            print("Подходит несколько приложений, уточните имя или bundle id:")
            for a in found { print("  \(Format.clean(a.name))  \(Term.dim(Format.clean(a.bundleID)))  \(show(a.path))") }
            return Exit.partial
        }
        let items = tool.plan(app, installed: all)
        print(Term.bold(Format.clean(app.name)) + "  " + Term.dim(Format.clean(app.bundleID)))
        for i in items { print("  \(Format.left(Format.size(i.bytes), 9))  \(show(i.path))") }
        print("Всего \(Format.size(items.reduce(0) { $0 + $1.bytes }))")
        if args.has("--dry-run") {
            print("Пробный запуск, ничего не удалено.")
            return Exit.ok
        }
        if ctx.isRunning(bundleID: app.bundleID) {
            Term.error("\(Format.clean(app.name)) запущено, сначала закройте его")
            return Exit.partial
        }
        if !args.has("--yes") {
            guard Term.interactive else { throw UsageError(message: "нет терминала для подтверждения: добавьте --yes или --dry-run") }
            guard Term.confirm("\nПереместить всё это в Корзину?") else {
                print("Отменено, ничего не удалено.")
                return Exit.ok
            }
        }
        // Если само приложение не убралось, его данные не трогаем.
        let first = execute([items[0]], mode: .userPicked)
        guard first.failures.isEmpty else {
            _ = summary(first)
            print("Перетащите приложение в Корзину через Finder: он запросит пароль. Данные приложения не тронуты.")
            return Exit.partial
        }
        var rest = execute(Array(items.dropFirst()), mode: .userPicked)
        rest.trashed += first.trashed
        rest.removed += first.removed
        return summary(rest)
    }

    func listCategories() -> Int32 {
        for g in Group.allCases {
            print(Term.bold(g.title) + Term.dim("  (\(g.rawValue))"))
            for c in Catalog.all where c.group == g {
                let mark = c.risk == .safe ? Term.green("сразу ") : Term.yellow("вручную")
                print("  \(Term.cyan(Format.pad(c.id, 15))) \(Format.pad(c.title, 32))  \(mark)  \(Term.dim(c.hint + (c.needsRoot ? "; через sudo" : "")))")
            }
        }
        return Exit.ok
    }
}
