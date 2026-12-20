PREFIX ?= $(HOME)/.local
APP_DIR ?= /Applications
SKILL_DIR ?= $(HOME)/.agents/skills/yeelight
APP_BUNDLE := .build/YeelightBar.app

.PHONY: build release test app install-cli install-app install-skill install-all

build:
	swift build

release:
	swift build -c release

test:
	swift test

app:
	swift build -c release --product YeelightBar
	rm -rf "$(APP_BUNDLE)"
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS"
	install -m 755 .build/release/YeelightBar "$(APP_BUNDLE)/Contents/MacOS/YeelightBar"
	cp Resources/Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	codesign --force --sign - "$(APP_BUNDLE)"

install-cli: release
	mkdir -p "$(PREFIX)/bin"
	install -m 755 .build/release/yeelight "$(PREFIX)/bin/yeelight"

install-app: app
	mkdir -p "$(APP_DIR)"
	rm -rf "$(APP_DIR)/YeelightBar.app"
	cp -R "$(APP_BUNDLE)" "$(APP_DIR)/YeelightBar.app"

install-skill:
	mkdir -p "$(SKILL_DIR)"
	cp skills/yeelight/SKILL.md "$(SKILL_DIR)/SKILL.md"

install-all: install-cli install-app install-skill
