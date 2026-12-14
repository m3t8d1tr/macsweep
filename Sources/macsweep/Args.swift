import Foundation

struct UsageError: Error { let message: String }

/// Разбор аргументов: `--flag`, `--option value`, `--option=value`, остальное — позиционные.
struct Args {
    private(set) var positional: [String] = []
    private(set) var flags: Set<String> = []
    private(set) var options: [String: String] = [:]

    static let short = ["-y": "--yes", "-n": "--dry-run", "-v": "--verbose", "-h": "--help"]

    init(_ raw: [String], flags allowedFlags: Set<String>, options allowedOptions: Set<String> = []) throws {
        var i = 0
        var onlyPositional = false
        while i < raw.count {
            var arg = raw[i]
            i += 1
            if onlyPositional || !arg.hasPrefix("-") || arg == "-" { positional.append(arg); continue }
            if arg == "--" { onlyPositional = true; continue }
            arg = Self.short[arg] ?? arg
            if allowedFlags.contains(arg) { flags.insert(arg); continue }
            let parts = arg.split(separator: "=", maxSplits: 1).map(String.init)
            guard allowedOptions.contains(parts[0]) else { throw UsageError(message: "неизвестный параметр \(raw[i - 1])") }
            if parts.count == 2 {
                options[parts[0]] = parts[1]
            } else {
                guard i < raw.count else { throw UsageError(message: "у \(arg) нет значения") }
                options[arg] = raw[i]
                i += 1
            }
        }
    }

    func has(_ f: String) -> Bool { flags.contains(f) }

    func size(_ name: String, default def: Int64) throws -> Int64 {
        guard let s = options[name] else { return def }
        guard let v = Format.parseSize(s) else { throw UsageError(message: "не понимаю размер «\(s)», пример: 500MB") }
        return v
    }

    func int(_ name: String, default def: Int) throws -> Int {
        guard let s = options[name] else { return def }
        guard let v = Int(s), v >= 0 else { throw UsageError(message: "\(name): нужно целое число, а не «\(s)»") }
        return v
    }
}
