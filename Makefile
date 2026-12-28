PREFIX ?= $(HOME)/.local
APP_DIR ?= /Applications
SKILL_DIR ?= $(HOME)/.agents/skills/yeelight
APP_BUNDLE := .build/YeelightNative.app
ICONSET_DIR := .build/AppIcon.iconset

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
	BIN_DIR="$$(swift build -c release --show-bin-path)"; \
	install -m 755 "$$BIN_DIR/YeelightNative" "$(APP_BUNDLE)/Contents/MacOS/YeelightNative"
	cp Resources/Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	@if xcrun --find actool >/dev/null 2>&1 && xcrun actool Resources/AppIcon.icon \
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
		echo "actool unavailable or unsupported for .icon; generating AppIcon.icns with sips + iconutil"; \
		rm -rf "$(ICONSET_DIR)"; \
		mkdir -p "$(ICONSET_DIR)"; \
		SRC="Resources/AppIcon.icon/Assets/dark.png"; \
		sips -z 16 16     "$$SRC" --out "$(ICONSET_DIR)/icon_16x16.png" >/dev/null; \
		sips -z 32 32     "$$SRC" --out "$(ICONSET_DIR)/icon_16x16@2x.png" >/dev/null; \
		sips -z 32 32     "$$SRC" --out "$(ICONSET_DIR)/icon_32x32.png" >/dev/null; \
		sips -z 64 64     "$$SRC" --out "$(ICONSET_DIR)/icon_32x32@2x.png" >/dev/null; \
		sips -z 128 128   "$$SRC" --out "$(ICONSET_DIR)/icon_128x128.png" >/dev/null; \
		sips -z 256 256   "$$SRC" --out "$(ICONSET_DIR)/icon_128x128@2x.png" >/dev/null; \
		sips -z 256 256   "$$SRC" --out "$(ICONSET_DIR)/icon_256x256.png" >/dev/null; \
		sips -z 512 512   "$$SRC" --out "$(ICONSET_DIR)/icon_256x256@2x.png" >/dev/null; \
		sips -z 512 512   "$$SRC" --out "$(ICONSET_DIR)/icon_512x512.png" >/dev/null; \
		cp "$$SRC" "$(ICONSET_DIR)/icon_512x512@2x.png"; \
		iconutil -c icns "$(ICONSET_DIR)" -o "$(APP_BUNDLE)/Contents/Resources/AppIcon.icns"; \
		rm -rf "$(ICONSET_DIR)"; \
	fi
	codesign --force --sign - "$(APP_BUNDLE)"

install-cli:
	swift build -c release --product yeelight
	mkdir -p "$(PREFIX)/bin"
	BIN_DIR="$$(swift build -c release --show-bin-path)"; \
	install -m 755 "$$BIN_DIR/yeelight" "$(PREFIX)/bin/yeelight"

install-app: app
	mkdir -p "$(APP_DIR)"
	rm -rf "$(APP_DIR)/YeelightNative.app"
	cp -R "$(APP_BUNDLE)" "$(APP_DIR)/YeelightNative.app"

install-skill:
	mkdir -p "$(SKILL_DIR)"
	cp skills/yeelight/SKILL.md "$(SKILL_DIR)/SKILL.md"

install-all: install-cli install-app install-skill

clean:
	swift package clean
	rm -rf "$(APP_BUNDLE)" .build/yeelightnative-icon-partial.plist "$(ICONSET_DIR)"
