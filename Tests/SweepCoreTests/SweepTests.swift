import Foundation
import Testing
@testable import SweepCore

/// Временная «домашняя папка»: настоящие данные тесты не видят.
final class FakeHome {
    let path: String
    init() {
        let p = NSTemporaryDirectory() + "macsweep-test-" + UUID().uuidString
        try! FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        path = Paths.resolve(p)!
    }
    deinit {
        _ = Shell.run("/bin/chmod", ["-R", "u+rwx", path])
        try? FileManager.default.removeItem(atPath: path)
    }

    func at(_ rel: String) -> String { Paths.join(path, rel) }
    func has(_ rel: String) -> Bool { Paths.exists(at(rel)) }

    @discardableResult
    func file(_ rel: String, _ content: String? = nil, daysOld: Double = 100) -> String {
        let p = at(rel)
        try! FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
        try! (content ?? String(repeating: "x", count: 5000)).write(toFile: p, atomically: false, encoding: .utf8)
        let d = Date().addingTimeInterval(-daysOld * 86400)
        try! FileManager.default.setAttributes([.modificationDate: d, .creationDate: d], ofItemAtPath: p)
        return p
    }

    func link(_ rel: String, to dest: String) {
        try! FileManager.default.createDirectory(atPath: Paths.parent(at(rel)), withIntermediateDirectories: true)
        try! FileManager.default.createSymbolicLink(atPath: at(rel), withDestinationPath: dest)
    }

    func context(apps: [Context.App] = [], processes: [String] = [], exclusions: String = "") -> Context {
        Context(home: path, apps: apps, processes: processes, exclusions: Context.parseExclusions(exclusions, home: path))
    }

    func scan(_ id: String, _ ctx: Context? = nil) -> Report {
        JunkScanner(ctx ?? context()).scan(Catalog.select([id]).categories)[0]
    }
}

func names(_ items: [Item]) -> [String] { items.map { Paths.name($0.path) }.sorted() }

let noEffects = Effects(trash: { _ in throw SafetyError("unexpected") }, deleteSimulator: { _ in throw SafetyError("unexpected") })

@Suite struct SafetyTests {
    let h = FakeHome()

    func refuses(_ rel: String, root: String = "", mode: SafetyGuard.Mode = .automatic) -> Bool {
        (try? SafetyGuard(h.context()).check(h.at(rel), root: h.at(root), mode: mode)) == nil
    }

    @Test func anchorsAndTheirParentsAreProtected() {
        h.file("Library/Caches/a/f")
        h.file("Library/Developer/Xcode/UserData/f")
        for rel in ["Library", "Library/Caches", "Library/Developer", "Library/Developer/Xcode"] {
            #expect(refuses(rel), "\(rel)")
            #expect(refuses(rel, mode: .userPicked), "\(rel)")
        }
        #expect(!refuses("Library/Caches/a"))
    }

    @Test func personalFoldersOnlyWhenUserPicked() {
        h.file("Documents/a.txt")
        h.file(".ssh/id")
        #expect(refuses("Documents/a.txt"))
        #expect(!refuses("Documents/a.txt", mode: .userPicked))
        #expect(refuses(".ssh/id", mode: .userPicked))
    }

    @Test func refusesEscapes() {
        h.file("Library/Caches/a/f")
        h.file("Documents/a.txt")
        #expect(refuses("Library/Caches/../../Documents/a.txt", root: "Library/Caches"))
        #expect(refuses("Documents/a.txt", root: "Library/Caches"))
        let g = SafetyGuard(h.context())
        #expect(throws: SafetyError.self) { try g.check("/usr/bin/true", root: "/usr/bin", mode: .userPicked) }
        #expect(throws: SafetyError.self) { try g.check("/Library/Caches/x", root: "/Library/Caches") }
    }

