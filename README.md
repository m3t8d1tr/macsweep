# macsweep

**English** | [Русский](README.ru.md)

A command-line cleaner for macOS in the spirit of CleanMyMac: system junk, app and browser caches, leftovers of removed apps, large files, duplicates, and app uninstalling with associated data. Written in Swift with no external dependencies, macOS 13+.

The program's interface is in Russian.

## Installation

Requires Xcode 16 or later (Swift 6).

```bash
git clone https://github.com/m3t8d1tr/macsweep.git
cd macsweep
make install
```

The binary goes to `~/.local/bin`. To install elsewhere: `make install PREFIX=/usr/local`.

## Commands

| Command | What it does |
| --- | --- |
| `macsweep` | finds junk and opens a checkbox menu |
| `macsweep scan` | shows junk without deleting; `-v` lists files, `--json` |
| `macsweep clean [categories]` | cleans; `-n` dry run, `-y` no questions, `--trash` moves to Trash |
| `macsweep large [folder]` | large files; `--min 500MB`, `--older DAYS`, `--library`, `--select` |
| `macsweep dupes [folder]` | identical files; `--min 1MB`, `--select` |
| `macsweep apps` | apps by size |
| `macsweep uninstall "Name"` | moves an app and its data to Trash; `-n`, `-y` |
| `macsweep categories` | lists categories |

Pass single categories (`logs`, `browsers`) or whole groups: `system`, `apps`, `internet`, `files`, `dev`.
To leave developer tools alone: `macsweep clean system apps internet files`.
When you name categories explicitly, everything in them is preselected, including items that normally need a manual choice.

Menu keys: arrows to move, Space to toggle, `→` to see what a category contains, `a` for all, Enter to continue, `q` to quit.

Example: pick large files of one app and move them to Trash (quit the app first):

```bash
macsweep large "$HOME/Library/Application Support/Cursor" --min 500MB --select
```

## Permissions

- **Full Disk Access** for your terminal is needed to see Trash, Mail, iPhone backups, App Store app caches and some browser data: System Settings → Privacy & Security.
- **sudo** is only needed for shared folders: `sudo macsweep clean system`. Your home folder is never cleaned under sudo.

## How your data is protected

- Cleaning only touches paths found by the rule catalog. Each path is checked again right before deletion, and symlinks cannot lead outside the allowed folder.
- Documents, Desktop, photos, music, iCloud Drive, SSH keys and keychains are off limits for automatic cleaning.
- Anything in use is skipped: running apps, open files, folders of live processes. Open files are also skipped when picked manually in `large` and `dupes`.
- Caches, logs and temporary files are deleted permanently. Installers, Xcode archives, backups, Mail attachments and app leftovers go to Trash. Old simulators and the contents of Trash itself are deleted permanently, so they are not preselected.
- `clean -y` without categories only takes what can be recreated automatically.
- History log: `~/Library/Logs/macsweep/history.log`.

Add your own exclusions to `~/.config/macsweep/exclude`, one path per line:

```
# keep these
~/Library/Caches/Homebrew
~/Library/Caches/com.example.*
```

## Exit codes

`0` success, `1` some items failed, `2` invalid arguments.

## Development

`make test` runs the tests in temporary folders. Cleaning rules live in `Sources/SweepCore/Catalog.swift`, path checks in `Sources/SweepCore/Safety.swift`.

## License

[MIT](LICENSE)
