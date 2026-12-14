import Foundation

public enum Risk: String, Sendable, Codable {
    /// Восстановится само; выбрано по умолчанию.
    case safe
    /// Пользователь должен посмотреть и выбрать сам.
    case careful
}

public enum Disposal: String, Sendable, Codable {
    case delete, trash, simctl
}

public enum Group: String, Sendable, Codable, CaseIterable {
    case system, apps, internet, files, dev

    public var title: String {
        switch self {
        case .system: "Система"
        case .apps: "Приложения"
        case .internet: "Интернет и общение"
        case .files: "Личные файлы"
        case .dev: "Разработка"
        }
    }
}

public struct Rule: Sendable {
    /// Шаблон относительно домашней папки, либо абсолютный, либо от `$CACHE` / `$TEMP` (папки пользователя в /var/folders).
    public var pattern: String
    /// Имена (с `*`), которые правило не трогает.
    public var keep: [String] = []
    /// Не трогать то, что менялось за последние N дней.
    public var minAgeDays = 0
    /// Если папка слишком свежая, поискать старое внутри неё.
    public var descend = false
    /// Не трогать, пока запущено одно из приложений.
    public var busyApps: [String] = []
    /// Не трогать, пока есть процесс с такой подстрокой в команде.
    public var busyProcess: String? = nil
    /// Пропускать, если запущено приложение, которому принадлежит папка.
    public var ownerCheck = false
    /// Чужие контейнеры: без Full Disk Access macOS показала бы запрос на каждое приложение.
    public var needsFullDisk = false

    /// Абсолютный шаблон; nil — нужная папка в этом контексте неизвестна.
    func absolutePattern(_ ctx: Context) -> String? {
        if pattern.hasPrefix("/") { return pattern }
        if pattern.hasPrefix("$CACHE/") { return ctx.userCacheDir.map { $0 + pattern.dropFirst(6) } }
        if pattern.hasPrefix("$TEMP/") { return ctx.userTempDir.map { $0 + pattern.dropFirst(5) } }
        return Paths.join(ctx.home, pattern)
    }

    /// Постоянная часть шаблона: удалять разрешено только внутри неё.
    static func root(of pattern: String) -> String {
        let parts = pattern.split(separator: "/").map(String.init)
        let fixed = parts.prefix { !$0.contains("*") }
        return "/" + (fixed.count == parts.count ? fixed.dropLast() : fixed).joined(separator: "/")
    }
}

public struct JunkCategory: Sendable {
    public enum Source: Sendable { case rules, simulators, leftovers }

    public let id: String
    public let group: Group
    public let title: String
    public let hint: String
    public let risk: Risk
    public var disposal: Disposal = .delete
    public var rules: [Rule] = []
    public var source: Source = .rules
    /// Файлы принадлежат root: чистится только через sudo.
    public var needsRoot = false
}

public enum Catalog {
    static let xcode = ["com.apple.dt.Xcode"]

    private static func rules(_ patterns: [String], _ tweak: (inout Rule) -> Void = { _ in }) -> [Rule] {
        patterns.map { p in
            var r = Rule(pattern: p)
            tweak(&r)
            return r
        }
    }

    /// Данные в ~/Library/Caches, которые кэшем не являются или принадлежат системе.
    static let keepInCaches = [
        "com.apple.*", ".*", "CloudKit", "FamilyCircle", "familycircled", "GeoServices", "PassKit", "GameKit",
        "Animoji", "askpermissiond", "TemporaryItems", "developer.apple.*",
        "JetBrains", // LocalHistory: история правок
        "Google", // AndroidStudio/LocalHistory; кэш Chrome описан отдельно
        "pypoetry", // virtualenvs: рабочие окружения
    ]