    @Test func symlinkedParentCannotRedirectDeletion() {
        h.file("Documents/real/Cache/secret")
        h.link("Library/Application Support/Evil", to: h.at("Documents/real"))
        let r = h.scan("electron")
        #expect(r.items.isEmpty)
        let item = Item(path: h.at("Library/Application Support/Evil/Cache"), root: h.at("Library/Application Support"), bytes: 1, disposal: .delete)
        let res = Cleaner(h.context(), effects: noEffects).clean([item])
        #expect(res.failures.count == 1)
        #expect(h.has("Documents/real/Cache/secret"))
    }

    @Test func deletingSymlinkKeepsItsTarget() {
        h.file("Documents/keep.txt")
        h.link("Library/Caches/Homebrew/link", to: h.at("Documents"))
        let item = Item(path: h.at("Library/Caches/Homebrew/link"), root: h.at("Library/Caches/Homebrew"), bytes: 1, disposal: .delete)
        #expect(Cleaner(h.context(), effects: noEffects).clean([item]).failures.isEmpty)
        #expect(!h.has("Library/Caches/Homebrew/link"))
        #expect(h.has("Documents/keep.txt"))
    }
}

@Suite struct ScanTests {
    let h = FakeHome()

    @Test func cachesKeepSystemValuableRunningAndFresh() {
        for n in ["com.foo.old", "com.apple.thing", "JetBrains", "pypoetry", "com.run.app", "com.run.app.ShipIt", "Homebrew"] {
            h.file("Library/Caches/\(n)/f")
        }
        h.file("Library/Caches/com.fresh/f", daysOld: 0)
        let r = h.scan("caches", h.context(apps: [.init(bundleID: "com.run.app", name: "Run")]))
        #expect(names(r.items) == ["com.foo.old"])
        #expect(names(r.skipped) == ["com.fresh", "com.run.app", "com.run.app.ShipIt"])
    }

    @Test func logsDescendIntoFreshFolders() {
        h.file("Library/Logs/App/old.log")
        h.file("Library/Logs/App/new.log", daysOld: 0)
        h.file("Library/Logs/macsweep/history.log")
        #expect(names(h.scan("logs").items) == ["old.log"])
    }

    @Test func runningProcessProtectsNpx() {
        h.file(".npm/_npx/aaa/f")
        h.file(".npm/_npx/bbb/f")
        let r = h.scan("node", h.context(processes: ["12 node \(h.at(".npm/_npx/aaa/node_modules/.bin/mcp"))"]))
        #expect(names(r.items) == ["bbb"])
    }

    @Test func openFilesProtectTheirFolders() {
        h.file("Library/Caches/com.busy/db-shm")
        h.file("Library/Caches/com.idle/f")
        h.file("Library/Logs/App/open.log")
        h.file("Library/Logs/App/closed.log")
        var ctx = h.context()
        ctx.setOpenFiles([h.at("Library/Caches/com.busy/db-shm"), h.at("Library/Logs/App/open.log")])
        #expect(names(h.scan("caches", ctx).items) == ["com.idle"])
        #expect(names(h.scan("logs", ctx).items) == ["closed.log"])
    }

    @Test func tempTakesOnlyBundleFoldersAndOldFiles() {
        for p in ["C/homed/f", "C/com.apple.x/f", "C/com.foo.app/f", "T/old.pdf"] { h.file(p) }
        h.file("T/new.pdf", daysOld: 1)
        var ctx = h.context()
        #expect(h.scan("temp", ctx).items.isEmpty)
        ctx.userCacheDir = h.at("C")
        ctx.userTempDir = h.at("T")
        #expect(names(h.scan("temp", ctx).items) == ["com.foo.app", "old.pdf"])
    }

    @Test func browserIsSkippedWhileRunning() {
        h.file("Library/Caches/Google/Chrome/f")
        h.file("Library/Caches/Google/AndroidStudio/LocalHistory/f")
        #expect(names(h.scan("browsers").items) == ["Chrome"])
        #expect(h.scan("browsers", h.context(apps: [.init(bundleID: "com.google.Chrome", name: "Chrome")])).items.isEmpty)
    }

