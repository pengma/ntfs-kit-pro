APP_NAME       := NTFS Kit Pro
DMG_NAME       := NTFSKitPro
APP_VERSION    ?= 0.1.0
BUNDLE_ID      ?= com.local.ntfskitpro
FSKIT_ID       := $(BUNDLE_ID).fskit
SIGN_IDENTITY  ?= NtfsIdentify Dev
APP_PROFILE    ?=
FSKIT_PROFILE  ?=

BUILD_DIR      := build
APP_BUNDLE     := $(BUILD_DIR)/$(APP_NAME).app
EXT_BUNDLE     := $(APP_BUNDLE)/Contents/Extensions/NTFSKitFS.appex
DMG_STAGING    := $(BUILD_DIR)/dmg-staging
DMG_PATH       := $(BUILD_DIR)/$(DMG_NAME)-$(APP_VERSION).dmg
BIN_DIR        := .build/release

.PHONY: all build test app dmg run setup-deps clean

all: app

setup-deps:
	bash Scripts/setup-fuset-ntfs3g.sh

test:
	swift run NTFSBootSelfTest

build:
	swift build -c release

icon:
	swift Scripts/generate-icon.swift

app: build
	@if [ ! -f "Assets/AppIcon.icns" ]; then swift Scripts/generate-icon.swift; fi
	@rm -rf "$(APP_BUNDLE)"
	@mkdir -p "$(APP_BUNDLE)/Contents/MacOS"
	@mkdir -p "$(APP_BUNDLE)/Contents/Resources"
	@mkdir -p "$(EXT_BUNDLE)/Contents/MacOS"
	@cp "$(BIN_DIR)/NTFSKitApp" "$(APP_BUNDLE)/Contents/MacOS/NTFSKitApp"
	@cp "$(BIN_DIR)/NTFSKitFSExtension" "$(EXT_BUNDLE)/Contents/MacOS/NTFSKitFSExtension"
	@cp "Assets/AppIcon.icns" "$(APP_BUNDLE)/Contents/Resources/AppIcon.icns"
	@cp "Scripts/setup-fuset-ntfs3g.sh" "$(APP_BUNDLE)/Contents/Resources/setup-fuset-ntfs3g.sh"
	@chmod +x "$(APP_BUNDLE)/Contents/Resources/setup-fuset-ntfs3g.sh"
	@sed "s|__APP_BUNDLE_ID__|$(BUNDLE_ID)|g" Config/App-Info.plist > "$(APP_BUNDLE)/Contents/Info.plist"
	@sed "s|__FSKIT_BUNDLE_ID__|$(FSKIT_ID)|g" Config/Extension-Info.plist > "$(EXT_BUNDLE)/Contents/Info.plist"
	@if [ -n "$(FSKIT_PROFILE)" ]; then cp "$(FSKIT_PROFILE)" "$(EXT_BUNDLE)/Contents/embedded.provisionprofile"; fi
	@if [ -n "$(APP_PROFILE)" ]; then cp "$(APP_PROFILE)" "$(APP_BUNDLE)/Contents/embedded.provisionprofile"; fi
	@if [ "$(SIGN_IDENTITY)" = "-" ]; then \
		echo "使用 Ad-hoc 签名打包..."; \
		codesign --force --sign - "$(EXT_BUNDLE)"; \
		codesign --force --sign - "$(APP_BUNDLE)"; \
	elif [ -n "$(FSKIT_PROFILE)" ]; then \
		echo "使用 Apple Developer 证书与 Provisioning Profile 签名: $(SIGN_IDENTITY)"; \
		codesign --force --options runtime --timestamp --entitlements Config/Extension.entitlements --sign "$(SIGN_IDENTITY)" "$(EXT_BUNDLE)"; \
		codesign --force --options runtime --timestamp --entitlements Config/App.entitlements --sign "$(SIGN_IDENTITY)" "$(APP_BUNDLE)"; \
	else \
		echo "使用本地证书签名: $(SIGN_IDENTITY)"; \
		codesign --force --entitlements Config/Extension.entitlements --sign "$(SIGN_IDENTITY)" "$(EXT_BUNDLE)"; \
		codesign --force --entitlements Config/App.entitlements --sign "$(SIGN_IDENTITY)" "$(APP_BUNDLE)"; \
	fi
	@echo "构建完成: $(APP_BUNDLE)"

dmg: app
	APP_NAME="$(APP_NAME)" DMG_NAME="$(DMG_NAME)" APP_VERSION="$(APP_VERSION)" bash Scripts/build-dmg.sh

run: app
	open "$(APP_BUNDLE)"

clean:
	rm -rf "$(BUILD_DIR)" .build
