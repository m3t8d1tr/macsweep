import Foundation

public struct LargeFile: Sendable, Codable {
    public let path: String
    public let bytes: Int64
    /// Последнее открытие или изменение.
    public let lastUsed: Date
}

public enum LargeFiles {
    /// Библиотеки macOS: внутрь не заходим, чтобы никто не удалил часть медиатеки.
    static let opaque = ["photoslibrary", "musiclibrary", "tvlibrary", "fcpbundle", "imovielibrary", "logicx", "sparsebundle"]

    public static func find(in root: String, ctx: Context, minBytes: Int64, unusedDays: Int = 0, includeLibrary: Bool = false) -> [LargeFile] {
        let library = Paths.join(ctx.home, "Library")
        let trash = Paths.join(ctx.home, ".Trash")
        let cutoff = ctx.now.addingTimeInterval(-Double(unusedDays) * 86400)
        var out: [LargeFile] = []
        DiskUsage.walk(root) { ent, info in
            let path = String(cString: ent.pointee.fts_path)
            if info == FTS_D {
                if ent.pointee.fts_level == 0 { return .proceed }
                if path == trash || (path == library && !includeLibrary) { return .skip }
                if opaque.contains((path as NSString).pathExtension.lowercased()) { return .skip }
                return .proceed
            }
            guard info == FTS_F, let st = ent.pointee.fts_statp?.pointee else { return .proceed }
            let bytes = Int64(st.st_blocks) * 512
            guard bytes >= minBytes else { return .proceed }
            let used = max(DiskUsage.date(st.st_atimespec), DiskUsage.date(st.st_mtimespec))
            if (unusedDays == 0 || used < cutoff) && !ctx.isExcluded(path) {
                out.append(LargeFile(path: path, bytes: bytes, lastUsed: used))
            }
            return .proceed
        }
        return out.sorted { $0.bytes > $1.bytes }
    }
}
