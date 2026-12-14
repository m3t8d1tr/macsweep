import Foundation

/// Тонкие обёртки над POSIX: нам важно не ходить по симлинкам и отличать «нет файла» от «нет доступа».
public enum Paths {
    public static func join(_ base: String, _ rel: String) -> String {
        rel.isEmpty ? base : (base == "/" ? "/" + rel : base + "/" + rel)
    }

    public static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    public static func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    public static func lstatInfo(_ path: String) -> stat? {
        var st = stat()
        return lstat(path, &st) == 0 ? st : nil
    }

    public static func exists(_ path: String) -> Bool { lstatInfo(path) != nil }

    public static func isDirectory(_ path: String) -> Bool {
        guard let st = lstatInfo(path) else { return false }
        return st.st_mode & S_IFMT == S_IFDIR
    }

    public static func resolve(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// `path` лежит строго внутри `root`. APFS обычно регистронезависима, поэтому сравниваем без регистра.
    public static func isInside(_ path: String, _ root: String) -> Bool {
        let prefix = (root == "/" ? "/" : root + "/").lowercased()
        let p = path.lowercased()
        return p.hasPrefix(prefix) && p.count > prefix.count
    }

    public static func isSame(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }

    public enum Listing {
        case entries([String])
        case denied
        case missing
    }

    public static func list(_ dir: String) -> Listing {
        guard let d = opendir(dir) else {
            return errno == EPERM || errno == EACCES ? .denied : .missing
        }
        defer { closedir(d) }
        var out: [String] = []
        errno = 0
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if name != "." && name != ".." { out.append(name) }
            errno = 0
        }
        if out.isEmpty && (errno == EPERM || errno == EACCES) { return .denied }
        return .entries(out.sorted())
    }

    /// Раскрывает шаблон с `*` относительно `base`. Возвращает найденные пути и папки без доступа.
    public static func glob(_ pattern: String, base: String) -> (matches: [String], denied: [String]) {
        var current = [base]
        var denied: [String] = []
        for part in pattern.split(separator: "/").map(String.init) {
            var next: [String] = []
            for dir in current {
                if part.contains("*") {
                    switch list(dir) {
                    case .entries(let names):
                        next += names.filter { fnmatch(part, $0, FNM_CASEFOLD) == 0 }.map { join(dir, $0) }
                    case .denied: denied.append(dir)
                    case .missing: break
                    }
                } else {
                    let p = join(dir, part)
                    if exists(p) { next.append(p) }
                }
            }
            current = next
        }
        return (current, denied)
    }
}
