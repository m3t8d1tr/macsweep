import Foundation
import SweepCore

let help = """
macsweep — очистка Mac от мусора

Использование:
  macsweep                         найти мусор и выбрать, что очистить
  macsweep scan [категории]        только показать; --verbose (-v) список файлов, --json
  macsweep clean [категории]       очистить; --dry-run (-n) проба, --yes (-y) без вопросов, --trash в Корзину
  macsweep large [папка]           большие файлы; --min 500MB, --older ДНЕЙ, --limit N, --library, --select, --json
  macsweep dupes [папка]           одинаковые файлы; --min 1MB, --limit N, --select, --json
  macsweep apps                    приложения по размеру
  macsweep uninstall "Имя"         удалить приложение вместе с его данными; --dry-run, --yes
  macsweep categories              список категорий

Категории можно указывать по одной или разделом: system, apps, internet, files, dev.
clean --yes без категорий чистит только то, что восстановится само.
Исключения: ~/.config/macsweep/exclude, по одному пути в строке, можно с *.
"""

setvbuf(stdout, nil, _IOLBF, 0)
var argv = Array(CommandLine.arguments.dropFirst())
let command = argv.first.map { $0.hasPrefix("-") ? "clean" : $0 } ?? "clean"
if let f = argv.first, !f.hasPrefix("-") { argv.removeFirst() }

if command == "help" || argv.contains("--help") || argv.contains("-h") {
    print(help)
    exit(Exit.ok)
}
if argv == ["--version"] {
    print("macsweep 1.0.0")
    exit(Exit.ok)
}

do {
    if command == "categories" { exit(Commands(ctx: Context(home: NSHomeDirectory())).listCategories()) }
    guard ["scan", "clean", "large", "dupes", "apps", "uninstall"].contains(command) else {
        throw UsageError(message: "неизвестная команда «\(command)»")
    }
    let commands = Commands(ctx: .current())
    let code: Int32 = switch command {
    case "scan": try commands.scan(argv)
    case "large": try commands.large(argv)
    case "dupes": try commands.dupes(argv)
    case "apps": try commands.apps(argv)
    case "uninstall": try commands.uninstall(argv)
    default: try commands.clean(argv)
    }
    exit(code)
} catch let e as UsageError {
    Term.error(e.message + "\nСправка: macsweep help")
    exit(Exit.usage)
} catch {
    Term.error(error.localizedDescription)
    exit(Exit.partial)
}