    /// Браузеры: папка в Caches, папка профилей в Application Support, bundle id.
    static let browsers: [(cache: String?, profiles: String?, id: String)] = [
        ("Google/Chrome", "Google/Chrome", "com.google.Chrome"),
        ("Firefox", nil, "org.mozilla.firefox"),
        ("Yandex/YandexBrowser", "Yandex/YandexBrowser", "ru.yandex.desktop.yandex-browser"),
        ("BraveSoftware/Brave-Browser", "BraveSoftware/Brave-Browser", "com.brave.Browser"),
        ("Microsoft Edge", "Microsoft Edge", "com.microsoft.edgemac"),
        ("Arc", "Arc/User Data", "company.thebrowser.Browser"),
        ("Comet", "Comet", "ai.perplexity.comet"),
        ("com.operasoftware.Opera", nil, "com.operasoftware.Opera"),
    ]

    static let electronDirs = ["Cache", "Code Cache", "GPUCache", "CachedData", "DawnGraphiteCache", "DawnWebGPUCache"]

    static let system: [JunkCategory] = [
        JunkCategory(id: "logs", group: .system, title: "Логи и отчёты о сбоях", hint: "старше 7 дней",
                 risk: .safe, rules: rules(["Library/Logs/*"]) {
                     $0.keep = ["macsweep", ".*", "com.apple.*", "*.plist"]
                     $0.minAgeDays = 7
                     $0.descend = true
                 }),
        JunkCategory(id: "temp", group: .system, title: "Временные файлы", hint: "кэш в /var/folders, не менялся 3+ дня",
                 risk: .safe, rules: rules(["$CACHE/*.*", "$TEMP/*"]) {
                     $0.keep = ["com.apple.*", ".*", "TemporaryItems"]
                     $0.minAgeDays = 3
                     $0.ownerCheck = true
                 }),
        JunkCategory(id: "system-caches", group: .system, title: "Общие кэши /Library", hint: "кэши программ для всех пользователей",
                 risk: .safe, rules: rules(["/Library/Caches/*"]) {
                     $0.keep = ["com.apple.*", ".*", "ColorSync", "Desktop Pictures"]
                     $0.minAgeDays = 1
                 }, needsRoot: true),
        JunkCategory(id: "system-logs", group: .system, title: "Системные логи", hint: "старше 7 дней",
                 risk: .safe, rules: rules(["/Library/Logs/*", "/private/var/log/*.gz", "/private/var/log/*.bz2"]) {
                     $0.keep = ["macsweep", ".*", "com.apple.*", "*.plist"]
                     $0.minAgeDays = 7
                     $0.descend = true
                 }, needsRoot: true),
        JunkCategory(id: "trash", group: .system, title: "Корзина", hint: "файлы удалятся безвозвратно",
                 risk: .careful, rules: rules([".Trash/*"])),
    ]

    static let apps: [JunkCategory] = [
        JunkCategory(id: "electron", group: .apps, title: "Кэш Electron-приложений", hint: "Discord, Slack, Postman, VS Code и т. п.",
                 risk: .safe, rules: rules(electronDirs.flatMap {
                     ["Library/Application Support/*/\($0)", "Library/Application Support/*/Partitions/*/\($0)"]
                 }) { $0.ownerCheck = true }),
        JunkCategory(id: "sandbox-caches", group: .apps, title: "Кэш приложений из App Store", hint: "папки Caches внутри контейнеров",
                 risk: .safe, rules: rules(["Library/Containers/*/Data/Library/Caches/*"]) {
                     $0.ownerCheck = true
                     $0.minAgeDays = 1
                     $0.keep = ["com.apple.*"]
                     $0.needsFullDisk = true
                 }),
        JunkCategory(id: "media", group: .apps, title: "Медиакэш Adobe и Steam", hint: "превью и веб-кэш создадутся заново",
                 risk: .safe, rules: rules(["Media Cache Files", "Media Cache", "Peak Files"].map { "Library/Application Support/Adobe/Common/\($0)/*" }) { $0.minAgeDays = 1 }
                    + rules(["appcache/httpcache", "config/htmlcache/Cache", "config/htmlcache/Code Cache"]
                        .map { "Library/Application Support/Steam/\($0)" }) { $0.busyApps = ["com.valvesoftware.steam"] }),
        JunkCategory(id: "leftovers", group: .apps, title: "Остатки удалённых программ", hint: "настройки и данные без приложения, битый автозапуск",
                 risk: .careful, disposal: .trash, source: .leftovers),
    ]