    @Test func electronHonoursSingletonLock() {
        h.file("Library/Application Support/Live/Cache/f")
        h.link("Library/Application Support/Live/SingletonLock", to: "my-host-\(getpid())")
        h.file("Library/Application Support/Dead/Cache/f")
        h.link("Library/Application Support/Dead/SingletonLock", to: "my-host-99999999")
        #expect(h.scan("electron").items.map(\.path) == [h.at("Library/Application Support/Dead/Cache")])
    }

    @Test func downloadsTakeOnlyOldInstallers() {
        h.file("Downloads/old.dmg")
        h.file("Downloads/new.dmg", daysOld: 2)
        h.file("Downloads/report.pdf")
        h.file("Downloads/photos.zip")
        let r = h.scan("downloads")
        #expect(names(r.items) == ["old.dmg"])
        #expect(r.items[0].disposal == .trash)
    }

    @Test func exclusionsProtectItemParentAndContents() {
        h.file("Library/Caches/com.a/f")
        h.file("Library/Caches/com.b/deep/f")
        h.file("Library/Caches/com.c/f")
        h.file("Library/Caches/com.d/f")
        let r = h.scan("caches", h.context(exclusions: "# c\n~/Library/Caches/com.a/\n~/Library/Caches/com.b/deep\n~/Library/Caches/*.c\n"))
        #expect(names(r.items) == ["com.d"])
    }

    @Test func rootCategoriesNeedSudo() {
        let r = h.scan("system-logs")
        #expect(r.items.isEmpty)
        #expect(r.skipped.allSatisfy { $0.skipped == JunkScanner.needsRootReason })
    }

