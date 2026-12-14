import Foundation

public enum Simulators {
    struct Listing: Decodable {
        struct Device: Decodable {
            let udid: String
            let name: String
            let state: String
            let isAvailable: Bool?
            let lastUsedAt: String?
        }
        let devices: [String: [Device]]
    }

    static let maxIdleDays = 60.0

    static func stale(_ ctx: Context) -> [Item] {
        let r = Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"])
        guard r.status == 0 else { return [] }
        let found = parse(Data(r.output.utf8), home: ctx.home, now: ctx.now)
        return parallelMap(found) { f in
            Item(path: f.path, root: Paths.parent(f.path), bytes: DiskUsage.measure(f.path).bytes, disposal: .simctl, label: f.label)
        }
    }

    /// Устройства без runtime и выключенные устройства, которыми давно не пользовались.
    /// Если дата последнего запуска неизвестна, устройство не предлагается.
    static func parse(_ json: Data, home: String, now: Date) -> [(path: String, label: String)] {
        guard let list = try? JSONDecoder().decode(Listing.self, from: json) else { return [] }
        let iso = ISO8601DateFormatter()
        var out: [(String, String)] = []
        for (runtime, devices) in list.devices {
            let os = runtime.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
            for d in devices where d.state == "Shutdown" && UUID(uuidString: d.udid) != nil {
                let path = Paths.join(home, "Library/Developer/CoreSimulator/Devices/\(d.udid)")
                guard Paths.isDirectory(path) else { continue }
                if d.isAvailable == false {
                    out.append((path, "\(d.name), \(os), runtime удалён"))
                } else if let used = d.lastUsedAt.flatMap(iso.date(from:)) {
                    let days = now.timeIntervalSince(used) / 86400
                    if days >= maxIdleDays { out.append((path, "\(d.name), \(os), не запускался \(Int(days)) дн.")) }
                }
            }
        }
        return out.map { (path: $0.0, label: $0.1) }
    }
}