    static let internet: [JunkCategory] = [
        JunkCategory(id: "browsers", group: .internet, title: "Кэш браузеров", hint: "пароли, вкладки и история не затрагиваются",
                 risk: .safe, rules: browsers.flatMap { b -> [Rule] in
                     let cache = b.cache.map { ["Library/Caches/\($0)"] } ?? []
                     let profile = b.profiles.map { p in
                         ["Code Cache", "GPUCache"].map { "Library/Application Support/\(p)/*/\($0)" }
                             + ["ShaderCache", "GrShaderCache", "GraphiteDawnCache"].map { "Library/Application Support/\(p)/\($0)" }
                     } ?? []
                     return rules(cache + profile) { $0.busyApps = [b.id] }
                 }),
        JunkCategory(id: "messengers", group: .internet, title: "Медиа Telegram", hint: "скачается из облака, кроме секретных чатов",
                 risk: .careful, rules: rules(["cache", "media_cache"].map { "Library/Application Support/Telegram Desktop/tdata/user_data*/\($0)" }) {
                     $0.busyApps = ["com.tdesktop.Telegram"]
                 } + rules(["Library/Group Containers/*.ru.keepcoder.Telegram/*/account-*/postbox/media"]) {
                     $0.busyApps = ["ru.keepcoder.Telegram"]
                     $0.needsFullDisk = true
                 }),
        JunkCategory(id: "mail", group: .internet, title: "Вложения Почты", hint: "копии открытых вложений старше 30 дней",
                 risk: .careful, disposal: .trash, rules: rules(["Library/Containers/com.apple.mail/Data/Library/Mail Downloads/*"]) {
                     $0.minAgeDays = 30
                     $0.needsFullDisk = true
                 }),
    ]

    static let files: [JunkCategory] = [
        JunkCategory(id: "downloads", group: .files, title: "Установщики и недокачанное", hint: "dmg, pkg, xip, crdownload в Загрузках старше 30 дней",
                 risk: .careful, disposal: .trash, rules: rules(["dmg", "pkg", "xip", "crdownload", "part", "download"].map { "Downloads/*.\($0)" }) { $0.minAgeDays = 30 }),
        JunkCategory(id: "ios-backups", group: .files, title: "Резервные копии iPhone и iPad", hint: "убедитесь, что есть более новая копия",
                 risk: .careful, disposal: .trash, rules: rules(["Library/Application Support/MobileSync/Backup/*"]) { $0.needsFullDisk = true }),
        JunkCategory(id: "firmware", group: .files, title: "Прошивки iPhone и iPad", hint: "файлы ipsw, скачаются заново при восстановлении",
                 risk: .safe, rules: rules(["iPhone", "iPad"].map { "Library/iTunes/\($0) Software Updates/*.ipsw" })),
    ]

