# Mona - build everything with Xcode Command Line Tools only.
VERSION   := 1.5.1
HOMEPAGE  ?= https://github.com/rozeppo/mona
ARCHS     ?= -arch arm64 -arch x86_64
MINOS     := -mmacosx-version-min=11.0
CFLAGS    := -O2 -Wall -Wextra -std=c11 $(ARCHS) $(MINOS)
# .noindex: Spotlight skips the built Mona.app copies (no extra "Mona" in search)
BUILD     := build.noindex
DRIVER    := $(BUILD)/Mona.driver
APP       := $(BUILD)/Mona.app
FEED_HIDDEN ?= 1

.PHONY: all driver app test clean icons dist

all: $(BUILD)/.metadata_never_index driver app

# Keep build products out of Spotlight/Launchpad (only /Applications/Mona.app should show up).
$(BUILD)/.metadata_never_index:
	mkdir -p $(BUILD) && touch $@

driver: $(DRIVER)/Contents/MacOS/Mona
$(DRIVER)/Contents/MacOS/Mona: driver/MonaDriver.c driver/Info.plist
	mkdir -p $(DRIVER)/Contents/MacOS
	sed 's/@VERSION@/$(VERSION)/g' driver/Info.plist > $(DRIVER)/Contents/Info.plist
	clang $(CFLAGS) -DMONA_FEED_HIDDEN=$(FEED_HIDDEN) -bundle -fvisibility=hidden \
	    -framework CoreAudio -framework CoreFoundation -o $@ driver/MonaDriver.c
	/usr/libexec/PlistBuddy -c "Add :MonaDriverSource string $$(cat driver/MonaDriver.c driver/Info.plist | shasum -a 256 | cut -c1-16)-$(FEED_HIDDEN)" $(DRIVER)/Contents/Info.plist
	codesign --force --deep --sign - $(DRIVER)

app: $(APP)/Contents/MacOS/mona
$(APP)/Contents/MacOS/mona: Makefile bridge/main.c bridge/dsp.h bridge/config.h bridge/mic_permission.m bridge/menubar.m bridge/settings.m bridge/chain.h bridge/meters.h bridge/meters.c bridge/plughost.h bridge/plughost.c bridge/scope.m bridge/apps.m bridge/apps.h bridge/extras.c bridge/extras.h bridge/voicefx.h bridge/mona.h bridge/update.h bridge/update.m uninstall.sh packaging/Info.plist assets/Mona.icns assets/MonaTemplate.png assets/MonaTemplate@2x.png
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp assets/Mona.icns assets/MonaTemplate.png assets/MonaTemplate@2x.png uninstall.sh $(APP)/Contents/Resources/
	cp -R packaging/ru.lproj packaging/en.lproj $(APP)/Contents/Resources/
	sed -e 's/@VERSION@/$(VERSION)/g' -e 's#@HOMEPAGE@#$(HOMEPAGE)#g' packaging/Info.plist > $(APP)/Contents/Info.plist
	clang $(CFLAGS) -c -o $(BUILD)/main.o bridge/main.c
	clang -O2 -Wall $(ARCHS) $(MINOS) -fobjc-arc -c -o $(BUILD)/mic_permission.o bridge/mic_permission.m
	clang -O2 -Wall -Wextra $(ARCHS) $(MINOS) -fobjc-arc -c -o $(BUILD)/menubar.o bridge/menubar.m
	clang -O2 -Wall -Wextra $(ARCHS) $(MINOS) -fobjc-arc -c -o $(BUILD)/scope.o bridge/scope.m
	clang -O2 -Wall -Wextra $(ARCHS) $(MINOS) -fobjc-arc -c -o $(BUILD)/settings.o bridge/settings.m
	clang -O2 -Wall -Wextra $(ARCHS) $(MINOS) -fobjc-arc -c -o $(BUILD)/apps.o bridge/apps.m
	clang -O2 -Wall -Wextra $(ARCHS) $(MINOS) -fobjc-arc -c -o $(BUILD)/update.o bridge/update.m
	clang $(CFLAGS) -c -o $(BUILD)/extras.o bridge/extras.c
	clang $(CFLAGS) -c -o $(BUILD)/meters.o bridge/meters.c
	clang $(CFLAGS) -c -o $(BUILD)/plughost.o bridge/plughost.c
	clang $(ARCHS) $(MINOS) -o $@ $(BUILD)/main.o $(BUILD)/mic_permission.o $(BUILD)/menubar.o $(BUILD)/scope.o $(BUILD)/settings.o $(BUILD)/apps.o $(BUILD)/update.o $(BUILD)/extras.o $(BUILD)/meters.o $(BUILD)/plughost.o \
	    -framework CoreAudio -framework CoreFoundation -framework AVFoundation -framework Foundation -framework AppKit -framework Carbon -framework Accelerate -framework AudioToolbox -framework CoreAudioKit -framework QuartzCore
	codesign --force --deep --sign - $(APP)

test: driver
	clang $(CFLAGS) -o $(BUILD)/test_dsp tests/test_dsp.c && $(BUILD)/test_dsp
	clang $(CFLAGS) -o $(BUILD)/test_fx tests/test_fx.c && $(BUILD)/test_fx
	clang $(CFLAGS) -Wno-four-char-constants -o $(BUILD)/test_plughost tests/test_plughost.c bridge/plughost.c bridge/meters.c \
	    -framework AudioToolbox -framework CoreFoundation && $(BUILD)/test_plughost
	clang $(CFLAGS) -o $(BUILD)/test_driver tests/test_driver.c -framework CoreAudio -framework CoreFoundation \
	    && $(BUILD)/test_driver $(DRIVER)

clean:
	rm -rf $(BUILD)

# Regenerate assets/Mona.icns and the menu bar template (vector logo, Command Line Tools only).
icons:
	swift scripts/make_icons.swift assets

# Installer package for GitHub releases: build.noindex/Mona-$(VERSION).pkg
PKGROOT := $(BUILD)/pkgroot
dist: all
	rm -rf $(PKGROOT) && mkdir -p $(PKGROOT)/Applications $(PKGROOT)/Library/Audio/Plug-Ins/HAL $(PKGROOT)/Library/LaunchAgents
	ditto $(APP) $(PKGROOT)/Applications/Mona.app
	ditto $(DRIVER) $(PKGROOT)/Library/Audio/Plug-Ins/HAL/Mona.driver
	cp packaging/com.github.mona.bridge.plist $(PKGROOT)/Library/LaunchAgents/
	pkgbuild --analyze --root $(PKGROOT) $(BUILD)/components.plist
	plutil -replace 0.BundleIsRelocatable -bool NO $(BUILD)/components.plist
	plutil -replace 1.BundleIsRelocatable -bool NO $(BUILD)/components.plist 2>/dev/null || true
	pkgbuild --root $(PKGROOT) --component-plist $(BUILD)/components.plist --scripts packaging/scripts \
	    --identifier com.github.mona.pkg --version $(VERSION) --install-location / --ownership recommended \
	    $(BUILD)/Mona-$(VERSION).pkg
	@shasum -a 256 $(BUILD)/Mona-$(VERSION).pkg
