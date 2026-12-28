PREFIX ?= $(HOME)/.local
APP_DIR ?= /Applications
SKILL_DIR ?= $(HOME)/.agents/skills/yeelight
APP_BUNDLE := .build/YeelightNative.app

.PHONY: build release test app install-cli install-app install-skill install-all clean

build:
	swift build

release:
	swift build -c release

test:
	swift test

app:
	swift build -c release --product YeelightNative
	rm -rf "$(APP_BUNDLE)"
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	install -m 755 .build/release/YeelightNative "$(APP_BUNDLE)/Contents/MacOS/YeelightNative"
	cp Resources/Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	@if xcrun actool Resources/AppIcon.icon \
		--compile "$(APP_BUNDLE)/Contents/Resources" \
		--output-format human-readable-text \
		--notices --warnings --errors \
		--output-partial-info-plist .build/yeelightnative-icon-partial.plist \
		--app-icon AppIcon \
		--include-all-app-icons \
		--enable-on-demand-resources NO \
		--development-region en \
		--target-device mac \
		--minimum-deployment-target 14.0 \
		--platform macosx >/dev/null 2>&1; then \
		echo "Compiled adaptive AppIcon with actool"; \
	else \
		echo "actool unavailable or unsupported for .icon; generating AppIcon.icns with sips"; \
		sips -z 512 512 -s format icns Resources/AppIcon.icon/Assets/dark.png --out "$(APP_BUNDLE)/Contents/Resources/AppIcon.icns" >/dev/null; \
	fi
	codesign --force --sign - "$(APP_BUNDLE)"

install-cli:
	swift build -c release --product yeelight
	mkdir -p "$(PREFIX)/bin"
	install -m 755 .build/release/yeelight "$(PREFIX)/bin/yeelight"

install-app: app
	mkdir -p "$(APP_DIR)"
	rm -rf "$(APP_DIR)/YeelightNative.app"
	cp -R "$(APP_BUNDLE)" "$(APP_DIR)/YeelightNative.app"

install-skill:
	mkdir -p "$(SKILL_DIR)"
	cp skills/yeelight/SKILL.md "$(SKILL_DIR)/SKILL.md"

install-all: install-cli install-app install-skill

clean:
	rm -rf .build