    static let dev: [JunkCategory] = [
        JunkCategory(id: "xcode", group: .dev, title: "Xcode: DerivedData", hint: "пересоберётся при следующей сборке",
                 risk: .safe, rules: rules(["Library/Developer/Xcode/DerivedData/*", "Library/Developer/CoreSimulator/Caches/*"]) { $0.busyApps = xcode }),
        JunkCategory(id: "swift", group: .dev, title: "SwiftPM, CocoaPods, Carthage", hint: "пакеты скачаются заново",
                 risk: .safe, rules: rules(["Library/Caches/org.swift.swiftpm", "Library/Caches/CocoaPods",
                    "Library/Caches/org.carthage.CarthageKit", ".cache/swifterpm"]) { $0.busyApps = xcode }),
        JunkCategory(id: "homebrew", group: .dev, title: "Homebrew", hint: "скачанные архивы пакетов",
                 risk: .safe, rules: rules(["Library/Caches/Homebrew/*"])),
        JunkCategory(id: "node", group: .dev, title: "npm, Yarn, Bun, node-gyp", hint: "пакеты скачаются заново",
                 risk: .safe, rules: rules([".npm/_cacache", ".npm/_npx/*", ".npm/_prebuilds", "Library/Caches/Yarn",
                    ".yarn/berry/cache", ".bun/install/cache", "Library/Caches/bun", "Library/Caches/node-gyp",
                    "Library/Caches/typescript"])),
        JunkCategory(id: "python", group: .dev, title: "pip, uv, Poetry", hint: "виртуальные окружения не затрагиваются",
                 risk: .safe, rules: rules(["Library/Caches/pip", ".cache/pip", ".cache/uv",
                    "Library/Caches/pypoetry/cache", "Library/Caches/pypoetry/artifacts"])),
        JunkCategory(id: "gradle", group: .dev, title: "Gradle", hint: "зависимости скачаются заново",
                 risk: .safe, rules: rules([".gradle/caches/*", ".gradle/daemon/*", ".gradle/wrapper/dists/*"]) { $0.busyProcess = "GradleDaemon" }),
        JunkCategory(id: "go-rust", group: .dev, title: "Go и Rust", hint: "кэш сборки Go, исходники crates",
                 risk: .safe, rules: rules(["Library/Caches/go-build", "Library/Caches/goimports", "Library/Caches/gopls",
                    ".cargo/registry/cache", ".cargo/registry/src", ".cargo/git/checkouts"])),
        JunkCategory(id: "simulators", group: .dev, title: "Старые симуляторы iOS", hint: "не запускались 60+ дней; данные в них пропадут",
                 risk: .careful, disposal: .simctl, source: .simulators),
        JunkCategory(id: "device-support", group: .dev, title: "Xcode: DeviceSupport", hint: "скачается при подключении устройства",
                 risk: .careful, rules: rules(["iOS", "watchOS", "tvOS", "visionOS"].map { "Library/Developer/Xcode/\($0) DeviceSupport/*" }) { $0.busyApps = xcode }),
        JunkCategory(id: "archives", group: .dev, title: "Xcode: архивы сборок", hint: "внутри dSYM для разбора крашей; старше 90 дней",
                 risk: .careful, disposal: .trash, rules: rules(["Library/Developer/Xcode/Archives/*/*.xcarchive"]) { $0.minAgeDays = 90 }),
        JunkCategory(id: "test-browsers", group: .dev, title: "Браузеры Playwright, Puppeteer", hint: "вернутся после повторной установки",
                 risk: .careful, rules: rules([".cache/puppeteer/*", ".cache/selenium/*", "Library/Caches/ms-playwright/*",
                    "Library/Caches/ms-playwright-go/*", "Library/Caches/Cypress/*"])),
    ]

    public static let all: [JunkCategory] = {
        // Всё, что описано точными правилами, общая категория не трогает.
        let claimed = (system + apps + internet + files + dev).flatMap(\.rules).filter { !$0.pattern.hasPrefix("/") }.compactMap { r -> String? in
            let parts = r.pattern.split(separator: "/").map(String.init)
            return parts.count > 2 && parts[0] == "Library" && parts[1] == "Caches" ? parts[2] : nil
        }
        let caches = JunkCategory(id: "caches", group: .apps, title: "Кэш приложений", hint: "~/Library/Caches, кроме системного и свежего",
                              risk: .safe, rules: rules(["Library/Caches/*"]) {
                                  $0.keep = keepInCaches + claimed
                                  $0.minAgeDays = 1
                                  $0.ownerCheck = true
                              })
        return system + [caches] + apps + internet + files + dev
    }()

    /// Категории по их id или id раздела; неизвестные имена возвращаются отдельно.
    public static func select(_ ids: [String]) -> (categories: [JunkCategory], unknown: [String]) {
        let unknown = ids.filter { id in !all.contains { $0.id == id || $0.group.rawValue == id } }
        return (all.filter { ids.contains($0.id) || ids.contains($0.group.rawValue) }, unknown)
    }
}
