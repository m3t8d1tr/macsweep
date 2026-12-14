import CryptoKit
import Foundation

public struct DuplicateSet: Sendable, Codable {
    public let bytes: Int64
    /// Самая старая копия: её всегда оставляем.
    public let keep: String
    public let copies: [String]
    public var wasted: Int64 { bytes * Int64(copies.count) }
}

public enum Duplicates {
    /// Папки-документы macOS выглядят как один файл; удалять что-то изнутри нельзя.
    static let packages = LargeFiles.opaque + [
        "app", "framework", "bundle", "xcodeproj", "xcworkspace", "xcarchive", "pages", "numbers", "key", "rtfd",
        "plugin", "kext", "pkg", "playground", "band", "lrdata", "sketch", "aplibrary", "theater",
    ]
    static let skipDirs: Set<String> = ["node_modules", "Pods", "venv", "__pycache__", "DerivedData", "site-packages"]

    private struct File: Sendable {
        let path: String
        let size: Int64
        let born: Date
    }

    public static func find(in root: String, ctx: Context, minBytes: Int64) -> [DuplicateSet] {
        let library = Paths.join(ctx.home, "Library")
        var bySize: [Int64: [File]] = [:]
        var inodes = Set<UInt64>()
        DiskUsage.walk(root) { ent, info in
            let path = String(cString: ent.pointee.fts_path)
            let name = Paths.name(path)
            if info == FTS_D {
                if ent.pointee.fts_level == 0 { return .proceed }
                let ext = (name as NSString).pathExtension.lowercased()
                return name.hasPrefix(".") || path == library || skipDirs.contains(name) || packages.contains(ext) ? .skip : .proceed
            }
            guard info == FTS_F, !name.hasPrefix("."), let st = ent.pointee.fts_statp?.pointee,
                  st.st_size >= max(1, minBytes), st.st_blocks > 0 else { return .proceed } // 0 блоков — файл только в iCloud
            if st.st_nlink > 1 && !inodes.insert(st.st_ino).inserted { return .proceed }
            guard !ctx.isExcluded(path) else { return .proceed }
            bySize[Int64(st.st_size), default: []].append(File(path: path, size: Int64(st.st_size), born: DiskUsage.date(st.st_birthtimespec)))
            return .proceed
        }
        // Сначала сравниваем начало файла, полностью читаем только совпавшие.
        let heads = regroup(bySize.values.filter { $0.count > 1 }, limit: 65536)
        return regroup(heads, limit: nil).map { group in
            let sorted = group.sorted { ($0.born, $0.path) < ($1.born, $1.path) }
            return DuplicateSet(bytes: sorted[0].size, keep: sorted[0].path, copies: sorted.dropFirst().map(\.path))
        }.sorted { $0.wasted > $1.wasted }
    }

    private static func regroup(_ groups: [[File]], limit: Int?) -> [[File]] {
        let flat = groups.enumerated().flatMap { i, g in g.map { (i, $0) } }
        let hashes = parallelMap(flat.map(\.1.path)) { hash($0, limit: limit) }
        var out: [String: [File]] = [:]
        for ((i, file), h) in zip(flat, hashes) {
            if let h { out["\(i)-\(h)", default: []].append(file) }
        }
        return out.values.filter { $0.count > 1 }
    }

    public static func hash(_ path: String, limit: Int? = nil) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var sha = SHA256()
        var left = limit ?? Int.max
        var buf = [UInt8](repeating: 0, count: 1 << 18)
        while left > 0 {
            let n = read(fd, &buf, min(buf.count, left))
            if n < 0 { return nil }
            if n == 0 { break }
            buf.withUnsafeBytes { sha.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
            left -= n
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