    @Test func categoriesNeverOverlap() {
        // Создаём по файлу под каждое правило и убеждаемся, что ни один путь не попал в две категории.
        for rule in Catalog.all.flatMap(\.rules) where !rule.pattern.hasPrefix("/") && !rule.pattern.hasPrefix("$") && !rule.needsFullDisk {
            let p = rule.pattern.replacingOccurrences(of: "*", with: "sample")
            let leaf = Paths.name(p)
            h.file(["dmg", "pkg", "xip", "crdownload", "part", "download", "ipsw"].contains((leaf as NSString).pathExtension) ? p : p + "/f")
        }
        let paths = JunkScanner(h.context()).scan(Catalog.all.filter { $0.source == .rules }).flatMap(\.items).map(\.path)
        #expect(paths.count > 60)
        for (i, a) in paths.enumerated() {
            for b in paths[(i + 1)...] { #expect(a != b && !Paths.isInside(a, b) && !Paths.isInside(b, a), "\(a) / \(b)") }
        }
    }

    @Test func catalogIdsAreUnique() {
        let ids = Catalog.all.map(\.id) + Group.allCases.map(\.rawValue)
        #expect(Set(ids).count == ids.count)
        #expect(Catalog.select(["apps", "nope"]).unknown == ["nope"])
    }

    @Test func staleSimulators() {
        let old = UUID().uuidString, fresh = UUID().uuidString, never = UUID().uuidString, booted = UUID().uuidString, gone = UUID().uuidString
        for u in [old, fresh, never, booted, gone] { h.file("Library/Developer/CoreSimulator/Devices/\(u)/data") }
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-0":[
        {"udid":"\(old)","name":"Old","state":"Shutdown","isAvailable":true,"lastUsedAt":"2026-01-01T00:00:00Z"},
        {"udid":"\(fresh)","name":"Fresh","state":"Shutdown","isAvailable":true,"lastUsedAt":"2026-11-30T00:00:00Z"},
        {"udid":"\(never)","name":"Never","state":"Shutdown","isAvailable":true},
        {"udid":"\(booted)","name":"Booted","state":"Booted","isAvailable":true,"lastUsedAt":"2026-01-01T00:00:00Z"},
        {"udid":"\(gone)","name":"Gone","state":"Shutdown","isAvailable":false},
        {"udid":"../../../../Documents","name":"Evil","state":"Shutdown","isAvailable":false}]}}
        """
        let now = ISO8601DateFormatter().date(from: "2026-12-14T00:00:00Z")!
        let r = Simulators.parse(Data(json.utf8), home: h.path, now: now)
        #expect(Set(r.map { Paths.name($0.path) }) == [old, gone])
    }
}

@Suite struct CleanTests {
    let h = FakeHome()

    @Test func cleansOnlyScannedItemsAndLogs() {
        h.file("Library/Caches/com.foo/f")
        h.file("Library/Caches/com.apple.x/f")
        let r = h.scan("caches")
        let res = Cleaner(h.context(), effects: noEffects).clean(r.items)
        #expect(res.failures.isEmpty && res.removed == 1 && res.freed == r.bytes && res.freed > 0)
        #expect(!h.has("Library/Caches/com.foo") && h.has("Library/Caches/com.apple.x/f"))
        let log = try! String(contentsOfFile: Cleaner.logFile(h.context()), encoding: .utf8)
        #expect(log.contains("com.foo"))
    }

    @Test func removesReadOnlyTrees() {
        h.file("Library/Caches/Homebrew/mod/ro/f")
        chmod(h.at("Library/Caches/Homebrew/mod/ro"), 0o555)
        let res = Cleaner(h.context(), effects: noEffects).clean(h.scan("homebrew").items)
        #expect(res.failures.isEmpty)
        #expect(!h.has("Library/Caches/Homebrew/mod"))
    }

    @Test func lockedFileDoesNotStopTheRest() {
        let locked = h.file("Library/Caches/Homebrew/pkg/a-locked")
        h.file("Library/Caches/Homebrew/pkg/b")
        chflags(locked, UInt32(UF_IMMUTABLE))
        defer { chflags(locked, 0) }
        let items = h.scan("homebrew").items
        let res = Cleaner(h.context(), effects: noEffects).clean(items)
        #expect(res.failures.count == 1)
        #expect(!h.has("Library/Caches/Homebrew/pkg/b") && h.has("Library/Caches/Homebrew/pkg/a-locked"))
        #expect(res.freed > 0 && res.freed < items[0].bytes)
    }

    @Test func carefulItemsGoToTrash() {
        h.file("Downloads/old.dmg")
        let seen = Locked([String]())
        let fx = Effects(trash: { p in seen.with { $0.append(p) } }, deleteSimulator: { _ in })
        let res = Cleaner(h.context(), effects: fx).clean(h.scan("downloads").items)
        #expect(seen.with { $0 } == [h.at("Downloads/old.dmg")])
        #expect(res.freed == 0 && res.trashed > 0)
        #expect(h.has("Downloads/old.dmg"))
    }

    @Test func hardLinksOutsideAreNotCounted() {
        let a = h.file("Library/Caches/Homebrew/a")
        link(a, h.at("outside"))
        #expect(DiskUsage.measure(h.at("Library/Caches/Homebrew")).bytes == 0)
        link(a, h.at("Library/Caches/Homebrew/b"))
        #expect(DiskUsage.measure(h.at("Library/Caches/Homebrew")).bytes == 0)
        unlink(h.at("outside"))
        #expect(DiskUsage.measure(h.at("Library/Caches/Homebrew")).bytes > 0)
    }
}

@Suite struct AppTests {
    let h = FakeHome()

    func app(_ name: String, _ id: String) -> InstalledApp {
        let p = h.at("Applications/\(name).app")
        h.file("Applications/\(name).app/Contents/bin")
        (["CFBundleIdentifier": id] as NSDictionary).write(toFile: p + "/Contents/Info.plist", atomically: true)
        return InstalledApp(path: p, bundleID: id, name: name)
    }

    @Test func uninstallDoesNotTouchSiblingApps() {
        let main = app("Foo", "com.acme.foo")
        _ = app("Foo Beta", "com.acme.foo.beta")
        _ = app("System", "com.apple.system")
        for p in ["Caches/com.acme.foo/f", "Caches/com.acme.foo.ShipIt/f", "Caches/com.acme.foo.beta/f", "Caches/com.acme.foobar/f",
                  "Preferences/com.acme.foo.plist", "Preferences/com.acme.foo.beta.plist", "Application Support/Foo/f", "Application Support/Foo Beta/f"] {
            h.file("Library/" + p)
        }
        let tool = Uninstaller(h.context())
        let all = tool.installed(roots: [h.at("Applications")])
        #expect(all.map(\.name) == ["Foo", "Foo Beta"])
        let plan = tool.plan(main, installed: all)
        #expect(plan[0].path == main.path)
        #expect(Set(plan.dropFirst().map { $0.path.replacingOccurrences(of: h.at("Library/"), with: "") }) == [
            "Caches/com.acme.foo", "Caches/com.acme.foo.ShipIt", "Preferences/com.acme.foo.plist", "Application Support/Foo",
        ])
        #expect(plan.allSatisfy { $0.disposal == .trash })
        #expect(Uninstaller.match("foo", in: all).map(\.name) == ["Foo"])
        #expect(Uninstaller.match("fo", in: all).count == 2)
    }

    @Test func preferencePanesCountAsInstalled() {
        h.file("Library/PreferencePanes/Fuse.prefPane/Contents/x")
        (["CFBundleIdentifier": "io.fuse.pane"] as NSDictionary)
            .write(toFile: h.at("Library/PreferencePanes/Fuse.prefPane/Contents/Info.plist"), atomically: true)
        #expect(Leftovers.knownIDs(h.context()).contains("io.fuse.pane"))
    }

    @Test func leftoversAreConservative() {
        for n in ["com.gone.app", "com.acme.other", "com.registered.app", "com.apple.foo", "Some App", "org.cups.PrintingPrefs"] {
            h.file("Library/Application Support/\(n)/f")
        }
        h.file("Library/Application Support/com.recent.app/f", daysOld: 3)
        h.file("Library/Preferences/com.gone.app.plist")
        let bin = h.file("bin/tool")
        for (n, prog) in [("ok", bin), ("broken", "/nonexistent/tool"), ("external", "/Volumes/Disk/tool")] {
            h.file("Library/LaunchAgents/\(n).plist")
            (["ProgramArguments": [prog]] as NSDictionary).write(toFile: h.at("Library/LaunchAgents/\(n).plist"), atomically: true)
        }
        let found = Leftovers(h.context(), installedIDs: ["com.acme.foo"]) { $0 == "com.registered.app" }.find()
        #expect(names(found) == ["broken.plist", "com.gone.app", "com.gone.app.plist"])
        #expect(found.allSatisfy { $0.disposal == .trash })
    }
}

@Suite struct FileTests {
    let h = FakeHome()

    @Test func duplicatesKeepOldestAndSkipPackages() {
        let body = String(repeating: "a", count: 100_000)
        h.file("Documents/orig.txt", body, daysOld: 50)
        h.file("Downloads/copy.txt", body, daysOld: 5)
        h.file("Downloads/tail.txt", String(body.dropLast()) + "b", daysOld: 5)
        h.file("Pictures/L.photoslibrary/x", body)
        h.file("code/node_modules/x", body)
        h.file("Library/x", body)
        link(h.at("Documents/orig.txt"), h.at("Documents/hard.txt"))
        let r = Duplicates.find(in: h.path, ctx: h.context(), minBytes: 1000)
        #expect(r.count == 1)
        #expect(r.first?.copies == [h.at("Downloads/copy.txt")])
    }

    @Test func largeFilesRespectFilters() {
        let big = String(repeating: "z", count: 300_000)
        h.file("Movies/old.mov", big)
        h.file("Library/hidden.bin", big)
        h.file("Movies/small.mov")
        let find = { (lib: Bool) in names(LargeFiles.find(in: h.path, ctx: h.context(), minBytes: 200_000, includeLibrary: lib).map {
            Item(path: $0.path, root: "", bytes: $0.bytes, disposal: .trash) }) }
        #expect(find(false) == ["old.mov"])
        #expect(find(true) == ["hidden.bin", "old.mov"])
    }
}
