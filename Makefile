PREFIX ?= $(HOME)/.local

.PHONY: build test install uninstall
build:
	swift build -c release
test:
	swift test
install: build
	install -d "$(PREFIX)/bin"
	install -m 755 .build/release/macsweep "$(PREFIX)/bin/macsweep"
	@echo "Установлено: $(PREFIX)/bin/macsweep"
uninstall:
	rm -f "$(PREFIX)/bin/macsweep"
