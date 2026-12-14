import Foundation

public struct Usage: Sendable {
    public var bytes: Int64 = 0
    public var files = 0
    /// Самая свежая дата изменения файла внутри.
    public var newest = Date.distantPast
}

public enum DiskUsage {
    /// Место, которое реально освободится: считаются выделенные блоки, а файл с жёсткими ссылками
    /// учитывается, только если все его ссылки лежат внутри `path` (важно для pnpm и uv).
    public static func measure(_ path: String) -> Usage {
        var usage = Usage()
        var links: [UInt64: UInt16] = [:]
        var rootDate = Date.distantPast
        walk(path) { ent, info in
            guard let st = ent.pointee.fts_statp?.pointee else { return .proceed }
            if info == FTS_D {
                if ent.pointee.fts_level == 0 { rootDate = date(st.st_mtimespec) }
                return .proceed
            }
            let size = Int64(st.st_blocks) * 512
            if st.st_nlink > 1 {
                links[st.st_ino, default: 0] += 1
                if links[st.st_ino] == st.st_nlink { usage.bytes += size }
            } else {
                usage.bytes += size
            }
            usage.files += 1
            usage.newest = max(usage.newest, date(st.st_mtimespec))
            return .proceed
        }
        if usage.files == 0 { usage.newest = rootDate }
        return usage
    }

    public enum Step { case proceed, skip }

    /// Обход без перехода по симлинкам и на другие тома.
    public static func walk(_ path: String, _ visit: (UnsafeMutablePointer<FTSENT>, Int32) -> Step) {
        guard let cpath = strdup(path) else { return }
        defer { free(cpath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cpath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(fts) }
        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            switch info {
            case FTS_DP, FTS_ERR, FTS_DNR, FTS_NS, FTS_DC: continue
            default:
                if visit(ent, info) == .skip { fts_set(fts, ent, FTS_SKIP) }
            }
        }
    }

    public static func date(_ t: timespec) -> Date { Date(timeIntervalSince1970: TimeInterval(t.tv_sec)) }

    public static func volume(_ path: String) -> (free: Int64, total: Int64)? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        return (Int64(fs.f_bavail) * Int64(fs.f_bsize), Int64(fs.f_blocks) * Int64(fs.f_bsize))
    }
}
