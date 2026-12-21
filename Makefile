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
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	install -m 755 .build/release/YeelightBar "$(APP_BUNDLE)/Contents/MacOS/YeelightBar"
	cp Resources/Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	xcrun actool Resources/AppIcon.icon \
		--compile "$(APP_BUNDLE)/Contents/Resources" \
		--output-format human-readable-text \
		--notices --warnings --errors \
		--output-partial-info-plist /tmp/yeelightbar-icon-partial.plist \
		--app-icon AppIcon \
		--include-all-app-icons \
		--enable-on-demand-resources NO \
		--development-region en \
		--target-device mac \
		--minimum-deployment-target 14.0 \
		--platform macosx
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
