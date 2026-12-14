import Foundation

public struct SafetyError: Error, CustomStringConvertible, Equatable {
    public let description: String
    init(_ s: String) { description = s }
}

/// Последний рубеж перед удалением. Вызывается для каждого пути непосредственно перед операцией,
/// независимо от того, какое правило этот путь нашло.
public struct SafetyGuard: Sendable {
    public enum Mode: Sendable {
        /// Путь найден правилом: личные папки закрыты целиком.
        case automatic
        /// Пользователь выбрал конкретный файл сам: закрыты только ключи и системные места.
        case userPicked
    }

    public let home: String

    let extraRoots: [String]

    public init(_ ctx: Context) {
        home = ctx.home
        extraRoots = ctx.extraRoots.compactMap(Paths.resolve)
    }

    /// Сами эти папки (и всё, что выше них) удалять нельзя никогда.
    static let anchors = [
        "", "Applications", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public",
        "Library", "Library/Application Support", "Library/Caches", "Library/Containers",
        "Library/Group Containers", "Library/Preferences", "Library/Logs", "Library/LaunchAgents",
        "Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage", "Library/Developer",
        "Library/Developer/Xcode", "Library/Developer/Xcode/UserData", "Library/Developer/CoreSimulator",
        "Library/Developer/CoreSimulator/Devices", ".Trash", ".config", ".cache", ".npm", ".gradle", ".cargo",
        ".ssh", ".gnupg",
    ]
    static let secrets = [".ssh", ".gnupg", "Library/Keychains"]
    static let personal = [
        "Desktop", "Documents", "Movies", "Music", "Pictures", "Library/Mobile Documents", "Library/CloudStorage",
    ]
    static let system = ["/System", "/Library", "/usr", "/bin", "/sbin", "/private", "/etc", "/var", "/opt", "/cores"]

    /// Возвращает канонический путь, который можно удалять, либо бросает ошибку.
    /// Симлинки в родительских папках раскрываются; сам последний компонент — нет, то есть ссылка удаляется как ссылка.
    @discardableResult
    public func check(_ path: String, root: String, mode: Mode = .automatic) throws -> String {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
            throw SafetyError("некорректный путь")
        }
        guard let parent = Paths.resolve(Paths.parent(path)), let realRoot = Paths.resolve(root) else {
            throw SafetyError("путь не существует")
        }
        let target = Paths.join(parent, Paths.name(path))
        guard Paths.isInside(target, realRoot) else {
            throw SafetyError("путь выходит за пределы разрешённой папки")
        }
        let inHome = Paths.isInside(target, home)
        let inExtra = extraRoots.contains { Paths.isInside(target, $0) }
        if !inHome && !inExtra {
            if Self.system.contains(where: { Paths.isSame(target, $0) || Paths.isInside(target, $0) }) {
                throw SafetyError("системная папка")
            }
            if mode == .automatic && !Paths.isSame(parent, "/Applications") {
                throw SafetyError("путь вне домашней папки")
            }
        }
        for rel in Self.anchors {
            let anchor = Paths.join(home, rel)
            if Paths.isSame(target, anchor) || Paths.isInside(anchor, target) {
                throw SafetyError("защищённая папка")
            }
        }
        let sealed = mode == .automatic ? Self.secrets + Self.personal : Self.secrets
        if sealed.contains(where: { Paths.isInside(target, Paths.join(home, $0)) }) {
            throw SafetyError("личные данные")
        }
        return target
    }
}
