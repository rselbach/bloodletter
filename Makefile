ifeq ($(shell uname -s),Linux)
.PHONY: app test reader-deps
app: reader-deps
	cd reader && blood build reader.main -o ../bloodletter

test: reader-deps
	BLOOD_TOOLCHAIN=0.0.22 blood pkg fetch
	BLOOD_TOOLCHAIN=0.0.22 blood test
	cd reader && blood test app/

PREFIX ?= $(HOME)/.local
archive := bloodletter-linux-$(shell uname -m)

.PHONY: install uninstall dist
install dist: app
	@set -eu; \
	  tmp=$$(mktemp -d); \
	  trap 'rm -rf "$$tmp"' EXIT; \
	  dir="$$tmp/$(archive)"; \
	  mkdir "$$dir"; \
	  cp linux/install linux/blood-letter.desktop linux/LICENSE.* bloodletter "$$dir/"; \
	  cp assets/transparent.png "$$dir/blood-letter.png"; \
	  cp /usr/local/lib/libwgpu_native.so "$$dir/"; \
	  patchelf --set-rpath '$$ORIGIN' "$$dir/bloodletter"; \
	  if [ "$@" = dist ]; then \
	    tar -czf "$(archive).tar.gz" -C "$$tmp" "$(archive)"; \
	  else \
	    PREFIX="$(PREFIX)" DESTDIR="$(DESTDIR)" "$$dir/install"; \
	  fi

uninstall:
	PREFIX="$(PREFIX)" DESTDIR="$(DESTDIR)" linux/install uninstall

reader-deps: reader/pkg/ui/package.blood

# Blood enables its Wayland IME adapter when these optional bindings exist.
protocols := $(shell pkg-config --variable=pkgdatadir wayland-protocols)
input_xml := $(protocols)/unstable/text-input/text-input-unstable-v3.xml
input := reader/pkg/ui/linux/third_party/text-input-unstable-v3
ifneq ($(wildcard $(input_xml)),)
reader-deps: $(input)-client-protocol.h $(input)-protocol.c
$(input)-client-protocol.h $(input)-protocol.c &: $(input_xml) | reader/pkg/ui/package.blood
	wayland-scanner private-code $< $(input)-protocol.c
	wayland-scanner client-header $< $(input)-client-protocol.h
endif

reader/pkg/ui/package.blood:
	scripts/reader-deps
else
bundle := Blood Letter.app
contents := $(bundle)/Contents
updates := $(contents)/PlugIns/Updates.bundle
swift := xcrun swiftc -target arm64-apple-macosx$(shell plutil -extract LSMinimumSystemVersion raw Info.plist)

.PHONY: app
app:
	mkdir -p "$(contents)/MacOS" "$(contents)/Resources/en.lproj" "$(updates)/Contents/MacOS"
	blood build -o "$(contents)/MacOS/Bloodletter"
	cp Info.plist "$(contents)/"
	install -m 755 scripts/bl "$(contents)/Resources/bl"
	cp assets/InfoPlist.strings "$(contents)/Resources/en.lproj/"
	cp updates/Info.plist "$(updates)/Contents/"
	$(swift) -O -emit-library -import-objc-header updates/Updates.h updates/*.swift \
	  -o "$(updates)/Contents/MacOS/Updates"
	codesign --force --sign - "$(updates)"
	@set -eu; \
	  tmp=$$(mktemp -d); \
	  trap 'rm -rf "$${tmp}"' EXIT; \
	  icon="$${tmp}/AppIcon.icon"; \
	  mkdir -p "$${icon}/Assets"; \
	  cp assets/icon.json "$${icon}/"; \
	  for appearance in light dark; do \
	    sips -z 1024 1024 -s format png "assets/$${appearance}-icon.jpeg" \
	      --out "$${icon}/Assets/$${appearance}.png" >/dev/null; \
	  done; \
	  xcrun actool "$${icon}" --compile "$(CURDIR)/$(contents)/Resources" --app-icon AppIcon \
	    --platform macosx --target-device mac --output-format human-readable-text \
	    --minimum-deployment-target "$$(plutil -extract LSMinimumSystemVersion raw Info.plist)" \
	    --output-partial-info-plist "$${tmp}/icons.plist"; \
	  /usr/libexec/PlistBuddy -c "Merge '$${tmp}/icons.plist'" "$(contents)/Info.plist"
	codesign --force --sign - "$(bundle)"

.PHONY: test
test:
	blood test
	@set -eu; \
	  tmp=$$(mktemp -d); \
	  trap 'rm -rf "$${tmp}"' EXIT; \
	  $(CC) -fobjc-arc -framework Foundation -lsqlite3 state.m state_tests.m \
	    -o "$${tmp}/state_tests"; \
	  "$${tmp}/state_tests" "$${tmp}/state.sqlite3"; \
	  $(swift) updates/Feed.swift updates/Installer.swift update_tests.swift -o "$${tmp}/update_tests"; \
	  "$${tmp}/update_tests"
endif
