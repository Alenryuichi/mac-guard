APP_NAME := MacGuard
BUILD_APP := build/$(APP_NAME).app
INSTALL_APP := /Applications/$(APP_NAME).app

.PHONY: test build app app-universal run install clean

test:
	swift test

build:
	swift build

app:
	./scripts/package-app.sh

app-universal:
	UNIVERSAL=1 ./scripts/package-app.sh

run: app
	open "$(BUILD_APP)"

install: app
	@echo "==> Installing $(APP_NAME).app to $(INSTALL_APP)..."
	@pkill -x "$(APP_NAME)" 2>/dev/null || true
	@rm -rf "$(INSTALL_APP)"
	@ditto "$(BUILD_APP)" "$(INSTALL_APP)"
	@echo "Installed: $(INSTALL_APP)"
	@echo "Launch via: open \"$(INSTALL_APP)\""

clean:
	swift package clean
	rm -rf build
