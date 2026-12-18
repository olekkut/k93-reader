# K93Reader - Linux -> iOS 8.4.1 (armv7) Cross-Compile Makefile
# Target: Apple iPad 2 (iPad2,4, armv7, iOS 8.4.1)

SDK           ?= $(HOME)/k93a-private/tools/ios-sdks/iPhoneOS9.3.sdk
DARWIN_TOOLS  ?= $(HOME)/k93a-private/tools/ios-sdks/darwin-tools/linux/iphone
LEGACY_KIT    ?= $(HOME)/k93a-private/tools/Legacy-iOS-Kit/bin/linux/x86_64
LDID          ?= LD_LIBRARY_PATH=$(LEGACY_KIT)/lib $(LEGACY_KIT)/ldid
MBEDTLS_DIR   ?= $(HOME)/k93a-private/tools/ios-libs/mbedtls
DJVU_DIR      ?= $(HOME)/k93a-private/tools/djvulibre-armv7
K93_KIT_DIR   ?= $(abspath ../k93-appliance-kit)
K93_KIT_BASE_LIB := $(K93_KIT_DIR)/build/modules/libK93KitBase.a

HAVE_MBEDTLS  ?= $(shell test -f "$(MBEDTLS_DIR)/lib/libmbedtls.a" && echo 1 || echo 0)
HAVE_DJVULIBRE ?= $(shell test -f "$(DJVU_DIR)/lib/libdjvulibre.a" && echo 1 || echo 0)

CC            := clang
LD_BIN        := $(DARWIN_TOOLS)/bin/ld
LD_ENV        := LD_LIBRARY_PATH=$(DARWIN_TOOLS)/lib
LOCK_FILE     := /tmp/k93-kit-build.lock

