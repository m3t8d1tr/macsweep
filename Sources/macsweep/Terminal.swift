import Foundation

enum Format {
    /// Десятичные единицы, как в Finder.
    static func size(_ bytes: Int64) -> String {
        let units = ["Б", "КБ", "МБ", "ГБ", "ТБ"]
        var v = Double(max(0, bytes))
        var i = 0
        while v >= 999.5 && i < units.count - 1 { v /= 1000; i += 1 }
        let digits = i >= 3 || (i == 2 && v < 10) ? 1 : 0
        return String(format: "%.\(digits)f", v).replacingOccurrences(of: ".", with: ",") + " " + units[i]
    }

    static func parseSize(_ s: String) -> Int64? {
        let t = s.lowercased().replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: " ", with: "")
        let num = t.prefix { $0.isNumber || $0 == "." }
        let scale: [String: Double] = ["": 1, "b": 1, "k": 1e3, "kb": 1e3, "m": 1e6, "mb": 1e6, "g": 1e9, "gb": 1e9, "t": 1e12, "tb": 1e12]
        guard let v = Double(num), let k = scale[String(t.dropFirst(num.count))], v * k < 1e18 else { return nil }
        return Int64(v * k)
    }

    static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? clip(s, width) : s + String(repeating: " ", count: width - s.count)
    }

    static func left(_ s: String, _ width: Int) -> String {
        String(repeating: " ", count: max(0, width - s.count)) + s
    }

    static func clip(_ s: String, _ width: Int) -> String {
        s.count <= width ? s : String(s.prefix(max(0, width - 1))) + "…"
    }

    /// Имя файла может содержать управляющие символы; не даём им управлять терминалом.
    static func path(_ p: String, home: String) -> String {
        let short = p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
        // /private/var/folders/ab/<длинный id>/T/x -> /var/folders/…/T/x
        let parts = short.split(separator: "/", maxSplits: 5)
        if short.hasPrefix("/private/var/folders/"), parts.count == 6 { return clean("/var/folders/…/" + parts[5]) }
        return clean(short)
    }

    static func clean(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? "?" : $0 }))
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let d = n % 10, h = n % 100
        let w = d == 1 && h != 11 ? one : (2...4).contains(d) && !(12...14).contains(h) ? few : many
        return "\(n) \(w)"
    }
}

enum Term {
    static let interactive = isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
    static let colors = isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil

    static func style(_ s: String, _ code: String) -> String { colors ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
    static func bold(_ s: String) -> String { style(s, "1") }
    static func dim(_ s: String) -> String { style(s, "2") }
    static func green(_ s: String) -> String { style(s, "32") }
    static func yellow(_ s: String) -> String { style(s, "33") }
    static func red(_ s: String) -> String { style(s, "31") }
    static func cyan(_ s: String) -> String { style(s, "36") }

    static func error(_ s: String) { FileHandle.standardError.write(Data(("macsweep: " + s + "\n").utf8)) }

    static var size: (rows: Int, cols: Int) {
        var w = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &w) == 0, w.ws_col > 0, w.ws_row > 0 else { return (24, 100) }
        return (Int(w.ws_row), Int(w.ws_col))
    }

    static func write(_ s: String) {
        fflush(stdout)
        FileHandle.standardOutput.write(Data(s.utf8))
    }

    static func confirm(_ question: String) -> Bool {
        write(question + " [y/N] ")
        guard let a = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return ["y", "yes", "д", "да"].contains(a)
    }
}

/// Однострочный индикатор в stderr, чтобы не портить вывод при перенаправлении.
final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private let on = isatty(STDERR_FILENO) == 1
    private let title: String
    private var last = Date.distantPast

    init(_ title: String) {
        self.title = title
        put("\(title)…")
    }

    func update(_ done: Int, _ total: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard Date().timeIntervalSince(last) > 0.08 else { return }
        last = Date()
        put("\(title)… \(done)/\(total)")
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        put("")
    }

    private func put(_ s: String) {
        if on { FileHandle.standardError.write(Data("\r\u{1B}[K\(s)".utf8)) }
    }
}
