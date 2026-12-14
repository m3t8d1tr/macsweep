import Foundation

/// Полноэкранный список с флажками.
struct MenuRow {
    enum Mark { case on, off, partial }
    var header: String?
    var mark: Mark = .off
    var title = ""
    var size = ""
    var hint = ""
    var warn = false
}

enum MenuAction {
    case toggle(Int), toggleAll, open(Int)
}

enum Menu {
    enum Key { case up, down, left, right, space, enter, all, quit, other }

    /// Возвращает true по Enter и false при отмене. Состояние хранит вызывающий: `rows` перечитывается после каждого действия.
    static func run(title: String, help: String, rows: () -> [MenuRow], status: () -> String, act: (MenuAction) -> Void) -> Bool {
        var saved = termios()
        tcgetattr(STDIN_FILENO, &saved)
        var raw = saved
        cfmakeraw(&raw)
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        Term.write("\u{1B}[?1049h\u{1B}[?25l")
        defer {
            Term.write("\u{1B}[?25h\u{1B}[?1049l")
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved)
        }
        var cursor = rows().firstIndex { $0.header == nil } ?? 0
        var top = 0
        while true {
            let list = rows()
            draw(title: title, help: help, list: list, status: status(), cursor: cursor, top: &top)
            switch readKey() {
            case .up: if let i = list[..<cursor].lastIndex(where: { $0.header == nil }) { cursor = i }
            case .down: if let i = list[(cursor + 1)...].firstIndex(where: { $0.header == nil }) { cursor = i }
            case .space: act(.toggle(cursor))
            case .all: act(.toggleAll)
            case .right:
                act(.open(cursor))
                // Вложенное меню вернуло терминал в обычный режим.
                tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
                Term.write("\u{1B}[?1049h\u{1B}[?25l")
            case .enter: return true
            case .quit, .left: return false
            case .other: break
            }
        }
    }

    private static func draw(title: String, help: String, list: [MenuRow], status: String, cursor: Int, top: inout Int) {
        let (rows, cols) = Term.size
        let height = max(1, rows - 5)
        if cursor < top { top = cursor }
        if cursor >= top + height { top = cursor - height + 1 }
        if cursor > 0, list[cursor - 1].header != nil, cursor - 1 < top { top = cursor - 1 }
        top = max(0, min(top, list.count - height))

        var out = ["\u{1B}[H" + Term.bold(Format.clip(title, cols - 1)), ""]
        let titleWidth = min(max(20, list.filter { $0.header == nil }.map(\.title.count).max() ?? 20), max(20, cols - 18))
        for i in top..<min(list.count, top + height) {
            let r = list[i]
            if let h = r.header { out.append(Term.dim(Format.clip(h, cols - 1))); continue }
            let mark = switch r.mark { case .on: "[x]"; case .off: "[ ]"; case .partial: "[-]" }
            let main = "\(i == cursor ? "›" : " ") \(mark) \(Format.pad(r.title, titleWidth)) \(Format.left(r.size, 9))"
            let hint = Format.clip("  " + r.hint, max(0, cols - 1 - main.count))
            let body = Format.clip(main, cols - 1)
            let colored = i == cursor ? Term.style(body, "1;36") : r.mark == .off ? body : Term.green(body)
            out.append(colored + (r.warn ? Term.yellow(hint) : Term.dim(hint)))
        }
        out += ["", Term.bold(Format.clip(status, cols - 1)), Term.dim(Format.clip(help, cols - 1))]
        Term.write(out.joined(separator: "\u{1B}[K\r\n") + "\u{1B}[K\u{1B}[J")
    }

    private static func readKey() -> Key {
        var b: UInt8 = 0
        guard read(STDIN_FILENO, &b, 1) == 1 else { return .quit }
        switch b {
        case 3, UInt8(ascii: "q"): return .quit
        case 10, 13: return .enter
        case 32: return .space
        case UInt8(ascii: "a"): return .all
        case UInt8(ascii: "k"): return .up
        case UInt8(ascii: "j"): return .down
        case UInt8(ascii: "l"): return .right
        case UInt8(ascii: "h"): return .left
        case 27:
            // Одиночный Esc отличаем от стрелки по отсутствию продолжения.
            var p = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 50) > 0 else { return .quit }
            var seq = [UInt8](repeating: 0, count: 8)
            let n = read(STDIN_FILENO, &seq, 8)
            guard n >= 2, seq[0] == UInt8(ascii: "[") || seq[0] == UInt8(ascii: "O") else { return .other }
            switch seq[1] {
            case UInt8(ascii: "A"): return .up
            case UInt8(ascii: "B"): return .down
            case UInt8(ascii: "C"): return .right
            case UInt8(ascii: "D"): return .left
            default: return .other
            }
        default: return .other
        }
    }

    /// Плоский выбор из списка; nil при отмене.
    static func pick(title: String, rows: [MenuRow], bytes: [Int64], selected: [Bool]) -> [Bool]? {
        var on = selected
        let ok = run(title: title, help: "↑↓ выбор   пробел отметить   a все   Enter готово   ←/q назад",
                     rows: { rows.enumerated().map { i, r in var r = r; r.mark = on[i] ? .on : .off; return r } },
                     status: { "Выбрано: \(on.filter { $0 }.count) из \(on.count), \(Format.size(zip(on, bytes).reduce(0) { $0 + ($1.0 ? $1.1 : 0) }))" },
                     act: { action in
                         switch action {
                         case .toggle(let i): on[i].toggle()
                         case .toggleAll:
                             let v = on.contains(false)
                             on = on.map { _ in v }
                         case .open: break
                         }
                     })
        return ok ? on : nil
    }
}