# Avoid nested flock deadlock when invoked via `flock /tmp/k93-reader-build.lock make ...`
LOCK_HELD     := $(shell sh -c ' \
	[ -e "$(LOCK_FILE)" ] || exit 1; \
	ino=$$(stat -c %i "$(LOCK_FILE)" 2>/dev/null) || exit 1; \
	pid=$$$$; \
	while [ "$$pid" -gt 1 ] 2>/dev/null; do \
		if awk -v p="$$pid" -v i="$$ino" '\''$$1 ~ /^[0-9]+:/ && $$2 == "FLOCK" && $$5 == p && $$6 ~ (":" i "$$") { found=1 } END { exit !found }'\'' /proc/locks 2>/dev/null; then \
			echo 1; exit 0; \
		fi; \
		pid=$$(awk '\''/^PPid:/ { print $$2 }'\'' /proc/$$pid/status 2>/dev/null); \
		[ -n "$$pid" ] || break; \
	done; \
	echo 0')

ifeq ($(LOCK_HELD),1)
  FLOCK :=
else
  FLOCK := flock $(LOCK_FILE)
endif

TARGET_FLAGS  := -target armv7-apple-ios8.0 -arch armv7 -miphoneos-version-min=8.0 -isysroot $(SDK)
COMMON_CFLAGS := $(TARGET_FLAGS) -Os -Wall -Wextra -fvisibility=hidden

FRAMEWORKS    := -framework Foundation \
                 -framework CoreFoundation \
                 -framework UIKit \
                 -framework Accelerate \
                 -framework CoreGraphics \
                 -framework CoreText \
                 -framework ImageIO \
                 -framework QuartzCore \
                 -framework MobileCoreServices \
                 -framework CFNetwork \
                 -framework Security \
                 -framework SystemConfiguration \
                 -framework AVFoundation \
                 -framework AudioToolbox \
                 -framework CoreMedia \
                 -framework MediaPlayer

LIBS          := -lobjc -lsqlite3 -lz -lm

ifeq ($(HAVE_MBEDTLS),1)
  COMMON_CFLAGS += -DHAVE_MBEDTLS=1 -I$(MBEDTLS_DIR)/include
  LIBS          += -L$(MBEDTLS_DIR)/lib -lmbedtls -lmbedx509 -lmbedcrypto
else
  COMMON_CFLAGS += -DHAVE_MBEDTLS=0
endif

ifeq ($(HAVE_DJVULIBRE),1)
  COMMON_CFLAGS += -DHAVE_DJVULIBRE=1 -I$(DJVU_DIR)/include
  LIBS          += -L$(DJVU_DIR)/lib -ldjvulibre -lc++ -lc++abi -framework CoreFoundation
else
  COMMON_CFLAGS += -DHAVE_DJVULIBRE=0
endif

OBJC_CFLAGS   := $(COMMON_CFLAGS) -fobjc-arc -fobjc-abi-version=2
C_CFLAGS      := $(COMMON_CFLAGS) -std=c99
MINIZ_CFLAGS  := $(TARGET_FLAGS) -Os -std=c99 -Wno-unused-function -Wno-unused-parameter

INCLUDES      := -Isrc -Isrc/core -Isrc/app -Isrc/engines -Isrc/ui -Isrc/net -Ithird_party/miniz \
                 -I$(K93_KIT_DIR)/include -I$(K93_KIT_DIR)/src

LDFLAGS       := $(TARGET_FLAGS) -fuse-ld=$(LD_BIN) -Wl,-dead_strip

BUILD_DIR     := build
OBJ_DIR       := $(BUILD_DIR)/obj
SMOKE_BIN     := $(BUILD_DIR)/k93-smoke
APP_NAME      := K93Reader
APP_BUNDLE    := $(BUILD_DIR)/$(APP_NAME).app
APP_BIN       := $(APP_BUNDLE)/$(APP_NAME)
DEB_STAGE     := $(BUILD_DIR)/deb-stage
DEB_OUT_DIR   ?= $(HOME)/k93a-out/phase6-reader
DEB_VERSION   := 1.1.0
DEB_PKG       := org.olekkut.k93reader
DEB_OUT       := $(DEB_OUT_DIR)/$(DEB_PKG)_$(DEB_VERSION)_iphoneos-arm.deb

# Required v1.0.0 + v1.1.0 C99 & Objective-C sources (explicitly tracked alongside wildcard discovery)
V100_C_SRCS   := src/engines/K93InkCore.c \
                 src/net/K93DiscoverCore.c \
                 src/net/K93KOReaderServer.c \
                 src/net/K93SecretKeyHelper.c
V100_M_SRCS   := src/ui/K93InkOverlayView.m \
                 src/ui/K93InkToolbarView.m \
                 src/core/K93ReaderTelemetry.m

# App sources (automatically discovered + explicit modules; K93CABundle.o comes from K93ApplianceKit v2.0.0)
APP_M_SRCS    := $(sort $(wildcard src/app/*.m src/core/*.m src/engines/*.m src/ui/*.m src/net/*.m) $(V100_M_SRCS))
APP_C_SRCS    := $(filter-out src/net/K93CABundle.c,$(sort $(wildcard src/app/*.c src/core/*.c src/engines/*.c src/ui/*.c src/net/*.c) $(V100_C_SRCS)))
MINIZ_SRC     := $(wildcard third_party/miniz/miniz.c)

APP_M_OBJS    := $(patsubst %.m,$(OBJ_DIR)/%.o,$(APP_M_SRCS))
APP_C_OBJS    := $(patsubst %.c,$(OBJ_DIR)/%.o,$(APP_C_SRCS))
MINIZ_OBJ     := $(patsubst %.c,$(OBJ_DIR)/%.o,$(MINIZ_SRC))
APP_OBJS      := $(APP_M_OBJS) $(APP_C_OBJS) $(MINIZ_OBJ)

APP_ICONS     := $(wildcard resources/Icon-*.png)
BUNDLE_ICONS  := $(patsubst resources/%,$(APP_BUNDLE)/%,$(APP_ICONS))
APP_FONTS     := $(wildcard resources/fonts/*.ttf)
BUNDLE_FONTS  := $(patsubst resources/fonts/%,$(APP_BUNDLE)/fonts/%,$(APP_FONTS))
APP_FONT_LICS := $(wildcard resources/fonts/OFL-*.txt)
BUNDLE_FONT_LICS := $(patsubst resources/fonts/%,$(APP_BUNDLE)/fonts/%,$(APP_FONT_LICS))
BUNDLE_PLIST  := $(APP_BUNDLE)/Info.plist

.PHONY: all smoke kit-libs app deb clean check-sdk

all: app

check-sdk:
	@test -d "$(SDK)/System/Library/Frameworks/UIKit.framework" || \
		(echo "ERROR: iOS SDK not found at $(SDK)"; exit 1)
	@test -x "$(LD_BIN)" || \
		(echo "ERROR: Darwin ld64 not found at $(LD_BIN)"; exit 1)
	@test -d "$(K93_KIT_DIR)/src" || \
		(echo "ERROR: K93ApplianceKit not found at $(K93_KIT_DIR)"; exit 1)

kit-libs: check-sdk
	@if [ ! -f "$(K93_KIT_BASE_LIB)" ]; then \
		echo "Building missing K93ApplianceKit v2.0.0 static archive in $(K93_KIT_DIR)..."; \
		$(MAKE) -C "$(K93_KIT_DIR)" -j2 kit; \
	fi

# --- Gate 0 Smoke Binary ---
smoke: check-sdk $(SMOKE_BIN)

$(OBJ_DIR)/src/smoke/smoke.o: src/smoke/smoke.m
	@mkdir -p $(dir $@)
	$(FLOCK) $(CC) $(OBJC_CFLAGS) -c -o $@ $<

$(SMOKE_BIN): $(OBJ_DIR)/src/smoke/smoke.o
	@mkdir -p $(BUILD_DIR)
	$(FLOCK) env $(LD_ENV) $(CC) $(LDFLAGS) -o $@ $< $(FRAMEWORKS) $(LIBS)
	$(LDID) -S $@
	@ls -lh $@

# --- Compile Rules ---
$(OBJ_DIR)/third_party/miniz/miniz.o: third_party/miniz/miniz.c
	@mkdir -p $(dir $@)
	$(FLOCK) $(CC) $(MINIZ_CFLAGS) $(INCLUDES) -c -o $@ $<

$(OBJ_DIR)/%.o: %.m
	@mkdir -p $(dir $@)
	$(FLOCK) $(CC) $(OBJC_CFLAGS) $(INCLUDES) -c -o $@ $<

$(OBJ_DIR)/%.o: %.c
	@mkdir -p $(dir $@)
	$(FLOCK) $(CC) $(C_CFLAGS) $(INCLUDES) -c -o $@ $<

# --- Gate 1 App Bundle ---
app: check-sdk $(APP_BIN) $(BUNDLE_PLIST) $(BUNDLE_ICONS) $(BUNDLE_FONTS) $(BUNDLE_FONT_LICS)
	@chmod 0755 $(APP_BIN)

$(APP_BIN): kit-libs $(APP_OBJS)
	@test -n "$(APP_OBJS)" || (echo "ERROR: No app source files found under src/{app,core,engines,ui,net}"; exit 1)
	@test -f "$(K93_KIT_BASE_LIB)" || (echo "ERROR: Missing $(K93_KIT_BASE_LIB)"; exit 1)
	@mkdir -p $(APP_BUNDLE)
	$(FLOCK) env $(LD_ENV) $(CC) $(LDFLAGS) -o $@ $(APP_OBJS) $(K93_KIT_BASE_LIB) $(FRAMEWORKS) $(LIBS)
	$(LDID) -S $@
	@ls -lh $@

$(BUNDLE_PLIST): resources/Info.plist
	@mkdir -p $(APP_BUNDLE)
	cp -f $< $@

$(APP_BUNDLE)/%.png: resources/%.png
	@mkdir -p $(APP_BUNDLE)
	cp -f $< $@

$(APP_BUNDLE)/fonts/%.ttf: resources/fonts/%.ttf
	@mkdir -p $(APP_BUNDLE)/fonts
	cp -f $< $@

$(APP_BUNDLE)/fonts/%.txt: resources/fonts/%.txt
	@mkdir -p $(APP_BUNDLE)/fonts
	cp -f $< $@

# --- Gate 2 Debian Package (.deb for iOS 8.4.1 dpkg) ---
deb: app
	@test -f packaging/DEBIAN/control || (echo "ERROR: packaging/DEBIAN/control missing"; exit 1)
	@test -f $(APP_BUNDLE)/Info.plist || (echo "ERROR: resources/Info.plist missing"; exit 1)
	@rm -rf $(DEB_STAGE)
	@mkdir -p $(DEB_STAGE)/DEBIAN $(DEB_STAGE)/Applications $(DEB_OUT_DIR)
	@cp -f packaging/DEBIAN/control $(DEB_STAGE)/DEBIAN/control
	@cp -f packaging/DEBIAN/postinst $(DEB_STAGE)/DEBIAN/postinst
	@cp -f packaging/DEBIAN/postrm $(DEB_STAGE)/DEBIAN/postrm
	@chmod 0644 $(DEB_STAGE)/DEBIAN/control
	@chmod 0755 $(DEB_STAGE)/DEBIAN/postinst $(DEB_STAGE)/DEBIAN/postrm
	@cp -a $(APP_BUNDLE) $(DEB_STAGE)/Applications/
	@chmod 0755 $(DEB_STAGE)/Applications $(DEB_STAGE)/Applications/$(APP_NAME).app
	@chmod 0644 $(DEB_STAGE)/Applications/$(APP_NAME).app/Info.plist $(DEB_STAGE)/Applications/$(APP_NAME).app/Icon-*.png
	@if [ -d "$(DEB_STAGE)/Applications/$(APP_NAME).app/fonts" ]; then \
		chmod 0755 "$(DEB_STAGE)/Applications/$(APP_NAME).app/fonts"; \
		chmod 0644 "$(DEB_STAGE)/Applications/$(APP_NAME).app/fonts/"*; \
	fi
	@chmod 0755 $(DEB_STAGE)/Applications/$(APP_NAME).app/$(APP_NAME)
	fakeroot dpkg-deb -Zgzip -b $(DEB_STAGE) $(DEB_OUT)
	@ls -lh $(DEB_OUT)

clean:
	rm -rf $(BUILD_DIR)
